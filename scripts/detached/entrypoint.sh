#!/usr/bin/env bash
# Personal project, not for production use. Provided as is, without warranty of any kind (MIT License, see LICENSE). Not affiliated with the author's employer or with Microsoft.
set -uo pipefail

# Always exit 0 on container stop so RestartPolicy: Never shuts down cleanly and
# Start-AvdDetachedRun / Complete-AvdDetachedRun own all hold/retry decisions.
LOG_FILE="/tmp/runner.log"
RECORDS_ROOT="/tmp/avd-records"
SHIPPER_PID=""

scrub_text() {
  sed -E \
    -e 's/[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}/<guid>/g' \
    -e 's/(Authorization:[[:space:]]*Bearer[[:space:]]+)[^[:space:]]+/\1<redacted>/Ig' \
    -e 's/(sig=|sv=|se=|sp=)[^&[:space:]]+/\1<redacted>/Ig'
}

upload_scrubbed_log() {
  local clean_log="/tmp/runner.clean.log"
  local log_blob="queue/${BATCH_ID}/${GROUP_ID}/runner.log"
  if [[ -f "$LOG_FILE" ]]; then
    scrub_text < "$LOG_FILE" > "$clean_log"
    az storage blob upload \
      --account-name "$RUNSTORE_ACCOUNT" \
      --container-name detached-logs \
      --name "$log_blob" \
      --file "$clean_log" \
      --auth-mode login \
      --overwrite true >/dev/null 2>&1 || true
  fi
}

write_heartbeat() {
  local phase="${1:-running}"
  local hb_file="/tmp/heartbeat.json"
  local ts
  ts="$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
  printf '{"schema":"detached-heartbeat/v1","batchId":"%s","group":"%s","phase":"%s","heartbeatAt":"%s"}\n' \
    "$BATCH_ID" "$GROUP_ID" "$phase" "$ts" > "$hb_file"
  az storage blob upload \
    --account-name "$RUNSTORE_ACCOUNT" \
    --container-name detached-logs \
    --name "queue/${BATCH_ID}/${GROUP_ID}/heartbeat.json" \
    --file "$hb_file" \
    --auth-mode login \
    --overwrite true >/dev/null 2>&1 || true
}

start_log_shipper() {
  (
    while true; do
      sleep 300
      upload_scrubbed_log
      write_heartbeat "running"
    done
  ) &
  SHIPPER_PID=$!
}

RUN_EXIT=0
finalize() {
  if [[ -n "$SHIPPER_PID" ]]; then
    kill "$SHIPPER_PID" >/dev/null 2>&1 || true
    wait "$SHIPPER_PID" >/dev/null 2>&1 || true
  fi
  upload_scrubbed_log
  write_heartbeat "finished"
  local clean_log="/tmp/runner.clean.log"
  local log_blob="queue/${BATCH_ID}/${GROUP_ID}/runner.log"
  local log_sha="" log_bytes=0
  if [[ -f "$clean_log" ]]; then
    local dl_log="/tmp/runner.clean.verify.log"
    if az storage blob download --account-name "$RUNSTORE_ACCOUNT" --container-name detached-logs --name "$log_blob" --file "$dl_log" --auth-mode login >/dev/null 2>&1; then
      log_sha="$(sha256sum "$dl_log" | awk '{print $1}')"
      log_bytes="$(wc -c < "$dl_log" | tr -d ' ')"
      rm -f "$dl_log"
    fi
  fi
  local manifest="/tmp/runner-${GROUP_ID}.manifest.json"
  local manifest_blob="queue/${BATCH_ID}/${GROUP_ID}/runner-${GROUP_ID}.manifest.json"
  local finished_at
  finished_at="$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
  printf '{"schema":"detached-runner-manifest/v1","batchId":"%s","group":"%s","exitCode":%s,"runnerCommit":"%s","containerImageDigest":"%s","logBlob":"%s","logSha256":"%s","logBytes":%s,"finishedAt":"%s"}\n' \
    "$BATCH_ID" "$GROUP_ID" "$RUN_EXIT" "$RUNNER_COMMIT" "${CONTAINER_IMAGE_DIGEST:-}" "$log_blob" "$log_sha" "$log_bytes" "$finished_at" > "$manifest"
  local m_sha
  m_sha="$(sha256sum "$manifest" | awk '{print $1}')"
  if az storage blob upload --account-name "$RUNSTORE_ACCOUNT" --container-name detached-logs --name "$manifest_blob" --file "$manifest" --auth-mode login --overwrite true >/dev/null 2>&1; then
    local m_back="/tmp/manifest.verify.json"
    if az storage blob download --account-name "$RUNSTORE_ACCOUNT" --container-name detached-logs --name "$manifest_blob" --file "$m_back" --auth-mode login >/dev/null 2>&1; then
      local back_sha
      back_sha="$(sha256sum "$m_back" | awk '{print $1}')"
      rm -f "$m_back"
      if [[ "$back_sha" != "$m_sha" ]]; then
        echo "Manifest read-back SHA-256 mismatch." | tee -a "$LOG_FILE"
      fi
    fi
  fi
  exit 0
}
trap finalize EXIT

