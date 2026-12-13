# 0050 — `az monitor diagnostic-settings subscription delete` prompts `y/n` on stdin without `--yes`

**Caught in:** A live teardown of the Near-Zero SIEM sandbox deployment (`planes/security/scripts/Remove-AvdNearZeroSiem.ps1`).

## What happened

Running `Remove-AvdNearZeroSiem.ps1` (or calling `az monitor diagnostic-settings subscription delete --name <name> 2>/dev/null` directly in automation) hung indefinitely with zero stdout.

## Why

Unlike `az monitor diagnostic-settings delete` (whose `--yes` is a no-op), `az monitor diagnostic-settings subscription delete` requires `--yes` / `-y` to suppress its interactive `Are you sure you want to perform this operation? (y/n):` prompt on stderr. Redirecting stderr (`2>/dev/null`) or running in an unattended script hides the prompt while `az` waits on stdin forever.

## What changed

- `planes/security/scripts/Remove-AvdNearZeroSiem.ps1`: added `--yes` to `az monitor diagnostic-settings subscription delete` in `Step1-Exporter`.

## Guard

- `planes/security/tests/AvdSecurity.Tests.ps1`: asserts `Remove-AvdNearZeroSiem.ps1` includes `--yes` on the `az monitor diagnostic-settings subscription delete` call.
