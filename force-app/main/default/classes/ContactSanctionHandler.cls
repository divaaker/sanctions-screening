/**
 * @description Trigger handler for Contact sanctions screening.
 *              Queries active SanctionList__c records once per batch and
 *              delegates scoring to SanctionCheckUtil (bulk-safe, CRUD-safe).
 */
public with sharing class ContactSanctionHandler {

    /**
     * @description Screens each Contact in the batch against the active sanctions watchlist
     *              and writes the computed risk score to Contact.SanctionRisk__c.
     *              Call from before-insert and before-update trigger contexts only.
     * @param contacts List of Contact records from Trigger.new
     */
    public static void handleBeforeUpsert(List<Contact> contacts) {
        List<SanctionList__c> activeSanctions = [
            SELECT EntityName__c, RiskScore__c
            FROM SanctionList__c
            WHERE IsActive__c = true
            WITH USER_MODE
        ];

        for (Contact c : contacts) {
            String lastName  = String.isBlank(c.LastName)  ? '' : c.LastName.trim();
            String firstName = String.isBlank(c.FirstName) ? '' : c.FirstName.trim();
            String fullName  = (lastName + ' ' + firstName).trim();
            c.SanctionRisk__c = SanctionCheckUtil.checkContact(fullName, activeSanctions);
        }
    }
}