exec > >(tee -a "$LOG_FILE") 2>&1
echo "[detached] Starting smoke checks for ${BATCH_ID} / ${GROUP_ID}"

# 1. Sign in via UserAssigned Managed Identity and emit t=0 heartbeat.
az login --identity --client-id "$RUNNER_CLIENT_ID" --output none || { RUN_EXIT=2; exit 0; }
az account set --subscription "$TARGET_SUBSCRIPTION_ID" || { RUN_EXIT=2; exit 0; }
pwsh -NoProfile -Command "Connect-AzAccount -Identity -AccountId '$RUNNER_CLIENT_ID' -Subscription '$TARGET_SUBSCRIPTION_ID' | Out-Null" || { RUN_EXIT=2; exit 0; }

# 2. Smoke negative-permission probes before claiming results-$GROUP.json.
az storage blob download --account-name "$GUARD_ACCOUNT" --container-name approvals --name "${BATCH_ID}/approval.json" --file /tmp/approval.json --auth-mode login --output none || {
  echo "[smoke] Failed to read approval.json from guard approvals store."
  RUN_EXIT=2; exit 0
}
if az storage blob upload --account-name "$GUARD_ACCOUNT" --container-name approvals --name "smoke-probe-${GROUP_ID}.txt" --data "denied" --auth-mode login --overwrite true >/dev/null 2>&1; then
  echo "[smoke] SECURITY VIOLATION: runner was permitted to write into guard approvals store."
  RUN_EXIT=2; exit 0
fi
if az storage blob upload --account-name "$RUNSTORE_ACCOUNT" --container-name records --name "probe/smoke-${GROUP_ID}.txt" --data "denied" --auth-mode login --overwrite true >/dev/null 2>&1; then
  echo "[smoke] SECURITY VIOLATION: runner was permitted to write probe/* in records container."
  RUN_EXIT=2; exit 0
fi

# 3. Re-entry guard: refuse if results-$GROUP.json already exists in central run store.
EXISTING_RES="$(az storage blob list --account-name "$RUNSTORE_ACCOUNT" --container-name records --prefix "queue/" --query "[?ends_with(name, '/${BATCH_ID}/results-${GROUP_ID}.json')].name | [0]" -o tsv --auth-mode login 2>/dev/null || true)"
if [[ -n "$EXISTING_RES" ]]; then
  echo "[reentry] ${EXISTING_RES} already exists; refusing automatic retry."
  RUN_EXIT=0
  exit 0
fi

write_heartbeat "smoke-passed"
start_log_shipper

# 3b. Scope records sync to this batch folder and its sandbox records so PowerShell does not list every historical record.
CANDIDATE_BATCH_BLOB="queue/${BATCH_ID:1:4}-${BATCH_ID:5:2}/${BATCH_ID}/batch.json"
BATCH_BLOB=""
if [[ "$(az storage blob exists --account-name "$RUNSTORE_ACCOUNT" --container-name records --name "$CANDIDATE_BATCH_BLOB" --query exists -o tsv --auth-mode login 2>/dev/null | tr -d '\r')" == "true" ]]; then
  BATCH_BLOB="$CANDIDATE_BATCH_BLOB"
