trigger ContactSanctionTrigger on Contact (before insert, before update) {
    // Query once for the entire batch — bulk-safe, avoids per-row SOQL
    List<SanctionList__c> activeSanctions = [
        SELECT EntityName__c, RiskScore__c
        FROM SanctionList__c
        WHERE IsActive__c = true
    ];

    for (Contact c : Trigger.new) {
        String lastName  = String.isBlank(c.LastName)  ? '' : c.LastName.trim();
        String firstName = String.isBlank(c.FirstName) ? '' : c.FirstName.trim();
        String fullName  = (lastName + ' ' + firstName).trim();
        c.SanctionRisk__c = SanctionCheckUtil.checkContact(fullName, activeSanctions);
    }
}