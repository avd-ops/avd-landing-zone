# 0053 — Subscription diagnostic-setting delete is eventually consistent in Step 4 leftover checks

**Caught in:** Live teardown of Near-Zero SIEM sandbox run `20261214-1418-avd` (`planes/security/scripts/Remove-AvdNearZeroSiem.ps1`).

## What happened

`Step1-Exporter` ran `az monitor diagnostic-settings subscription delete --name <prefix>-sub-activity --yes` with exit code `0`, yet Step 4 immediately saw `<prefix>-sub-activity` in `az monitor diagnostic-settings subscription list` and threw at line 348. Re-querying minutes later returned empty (`<prefix>-sub-activity` was gone).

## Why

Azure Monitor subscription diagnostic setting deletions can take a few seconds to propagate out of `diagnostic-settings subscription list`. Checking once with zero backoff false-fails clean teardowns.

## What changed

- `planes/security/scripts/Remove-AvdNearZeroSiem.ps1`: poll the live Step 4 leftover queries up to `6` times (`5s` interval, up to `25s` wait total) before failing, breaking immediately when `0` leftovers remain.

## Guard

- `planes/security/tests/AvdSecurity.Tests.ps1`: asserts the bounded retry loop is present in `Remove-AvdNearZeroSiem.ps1`.
