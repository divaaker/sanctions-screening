/**
 * @description Sanctions screening utility using Levenshtein fuzzy name matching.
 *              Scores contact names against an active SanctionList__c watchlist (0–100).
 */
public with sharing class SanctionCheckUtil {

    /**
     * @description Single-argument convenience method. Queries active SanctionList__c
     *              records then delegates to the bulk-safe overload.
     *              Do NOT call inside a loop or trigger — use checkContact(String, List) instead.
     * @param contactName Name to screen (blank or null returns 0)
     * @return Integer risk score 0–100
     */
    public static Integer checkContact(String contactName) {
        List<SanctionList__c> sanctions = [
            SELECT EntityName__c, RiskScore__c
            FROM SanctionList__c
            WHERE IsActive__c = true
            WITH USER_MODE
        ];
        return checkContact(contactName, sanctions);
    }

    /**
     * @description Bulk-safe overload. Scores contactName against a caller-supplied list of
     *              active SanctionList__c records using Levenshtein fuzzy matching.
     *              Score bands (before 80/20 blend with record RiskScore__c):
     *              distance 0 = 100, 1-3 = 80-99, 4-6 = 50-79, 7-10 = 20-49, >10 = 0.
     * @param contactName  Name to screen (blank or null returns 0)
     * @param sanctions    Pre-fetched active SanctionList__c records
     * @return Integer risk score 0–100
     */
    public static Integer checkContact(String contactName, List<SanctionList__c> sanctions) {
        if (String.isBlank(contactName)) {
            return 0;
        }

        if (sanctions == null || sanctions.isEmpty()) {
            return 0;
        }

        String normalised = contactName.trim().toLowerCase();

        Integer bestDistance = 2147483647;
        Decimal baseRiskScore = 0;

        for (SanctionList__c s : sanctions) {
            if (String.isBlank(s.EntityName__c)) {
                continue;
            }

            String sanctionName = s.EntityName__c.trim().toLowerCase();
            Integer distance = normalised.getLevenshteinDistance(sanctionName);

            if (distance < bestDistance) {
                bestDistance = distance;
                baseRiskScore = (s.RiskScore__c != null) ? s.RiskScore__c : 50;
            }
        }

        return computeScore(bestDistance, baseRiskScore);
    }

    @TestVisible
    private static Integer computeScore(Integer distance, Decimal baseRiskScore) {
        Integer score;

        if (distance == 0) {
            score = 100;
        } else if (distance <= 3) {
            score = 100 - (distance * 7);
        } else if (distance <= 6) {
            score = 93 - (distance * 7);
        } else if (distance <= 10) {
            score = 98 - (distance * 7);
        } else {
            score = 0;
        }

        if (score > 0 && baseRiskScore > 0) {
            score = (Integer) Math.round((score * 0.8) + (baseRiskScore * 0.2));
        }

        return Math.min(100, Math.max(0, score));
    }
}
