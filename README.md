# Sanctions Screening — Salesforce Package

Automated real-time sanctions screening for Contacts using fuzzy name matching against a configurable `SanctionList__c` watchlist. High-risk matches trigger an Apex trigger, score the contact, and automatically open a High-priority Case for compliance review via a Record-Triggered Flow.

---

## What This Package Does

| Component | Purpose |
|---|---|
| `SanctionList__c` | Watchlist object — stores sanctioned entity names, list type (SDN/OFAC/EU), and a base risk score |
| `Contact.SanctionRisk__c` | Number field (0–100) added to Contact — holds the computed screening score |
| `ContactSanctionTrigger` | Before-insert/before-update trigger — screens every Contact against the active watchlist and writes the risk score in the same transaction (bulk-safe: 1 SOQL per batch) |
| `SanctionCheckUtil` | Apex utility class — implements Levenshtein fuzzy matching and score blending |
| `SanctionsReviewFlow` | Record-Triggered Flow — fires after save when `SanctionRisk__c > 75` and creates a High-priority Case for compliance review |
| `SanctionScreening` | Permission Set — grants read/edit access to `SanctionRisk__c` and all `SanctionList__c` fields |
| `SanctionCheckUtilTest` | Apex test class — 5 test methods, 100% code coverage on `SanctionCheckUtil` and `ContactSanctionTrigger` |

---

## Installation Steps

### Prerequisites
- Salesforce CLI (`sf`) installed
- An authenticated org alias (e.g. `my-org`)

### 1. Clone the repository
```bash
git clone <repo-url>
cd sanctions-screening
```

### 2. Deploy to your org
```bash
sf project deploy start \
  --source-dir force-app/main/default \
  --target-org my-org \
  --test-level RunLocalTests
```

### 3. Assign the Permission Set
```bash
sf org assign permset \
  --name SanctionScreening \
  --target-org my-org
```

### 4. Seed your watchlist
Add records to `SanctionList__c` via Data Loader, the UI, or anonymous Apex:
```apex
insert new List<SanctionList__c>{
    new SanctionList__c(
        Name          = 'Viktor Bout - SDN',
        EntityName__c = 'Bout Viktor',   // format: LastName + ' ' + FirstName
        ListType__c   = 'SDN',
        RiskScore__c  = 95,
        IsActive__c   = true
    )
};
```

> **Important:** `EntityName__c` must be stored as `LastName FirstName` because the trigger
> screens using `Contact.LastName + ' ' + Contact.FirstName`. Storing full names
> in this order ensures exact matches score 100.

---

## How the Screening Algorithm Works

### Step 1 — Trigger fires (before insert / before update)
`ContactSanctionTrigger` queries all active `SanctionList__c` records **once** for the entire
batch, then iterates through contacts:

```
fullName = Contact.LastName + ' ' + Contact.FirstName
score    = SanctionCheckUtil.checkContact(fullName, activeSanctions)
Contact.SanctionRisk__c = score
```

### Step 2 — Fuzzy matching (`SanctionCheckUtil`)
For each sanction entry, the utility computes the
[Levenshtein distance](https://en.wikipedia.org/wiki/Levenshtein_distance)
between the normalised contact name and `EntityName__c`.
The closest match wins.

#### Score bands (distance → raw score)
| Levenshtein Distance | Match Quality | Raw Score |
|---|---|---|
| 0 | Exact match | 100 |
| 1–3 | Very close (typo / nickname) | 80–99 |
| 4–6 | Moderate (abbreviated / transliteration) | 50–79 |
| 7–10 | Weak | 20–49 |
| > 10 | No meaningful match | 0 |

#### Score blending
The raw distance score is blended 80/20 with the watchlist record's own `RiskScore__c`
to reflect the severity the compliance team assigned to that entity:

```
finalScore = round( rawScore × 0.8 + RiskScore__c × 0.2 )
```

**Example:** Contact `Bout Viktor` vs sanction `Bout Viktor` (RiskScore = 95)
- Distance = 0 → raw score = 100
- Final = round(100 × 0.8 + 95 × 0.2) = **99**

### Step 3 — Flow creates a Case (after save)
`SanctionsReviewFlow` fires after the record is saved. If `SanctionRisk__c > 75`:

```
Case.Subject  = 'Sanctions Review: ' + Contact.FirstName + ' ' + Contact.LastName
Case.Priority = 'High'
Case.Status   = 'New'
```

A compliance officer can then review and close the case.

---

## Test Instructions

### Run all tests
```bash
sf apex run test \
  --class-names SanctionCheckUtilTest \
  --target-org my-org \
  --result-format human \
  --code-coverage \
  --wait 10
```

### Expected output
```
TEST NAME                                  OUTCOME  RUNTIME (MS)
─────────────────────────────────────────  ───────  ────────────
SanctionCheckUtilTest.testBulkScreening    Pass     ~1500
SanctionCheckUtilTest.testFuzzyMatch       Pass     ~550
SanctionCheckUtilTest.testHighRiskContact  Pass     ~230
SanctionCheckUtilTest.testInactiveRecord   Pass     ~180
SanctionCheckUtilTest.testLowRiskContact   Pass     ~120

CLASSES                 PERCENT  UNCOVERED LINES
──────────────────────  ───────  ───────────────
SanctionCheckUtil       100%
ContactSanctionTrigger  100%
```

### What each test covers

| Test Method | Scenario | Key Assertions |
|---|---|---|
| `testHighRiskContact` | Exact-match contact → score > 75 → Case created | `SanctionRisk__c > 75`, 1 Case exists, Priority = High |
| `testLowRiskContact` | No watchlist data → score = 0 | `SanctionRisk__c < 25`, 0 Cases |
| `testBulkScreening` | 200 contacts in one DML | No governor exceptions, all 200 have score set |
| `testFuzzyMatch` | Name-reversal match + all distance bands | Score > 75; all `computeScore` branches covered |
| `testInactiveRecord` | Inactive entry, blank EntityName, null RiskScore | `SanctionRisk__c = 0`, 0 Cases |

### Manual end-to-end test
```apex
// Developer Console → Execute Anonymous
insert new SanctionList__c(
    Name = 'Test', EntityName__c = 'Bout Viktor',
    ListType__c = 'SDN', RiskScore__c = 95, IsActive__c = true
);
insert new Contact(FirstName = 'Viktor', LastName = 'Bout');

Contact c = [SELECT SanctionRisk__c FROM Contact WHERE LastName = 'Bout' LIMIT 1];
System.debug('Risk Score: ' + c.SanctionRisk__c); // Expect: 99

List<Case> cases = [SELECT Subject, Priority FROM Case WHERE Subject LIKE 'Sanctions Review%'];
System.debug('Cases: ' + cases); // Expect: 1 case, Priority = High
```

---

## Watchlist Management

| Field | Type | Notes |
|---|---|---|
| `Name` | Text | Descriptive label (e.g. `Viktor Bout - SDN`) |
| `EntityName__c` | Text(255) | **LastName FirstName** format for best matching |
| `ListType__c` | Picklist | SDN, OFAC, EU |
| `RiskScore__c` | Number | 0–100 — weights the final blended score |
| `IsActive__c` | Checkbox | Uncheck to exclude from screening without deleting |

To deactivate an entry without deleting it, set `IsActive__c = false`.
The trigger's query filters `WHERE IsActive__c = true`, so inactive entries
are never considered.
