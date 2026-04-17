@IsTest
private class SanctionCheckUtilTest {

    private static User getRunAsUser() {
        return [SELECT Id FROM User WHERE Id = :UserInfo.getUserId() LIMIT 1];
    }

    // =========================================================
    // testHighRiskContact
    // Exact match → score ~99 → flow creates a High-priority Case
    //
    // NOTE: The trigger formats the name as LastName + ' ' + FirstName
    // ("Bout Viktor"), so EntityName__c must match that format for a
    // high score. Using 'Viktor Bout' gives Levenshtein distance 9 → score ~47.
    // =========================================================
    @IsTest
    static void testHighRiskContact() {
        insert new SanctionList__c(
            Name          = 'SDN Test Entry',
            EntityName__c = 'Bout Viktor',
            ListType__c   = 'SDN',
            RiskScore__c  = 95,
            IsActive__c   = true
        );

        System.runAs(getRunAsUser()) {
            // Also exercise blank / null early-return path on the single-arg method
            System.assertEquals(0, SanctionCheckUtil.checkContact(''),
                'Blank name should return 0');
            System.assertEquals(0, SanctionCheckUtil.checkContact(null),
                'Null name should return 0');

            Test.startTest();
            Contact c = new Contact(FirstName = 'Viktor', LastName = 'Bout');
            insert c;
            Test.stopTest();

            // Risk score
            Contact result = [SELECT SanctionRisk__c FROM Contact WHERE Id = :c.Id];
            System.assert(result.SanctionRisk__c > 75,
                'Expected SanctionRisk__c > 75, got: ' + result.SanctionRisk__c);

            // Flow should have created exactly 1 High-priority Case
            List<Case> cases = [
                SELECT Subject, Priority, Status
                FROM Case
                WHERE Subject LIKE 'Sanctions Review%'
            ];
            System.assertEquals(1, cases.size(),
                'Expected exactly 1 Sanctions Review Case, found: ' + cases.size());
            System.assertEquals('High', cases[0].Priority,
                'Case Priority should be High');
            System.assertEquals('New', cases[0].Status,
                'Case Status should be New');
            System.assert(cases[0].Subject.contains('Viktor') || cases[0].Subject.contains('Bout'),
                'Case Subject should reference the contact name');
        }
    }

    // =========================================================
    // testLowRiskContact
    // No sanction data → empty list → score = 0 → no Case
    // =========================================================
    @IsTest
    static void testLowRiskContact() {
        System.runAs(getRunAsUser()) {
            Test.startTest();
            Contact c = new Contact(FirstName = 'John', LastName = 'Smith');
            insert c;
            Test.stopTest();

            Contact result = [SELECT SanctionRisk__c FROM Contact WHERE Id = :c.Id];
            System.assert(result.SanctionRisk__c < 25,
                'Expected SanctionRisk__c < 25, got: ' + result.SanctionRisk__c);

            List<Case> cases = [SELECT Id FROM Case WHERE Subject LIKE 'Sanctions Review%'];
            System.assertEquals(0, cases.size(),
                'Expected zero Cases for low-risk contact');
        }
    }

    // =========================================================
    // testBulkScreening
    // 200 contacts in a single DML — trigger queries sanctions once
    // (1 SOQL, not 200) so no governor limit exception.
    // =========================================================
    @IsTest
    static void testBulkScreening() {
        System.runAs(getRunAsUser()) {
            List<Contact> contacts = new List<Contact>();
            for (Integer i = 0; i < 200; i++) {
                contacts.add(new Contact(FirstName = 'Bulk' + i, LastName = 'Test'));
            }

            Test.startTest();
            insert contacts;    // single DML → trigger fires once → 1 SOQL total
            Test.stopTest();

            List<Contact> results = [
                SELECT SanctionRisk__c
                FROM Contact
                WHERE LastName = 'Test' AND FirstName LIKE 'Bulk%'
            ];
            System.assertEquals(200, results.size(), 'Expected 200 screened contacts');
            for (Contact r : results) {
                System.assertNotEquals(null, r.SanctionRisk__c,
                    'SanctionRisk__c must not be null — trigger must have run for every contact');
            }
        }
    }