else
  BATCH_BLOB="$(az storage blob list --account-name "$RUNSTORE_ACCOUNT" --container-name records --prefix "queue/" --query "[?ends_with(name, '/${BATCH_ID}/batch.json')].name | [0]" -o tsv --auth-mode login 2>/dev/null | tr -d '\r' || true)"
fi
if [[ -z "$BATCH_BLOB" ]]; then
  echo "[detached] Batch metadata blob not found for ${BATCH_ID} in ${RUNSTORE_ACCOUNT}/records."
  RUN_EXIT=2
  exit 0
fi
az storage blob download --account-name "$RUNSTORE_ACCOUNT" --container-name records --name "$BATCH_BLOB" --file /tmp/batch.json --auth-mode login --only-show-errors >/dev/null || {
  echo "[detached] Failed to download ${BATCH_BLOB} from ${RUNSTORE_ACCOUNT}/records."
  RUN_EXIT=2
  exit 0
}
SANDBOX="$(pwsh -NoProfile -Command '$d = Get-Content /tmp/batch.json -Raw | ConvertFrom-Json; $s = if ($d.targetSandbox) { $d.targetSandbox } else { $d.groups[0].sandbox }; if ($s) { $s.Trim() }' | tr -d '\r')"
if [[ -z "$SANDBOX" ]]; then
  echo "[detached] Failed to resolve targetSandbox from ${BATCH_BLOB}."
  RUN_EXIT=2
  exit 0
fi
export AVD_RECORDS_PREFIX="${BATCH_BLOB%/*}/,${SANDBOX}/"
echo "[detached] Staging records prefix: ${AVD_RECORDS_PREFIX}"

# 4. Run Invoke-AvdSandboxBatch.ps1 under bounded wall-clock timeout.
cd /tmp/avd-lz || { RUN_EXIT=2; exit 0; }
HEAD_SHA="$(git rev-parse HEAD 2>/dev/null || true)"
if [[ "$HEAD_SHA" != "$RUNNER_COMMIT" ]]; then
  echo "[checkout] Commit mismatch: expected ${RUNNER_COMMIT}, got ${HEAD_SHA}"
  RUN_EXIT=2; exit 0
fi

set +e
timeout --signal=TERM --kill-after=60s "${TIMEOUT_MINUTES}m" \
  pwsh -NoProfile -File scripts/ops/Invoke-AvdSandboxBatch.ps1 \
    -BatchId "$BATCH_ID" \
    -Group "$GROUP_ID" \
    -MonthlyCap "$MONTHLY_CAP" \
    -RunCap "$RUN_CAP" \
    -SubscriptionId "$TARGET_SUBSCRIPTION_ID" \
    -RunStoreSubscriptionId "$RUNSTORE_SUBSCRIPTION_ID" \
    -RunnerResourceGroup "$RUNNER_RG" \
    -ApprovalPath /tmp/approval.json \
    -RecordsPath "$RECORDS_ROOT" \
    -RecordsPrefix "$AVD_RECORDS_PREFIX" \
    -RequireUnattended \
    -SkipHealth \
    -NoDeadlineTeardown \
    -StopOnFirstFailure
RUN_EXIT=$?
set -e
echo "[detached] Invoke-AvdSandboxBatch exited ${RUN_EXIT}"
if [[ "$RUN_EXIT" -ne 0 ]]; then
  echo "[detached] Diagnostic env: RUNSTORE_ACCOUNT=${RUNSTORE_ACCOUNT} AVD_RECORDS_PREFIX=${AVD_RECORDS_PREFIX:-}"
  echo "[detached] Diagnostic records tree (${RECORDS_ROOT}):"
  find "$RECORDS_ROOT" -maxdepth 4 2>/dev/null || true
fi
exit 0
