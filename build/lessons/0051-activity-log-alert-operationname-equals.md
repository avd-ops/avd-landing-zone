# 0051 — Subscription Activity Log Alerts reject `containsAny` on `operationName` with `ConditionFieldIsNull`

**Caught in:** A live sandbox deployment of `planes/security/bicep/main.bicep` (`near-zero-siem-lab.bicepparam`).

## What happened

1. Bicep compilation (`az bicep build`), lint, and ARM preflight validation all succeeded.
2. During deployment of `Microsoft.Insights/activityLogAlerts@2020-10-01`, Azure Monitor rejected the rule with `ConditionFieldIsNull`:
   `operation name provided is null or empty`.

## Why

For `Administrative` subscription-scope rules, Azure Monitor's ARM provider reads the single scalar `equals` value of `field: 'operationName'`. When `operationName` uses `containsAny` instead of `equals`, the parsed scalar `operationName` is null and fails with `ConditionFieldIsNull` (even though the resource schema documents `containsAny` on leaf conditions). Splitting the four administrative operations into four separate `$0` rules — each with `field: 'operationName', equals: op` inside `condition.allOf` — matches Azure's parser and Terraform (`avd-hcl`) parity.

## What changed

- `planes/security/bicep/modules/near-zero-siem.bicep`: replaced the single `containsAny` alert rule with a loop over the four administrative `operationName` values (`${namePrefix}-admin-security-change-0..3`), each using `equals`, and exposed `activityLogAlertIds` alongside `activityLogAlertId`.
- `planes/security/bicep/main.bicep` and `planes/security/scripts/Test-AvdNearZeroSiemPreflight.ps1`: updated planned alert headroom from `1` to `4` rules.

## Guard

- `planes/security/tests/AvdSecurity.Tests.ps1`: asserts the compiled `near-zero-siem.bicep` ARM template pairs `field: "operationName"` with `equals` and rejects both `"containsAny"` and `"anyOf"`.