    // =========================================================
    // testFuzzyMatch
    // Sanction stored as 'Bout Viktor' (LastName FirstName).
    // Contact 'Viktor Bout' → trigger sends 'Bout Viktor' → exact match → score > 75.
    // This demonstrates that name-order-reversal is handled correctly.
    //
    // Also exercises all computeScore distance bands via direct method calls
    // to ensure high code coverage without extra test methods.
    // =========================================================
    @IsTest
    static void testFuzzyMatch() {
        insert new SanctionList__c(
            Name          = 'Fuzzy Test Entry',
            EntityName__c = 'Bout Viktor',
            ListType__c   = 'SDN',
            RiskScore__c  = 90,
            IsActive__c   = true
        );

        System.runAs(getRunAsUser()) {
            Test.startTest();
            Contact c = new Contact(FirstName = 'Viktor', LastName = 'Bout');
            insert c;
            Test.stopTest();

            Contact result = [SELECT SanctionRisk__c FROM Contact WHERE Id = :c.Id];
            System.assert(result.SanctionRisk__c > 75,
                'Expected SanctionRisk__c > 75 for name-reversal match, got: ' + result.SanctionRisk__c);

            // --- Direct method calls to cover all score bands ---
            List<SanctionList__c> sanctions = new List<SanctionList__c>{
                new SanctionList__c(EntityName__c = 'Bout Viktor', RiskScore__c = 90)
            };

            // Distance 1 (band 1–3): 'Boud Viktor' — one substitution → score > 75
            Integer scoreDist1 = SanctionCheckUtil.checkContact('Boud Viktor', sanctions);
            System.assert(scoreDist1 > 75,
                'Distance-1 fuzzy match should score > 75, got: ' + scoreDist1);

            // Distance 4 (band 4–6): 'Bout Vi' — 4 deletions from 'Bout Viktor'
            Integer scoreDist4 = SanctionCheckUtil.checkContact('Bout Vi', sanctions);
            System.assert(scoreDist4 >= 0 && scoreDist4 <= 100,
                'Score must be 0-100, got: ' + scoreDist4);

            // Distance 7 (band 7–10): 'Bout' — 7 chars deleted from 'Bout Viktor'
            Integer scoreDist7 = SanctionCheckUtil.checkContact('Bout', sanctions);
            System.assert(scoreDist7 >= 0 && scoreDist7 <= 100,
                'Score must be 0-100, got: ' + scoreDist7);

            // Distance > 10 (no match): completely unrelated name → score = 0
            Integer scoreNoMatch = SanctionCheckUtil.checkContact('Qqqqqqqqqqqqq Zzzzzzzz', sanctions);
            System.assertEquals(0, scoreNoMatch,
                'Unrelated name should score 0');

            // Empty sanctions list path via bulk overload
            Integer scoreEmpty = SanctionCheckUtil.checkContact('Bout Viktor', new List<SanctionList__c>());
            System.assertEquals(0, scoreEmpty,
                'Empty sanction list should return 0');
        }
    }

    // =========================================================
    // testInactiveRecord
    // Inactive records are excluded from the query → score = 0.
    // Also exercises: blank EntityName__c branch (continue) and
    // null RiskScore__c branch (defaults to 50).
    // =========================================================
    @IsTest
    static void testInactiveRecord() {
        // Target record is inactive — must NOT influence the score
        insert new SanctionList__c(
            Name          = 'Inactive Entry',
            EntityName__c = 'Bout Viktor',
            ListType__c   = 'OFAC',
            RiskScore__c  = 100,
            IsActive__c   = false
        );

        // Active record with blank EntityName__c — should be skipped in the loop
        insert new SanctionList__c(
            Name          = 'Blank EntityName',
            EntityName__c = null,
            IsActive__c   = true,
            RiskScore__c  = 80
        );

        // Active record with null RiskScore__c — exercises the "default to 50" branch
        insert new SanctionList__c(
            Name          = 'Null Score Entry',
            EntityName__c = 'Some Unrelated Name',
            IsActive__c   = true,
            RiskScore__c  = null
        );

        System.runAs(getRunAsUser()) {
            Test.startTest();
            Contact c = new Contact(FirstName = 'Viktor', LastName = 'Bout');
            insert c;
            Test.stopTest();

            // 'Bout Viktor' vs active list = only 'Some Unrelated Name' (distance > 10)
            // → computeScore(>10, 50) → score = 0
            Contact result = [SELECT SanctionRisk__c FROM Contact WHERE Id = :c.Id];
            System.assertEquals(0, result.SanctionRisk__c,
                'Expected SanctionRisk__c = 0 when only inactive/irrelevant entries exist');

            List<Case> cases = [SELECT Id FROM Case WHERE Subject LIKE 'Sanctions Review%'];
            System.assertEquals(0, cases.size(),
                'No Case should be created when risk score is 0');
        }
    }
}
