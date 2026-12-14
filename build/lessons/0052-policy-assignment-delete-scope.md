# 0052 — `az policy assignment delete` rejects `--ids` and requires `--name` plus `--scope`

**Caught in:** Live cleanup of the Near-Zero SIEM sandbox deployment (`planes/security/scripts/Remove-AvdNearZeroSiem.ps1`).

## What happened

Running `az policy assignment delete --ids <policyAssignmentId>` failed with `the following arguments are required: -n/--name`, and passing `--scope "/subscriptions/<subId>"` (or a CRLF-contaminated value from Windows CLI interop) returned `Bad Request`.

## Why

`az policy assignment delete` does not accept `--ids`; it only supports `--name` and `--scope` (formatted without a leading slash, e.g. `subscriptions/{subscriptionId}`), unlike `az resource delete` and `az role assignment delete`. Pester tests previously mocked `-InvokeStep`, so `Invoke-AzCliDelete` was never exercised against real CLI argument parsing.

## What changed

- `planes/security/scripts/Remove-AvdNearZeroSiem.ps1`: parsed policy assignment ARM resource IDs in `Step3-Identity` into `--name` and `--scope` (without leading `/`), instead of calling `--ids`.

## Guard

- `planes/security/tests/AvdSecurity.Tests.ps1`: asserts `Remove-AvdNearZeroSiem.ps1` never passes `--ids` to `az policy assignment delete` and exercises `Invoke-AzCliDelete` with a mocked `az` command verifying `--name <name> --scope subscriptions/<subId>`.
