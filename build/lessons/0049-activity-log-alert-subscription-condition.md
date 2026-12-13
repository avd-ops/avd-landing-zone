# 0049 — Subscription-scope `Administrative` Activity Log Alerts require a top-level leaf filter (`containsAny`), not nested `anyOf`

**Caught in:** A live sandbox deployment of `planes/security/bicep/main.bicep` (`near-zero-siem-lab.bicepparam`).

## What happened

1. Bicep compilation (`az bicep build`) and ARM preflight validation both passed.
2. At deployment execution, `Microsoft.Insights/activityLogAlerts@2020-10-01` failed with `UnsupportedCondition`:
   `Alert Rule with category 'Administrative' and subscription scope must have at least one additional filtering condition.`

## Why

In `planes/security/bicep/modules/near-zero-siem.bicep`, the alert's `condition.allOf` array paired `{ field: 'category', equals: 'Administrative' }` with a nested `anyOf` block listing the four `operationName` values. Azure Monitor's server-side validation for subscription-scope `Administrative` alert rules requires at least one additional top-level `field` leaf condition inside `allOf` (`field` + `equals` or `field` + `containsAny`); a nested `anyOf` block without a top-level `field` does not satisfy that check.

## What changed

- `planes/security/bicep/modules/near-zero-siem.bicep`: replaced the nested `anyOf` array with a single top-level leaf condition `{ field: 'operationName', containsAny: [...] }` directly in `condition.allOf`, keeping the single alert rule (`${namePrefix}-admin-security-change`) and alert headroom budget (`1` rule).

## Guard

- `planes/security/tests/AvdSecurity.Tests.ps1`: asserts the compiled `near-zero-siem.bicep` ARM template contains `"field": "operationName"` and `"containsAny"`, and rejects `"anyOf"`.
