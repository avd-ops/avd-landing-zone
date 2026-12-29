#!/usr/bin/env python3
"""Offline $0 CI invariant gate for ADR 0079 Wave 1B secure defaults and waivers.

Validates:
- Lockstep deploy-config/v2 and deploy-checkpoint/v1 schemas and real enum combinations
- C38 threat-register invariants
- All 21 security-waivers-conformance.json cases (pure stdlib; zero jsonschema)
- planes/security/, planes/intune/, and planes/entra/ overlay defaults
- Zero pre-populated securityWaivers[] in committed presets, .bicepparam, or fixtures

Standard-library only (Guardrail 6).
"""

from __future__ import annotations

import argparse
import json
import re
import sys
from datetime import UTC, datetime
from pathlib import Path
from typing import Any

EPOCH_UTC = datetime(1970, 1, 1, tzinfo=UTC)
MAX_WAIVER_WINDOW_NS = 180 * 86400 * 1_000_000_000

CONTROL_ID_RE = re.compile(r"\A[A-Za-z0-9._-]+\Z")
THREAT_ID_RE = re.compile(r"\AAVD-T\d{2}\Z")
APPROVED_BY_RE = re.compile(r"\A[a-z0-9][a-z0-9._-]{1,63}\Z")
ISO_UTC_RE = re.compile(
    r"\A(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2}):(\d{2})(?:\.(\d{1,7}))?Z\Z"
)

REQUIRED_WAIVER_KEYS = frozenset(
    {"controlId", "threatId", "reason", "issuedUtc", "expiresUtc", "approvedBy"}
)
EXPECTED_DEPLOY_CONFIG_ID = "https://assess.avd-ops.dev/schemas/deploy-config/v2.json"
EXPECTED_CHECKPOINT_ID = "https://avd-ops.dev/schemas/deploy-checkpoint/v1.json"
EXPECTED_CLOUDS = ["commercial", "usgov"]
EXPECTED_PATHS = ["poc", "standard", "automated"]
EXPECTED_STORAGE_BACKENDS = ["azureFiles", "anf"]
EXPECTED_KEY_MANAGEMENT_DISKS = [
    "PlatformManaged",
    "CustomerManaged",
    "CustomerManagedHSM",
]
EXPECTED_DISK_SKUS = ["Premium_LRS", "StandardSSD_LRS", "Standard_LRS"]
EXPECTED_VERIFICATION_STATES = [
    "configuration_validated",
    "deployment_in_progress",
    "deployed_pending_verification",
    "verified",
    "verification_failed",
    "verification_unavailable",
]


def is_forbidden_smuggling_codepoint(cp: int) -> bool:
    """Match scripts/ops/check_hygiene.py and Spec 2.4 smuggling character set."""
    return (
        (0x0000 <= cp <= 0x001F)
        or (0x007F <= cp <= 0x009F)
        or cp in {0x00AD, 0x034F, 0x061C, 0xFEFF, 0xFFFD}
        or (0x200B <= cp <= 0x200F)
        or (0x2028 <= cp <= 0x202E)
        or (0x2060 <= cp <= 0x2064)
        or (0x2066 <= cp <= 0x2069)
        or (0xFE00 <= cp <= 0xFE0F)
        or (0xFFF9 <= cp <= 0xFFFB)
        or (0xE0000 <= cp <= 0xE007F)
        or (0xE0100 <= cp <= 0xE01EF)
    )


def _datetime_to_epoch_ns(dt: datetime) -> int:
    utc_dt = dt.replace(tzinfo=UTC) if dt.tzinfo is None else dt.astimezone(UTC)
    delta = utc_dt - EPOCH_UTC
    total_us = (delta.days * 86400 + delta.seconds) * 1_000_000 + delta.microseconds
    return total_us * 1_000


def parse_strict_iso_utc(value: Any) -> tuple[int | None, str | None]:
    """Parse ISO-8601 UTC timestamp to exact epoch nanoseconds with strict calendar validation."""
    if not isinstance(value, str) or len(value) > 32:
        return None, "schema"
    match = ISO_UTC_RE.match(value)
    if not match:
        return None, "schema"
    year, month, day, hour, minute, second = (int(g) for g in match.groups()[:6])
    frac = match.group(7) or ""
    subsec_ns = int(frac.ljust(9, "0")) if frac else 0
    try:
        dt = datetime(year, month, day, hour, minute, second, 0, tzinfo=UTC)
    except ValueError:
        return None, "calendar_date"
    delta = dt - EPOCH_UTC
    whole_seconds = delta.days * 86400 + delta.seconds
    return whole_seconds * 1_000_000_000 + subsec_ns, None


def _read_lf_json(path: Path, rel: str) -> tuple[Any, list[str]]:
    if not path.is_file():
        return None, [f"{rel}: missing required file"]
    raw = path.read_bytes()
    if b"\r" in raw:
        return None, [f"{rel}: contains CR (0x0D); LF-only UTF-8 required"]
    if raw.startswith(b"\xef\xbb\xbf"):
        return None, [f"{rel}: unexpected UTF-8 BOM"]
    try:
        return json.loads(raw.decode("utf-8")), []
    except (UnicodeDecodeError, json.JSONDecodeError) as exc:
        return None, [f"{rel}: invalid UTF-8 JSON: {exc}"]


def build_c38_control_index(
    threat_register: dict[str, Any],
) -> dict[tuple[str, str], dict[str, Any]]:
    index: dict[tuple[str, str], dict[str, Any]] = {}
    for threat in threat_register.get("threats", []):
        tid = threat.get("id")
        if not isinstance(tid, str):
            continue
        for ctrl in threat.get("controls", []):
            cid = ctrl.get("controlId")
            if isinstance(cid, str):
                index[(tid, cid)] = ctrl
    return index


def expand_conformance_waivers(case: dict[str, Any]) -> list[dict[str, Any]]:
    """Expand runtime-generated waiver fields in security-waivers-conformance.json."""
    if "generateCount" in case:
        tpl = case["templateWaiver"]
        count = int(case["generateCount"])
        return [
            {
                "controlId": f"{tpl['controlIdPrefix']}{i:02d}",
                "threatId": tpl["threatId"],
                "reason": tpl["reason"],
                "issuedUtc": tpl["issuedUtc"],
                "expiresUtc": tpl["expiresUtc"],
                "approvedBy": tpl["approvedBy"],
            }
            for i in range(1, count + 1)
        ]

    expanded: list[dict[str, Any]] = []
    for raw_item in case.get("securityWaivers", []):
        item = dict(raw_item)
        if "approvedByParts" in item:
            spec = item.pop("approvedByParts")
            item["approvedBy"] = spec["joinWith"].join(spec["parts"])
        if "reasonSpec" in item:
            spec = item.pop("reasonSpec")
            text = spec["template"]
            for key, codepoints in spec["injectCodepoints"].items():
                text = text.replace(
                    "{" + key + "}", "".join(chr(cp) for cp in codepoints)
                )
            item["reason"] = text
        expanded.append(item)
    return expanded


def validate_waivers(
    waivers: Any,
    *,
    now_utc: datetime | int,
    c38_index: dict[tuple[str, str], dict[str, Any]],
    max_items: int = 25,
) -> list[tuple[str, str]]:
    """Return list of (error_tag, detail) for securityWaivers[]."""
    errors: list[tuple[str, str]] = []
    now_ns = _datetime_to_epoch_ns(now_utc) if isinstance(now_utc, datetime) else now_utc
    if not isinstance(waivers, list):
        return [("schema", "securityWaivers must be an array")]
    if len(waivers) > max_items:
        return [
            ("schema", f"securityWaivers has {len(waivers)} items; maxItems is {max_items}")
        ]

    seen_tuples: set[tuple[str, str]] = set()
    seen_canonical: set[str] = set()

    for idx, item in enumerate(waivers):
        prefix = f"securityWaivers[{idx}]"
        if not isinstance(item, dict):
            errors.append(("schema", f"{prefix} must be an object"))
            continue
        keys = set(item.keys())
        missing = sorted(REQUIRED_WAIVER_KEYS - keys)
        extra = sorted(keys - REQUIRED_WAIVER_KEYS)
        if missing:
            errors.append(("schema", f"{prefix} missing required keys: {', '.join(missing)}"))
            continue
        if extra:
            errors.append(("schema", f"{prefix} has unexpected keys: {', '.join(extra)}"))
            continue

        control_id = item["controlId"]
        threat_id = item["threatId"]
        reason = item["reason"]
        issued_raw = item["issuedUtc"]
        expires_raw = item["expiresUtc"]
        approved_by = item["approvedBy"]

        if (
            not isinstance(control_id, str)
            or len(control_id) > 64
            or not CONTROL_ID_RE.match(control_id)
        ):
            errors.append(("schema", f"{prefix}.controlId invalid: {control_id!r}"))
            continue
        if (
            not isinstance(threat_id, str)
            or len(threat_id) > 16
            or not THREAT_ID_RE.match(threat_id)
        ):
            errors.append(("schema", f"{prefix}.threatId invalid: {threat_id!r}"))
            continue

        if not isinstance(approved_by, str) or "@" in approved_by or not APPROVED_BY_RE.match(approved_by):
            errors.append(("approved_by", f"{prefix}.approvedBy must be a handle without '@'"))
            continue

        if not isinstance(reason, str):
            errors.append(("schema", f"{prefix}.reason must be a string"))
            continue
        bad_cp = next((ord(ch) for ch in reason if is_forbidden_smuggling_codepoint(ord(ch))), None)
        if bad_cp is not None:
            errors.append(("reason_smuggling", f"{prefix}.reason contains forbidden codepoint U+{bad_cp:04X}"))
            continue
        if not (12 <= len(reason) <= 240):
            errors.append(("schema", f"{prefix}.reason length {len(reason)} outside 12..240"))
            continue
        if not any(not ch.isspace() for ch in reason):
            errors.append(("reason_whitespace", f"{prefix}.reason must contain non-whitespace"))
            continue

        issued_ns, issued_err = parse_strict_iso_utc(issued_raw)
        if issued_err is not None or issued_ns is None:
            errors.append((issued_err or "schema", f"{prefix}.issuedUtc invalid: {issued_raw!r}"))
            continue
        expires_ns, expires_err = parse_strict_iso_utc(expires_raw)
        if expires_err is not None or expires_ns is None:
            errors.append((expires_err or "schema", f"{prefix}.expiresUtc invalid: {expires_raw!r}"))
            continue

        if expires_ns < issued_ns:
            errors.append(("inverted_window", f"{prefix} expiresUtc precedes issuedUtc"))
            continue
        if (expires_ns - issued_ns) > MAX_WAIVER_WINDOW_NS:
            errors.append(("window_exceeds_180_days", f"{prefix} window exceeds 180 days"))
            continue
        if issued_ns > now_ns:
            errors.append(("future_issued", f"{prefix} issuedUtc is in the future"))
            continue
        if expires_ns < now_ns:
            errors.append(("expired", f"{prefix} expiresUtc has expired"))
            continue

        pair = (threat_id, control_id)
        if pair in seen_tuples:
            errors.append(("duplicate_waiver", f"{prefix} duplicate ({control_id}, {threat_id})"))
            continue
        seen_tuples.add(pair)

        canon = json.dumps(item, sort_keys=True)
        if canon in seen_canonical:
            errors.append(("schema", f"{prefix} duplicate waiver object"))
            continue
        seen_canonical.add(canon)

        ctrl = c38_index.get(pair)
        if ctrl is None:
            errors.append(("unknown_control", f"{prefix} unknown ({threat_id}, {control_id})"))
            continue
        if not ctrl.get("waivable", False):
            errors.append(("non_waivable", f"{prefix} targets non-waivable control {control_id}"))
            continue

    return errors


def check_schemas_and_c38(root: Path) -> list[str]:
    findings: list[str] = []

    cfg_schema, err = _read_lf_json(
        root / "contracts/deploy/deploy-config.schema.json",
        "contracts/deploy/deploy-config.schema.json",
    )
    findings.extend(err)
    ckpt_schema, err = _read_lf_json(
        root / "contracts/deploy/deploy-checkpoint.schema.json",
        "contracts/deploy/deploy-checkpoint.schema.json",
    )
    findings.extend(err)
    threat_reg, err = _read_lf_json(
        root / "contracts/threat-register.json",
        "contracts/threat-register.json",
    )
    findings.extend(err)

    if cfg_schema is None or ckpt_schema is None or threat_reg is None:
        return findings

    if cfg_schema.get("$id") != EXPECTED_DEPLOY_CONFIG_ID:
        findings.append(
            f"contracts/deploy/deploy-config.schema.json: $id must be {EXPECTED_DEPLOY_CONFIG_ID}"
        )
    if cfg_schema.get("maxProperties") != 80:
        findings.append("contracts/deploy/deploy-config.schema.json: maxProperties must be 80")
    cfg_props = cfg_schema.get("properties", {})
    if len(cfg_props) != 76:
        findings.append(
            f"contracts/deploy/deploy-config.schema.json: expected 76 properties, got {len(cfg_props)}"
        )

    if cfg_props.get("cloud", {}).get("enum") != EXPECTED_CLOUDS:
        findings.append("deploy-config.schema.json: cloud enum mismatch")
    if cfg_props.get("path", {}).get("enum") != EXPECTED_PATHS:
        findings.append("deploy-config.schema.json: path enum mismatch")
    if cfg_props.get("isLab", {}).get("type") != "boolean":
        findings.append("deploy-config.schema.json: isLab must be boolean")
    if cfg_props.get("storageBackend", {}).get("enum") != EXPECTED_STORAGE_BACKENDS:
        findings.append("deploy-config.schema.json: storageBackend enum mismatch")
    if cfg_props.get("keyManagementDisks", {}).get("enum") != EXPECTED_KEY_MANAGEMENT_DISKS:
        findings.append("deploy-config.schema.json: keyManagementDisks enum mismatch")
    if cfg_props.get("diskSku", {}).get("enum") != EXPECTED_DISK_SKUS:
        findings.append("deploy-config.schema.json: diskSku enum mismatch")

    sw_schema = cfg_props.get("securityWaivers", {})
    if sw_schema.get("maxItems") != 25 or sw_schema.get("uniqueItems") is not True:
        findings.append("deploy-config.schema.json: securityWaivers must set maxItems=25 and uniqueItems=true")
    sw_items = sw_schema.get("items", {})
    if sw_items.get("additionalProperties") is not False or sw_items.get("maxProperties") != 6:
        findings.append("deploy-config.schema.json: securityWaivers.items must lock additionalProperties=false, maxProperties=6")
    for ts_field in ("issuedUtc", "expiresUtc"):
        if sw_items.get("properties", {}).get(ts_field, {}).get("$ref") != "#/$defs/isoUtcTimestamp":
            findings.append(f"deploy-config.schema.json: securityWaivers.items.{ts_field} must $ref #/$defs/isoUtcTimestamp")

    if ckpt_schema.get("$id") != EXPECTED_CHECKPOINT_ID:
        findings.append(
            f"contracts/deploy/deploy-checkpoint.schema.json: $id must be {EXPECTED_CHECKPOINT_ID}"
        )
    if ckpt_schema.get("maxProperties") != 42:
        findings.append("contracts/deploy/deploy-checkpoint.schema.json: maxProperties must be 42")
    ckpt_props = ckpt_schema.get("properties", {})
    if len(ckpt_props) > 42:
        findings.append(
            f"contracts/deploy/deploy-checkpoint.schema.json: {len(ckpt_props)} props exceed maxProperties=42"
        )
    if ckpt_props.get("verificationState", {}).get("enum") != EXPECTED_VERIFICATION_STATES:
        findings.append("deploy-checkpoint.schema.json: verificationState enum mismatch")
    if "isoUtcTimestamp" not in ckpt_schema.get("$defs", {}):
        findings.append("deploy-checkpoint.schema.json: missing $defs.isoUtcTimestamp for local $ref resolution")

    ckpt_dc = ckpt_schema.get("$defs", {}).get("deployConfig", {})
    for key in ("type", "additionalProperties", "maxProperties", "required", "properties", "allOf"):
        if ckpt_dc.get(key) != cfg_schema.get(key):
            findings.append(
                f"deploy-checkpoint.schema.json: $defs.deployConfig.{key} diverges from deploy-config.schema.json"
            )

    # Validate C38 threat-register invariants
    if threat_reg.get("schema") != "avd-threat-register/v1":
        findings.append("contracts/threat-register.json: schema must be avd-threat-register/v1")
    threats = threat_reg.get("threats", [])
    if len(threats) < 18:
        findings.append(f"contracts/threat-register.json: expected >= 18 threats, got {len(threats)}")
    saw_t12_east_west = False
    for threat in threats:
        tid = threat.get("id", "<unknown>")
        for ctrl in threat.get("controls", []):
            cid = ctrl.get("controlId", "<unknown>")
            if ctrl.get("waivable") is False and ctrl.get("enforcementPath") == "waiver-or-block":
                findings.append(f"threat-register.json: {tid}/{cid} non-waivable cannot use waiver-or-block")
            if ctrl.get("enforcementState") == "report-only" and ctrl.get("defaultEnabled") is True:
                findings.append(f"threat-register.json: {tid}/{cid} report-only cannot set defaultEnabled=true")
            if tid == "AVD-T12" and cid == "t12-deny-session-host-east-west-egress":
                saw_t12_east_west = (
                    ctrl.get("defaultEnabled") is True
                    and ctrl.get("enforcementPath") == "planes-overlay"
                    and "denySessionHostEastWest" in str(ctrl.get("targetRef", ""))
                )
    if not saw_t12_east_west:
        findings.append("threat-register.json: missing canonical AVD-T12 denySessionHostEastWest control")

    # Validate real enum combinations on deploy-config.valid.json
    valid_cfg, err = _read_lf_json(
        root / "tests/deploy/fixtures/deploy-config.valid.json",
        "tests/deploy/fixtures/deploy-config.valid.json",
    )
    findings.extend(err)
    if valid_cfg is not None:
        if valid_cfg.get("cloud") not in EXPECTED_CLOUDS:
            findings.append("deploy-config.valid.json: invalid cloud enum")
        if valid_cfg.get("path") not in EXPECTED_PATHS:
            findings.append("deploy-config.valid.json: invalid path enum")
        if not isinstance(valid_cfg.get("isLab"), bool):
            findings.append("deploy-config.valid.json: isLab must be bool")
        if valid_cfg.get("storageBackend") not in EXPECTED_STORAGE_BACKENDS:
            findings.append("deploy-config.valid.json: invalid storageBackend enum")
        if valid_cfg.get("keyManagementDisks") not in EXPECTED_KEY_MANAGEMENT_DISKS:
            findings.append("deploy-config.valid.json: invalid keyManagementDisks enum")

    # Verify all 12 real (cloud, path, isLab) combinations are covered by schema enums
    cloud_enum = set(cfg_props.get("cloud", {}).get("enum", []))
    path_enum = set(cfg_props.get("path", {}).get("enum", []))
    for cloud in EXPECTED_CLOUDS:
        for path in EXPECTED_PATHS:
            for is_lab in (True, False):
                if cloud not in cloud_enum or path not in path_enum or not isinstance(is_lab, bool):
                    findings.append(f"deploy-config enum matrix unsupported: ({cloud}, {path}, {is_lab})")

    return findings


def check_conformance_fixture(root: Path) -> list[str]:
    findings: list[str] = []
    fixture_path = root / "tests/deploy/fixtures/security-waivers-conformance.json"
    fixture, err = _read_lf_json(
        fixture_path, "tests/deploy/fixtures/security-waivers-conformance.json"
    )
    findings.extend(err)
    threat_reg, terr = _read_lf_json(
        root / "contracts/threat-register.json", "contracts/threat-register.json"
    )
    findings.extend(terr)
    if fixture is None or threat_reg is None:
        return findings

    if fixture.get("schema") != "deploy-config-security-waivers-conformance/v1":
        findings.append("security-waivers-conformance.json: unexpected schema identifier")
    now_ns, now_err = parse_strict_iso_utc(fixture.get("nowUtc"))
    if now_err is not None or now_ns is None:
        findings.append("security-waivers-conformance.json: invalid nowUtc")
        return findings

    cases = fixture.get("cases", [])
    if len(cases) != 21:
        findings.append(f"security-waivers-conformance.json: expected 21 cases, got {len(cases)}")

    c38_index = build_c38_control_index(threat_reg)
    for case in cases:
        case_id = case.get("id", "<missing-id>")
        expect_valid = case.get("expectValid")
        expect_tag = case.get("expectErrorTag")
        waivers = expand_conformance_waivers(case)
        errs = validate_waivers(waivers, now_utc=now_ns, c38_index=c38_index)
        if expect_valid:
            if errs:
                findings.append(f"conformance[{case_id}]: expected valid, got {errs}")
        else:
            if not errs:
                findings.append(f"conformance[{case_id}]: expected invalid ({expect_tag}), got valid")
            elif expect_tag and not any(tag == expect_tag for tag, _ in errs):
                findings.append(
                    f"conformance[{case_id}]: expected error tag {expect_tag!r}, got {errs}"
                )

    return findings


def strip_bicep_comments(text: str) -> str:
    """Strip Bicep // and /*...*/ comments while preserving string literals and line boundaries."""
    out: list[str] = []
    # Stack frames: "code", "string", or ("interp", brace_depth)
    stack: list[str | tuple[str, int]] = ["code"]
    i = 0
    n = len(text)

    while i < n:
        top = stack[-1]
        if top == "string":
            ch = text[i]
            if ch == "\\" and i + 1 < n:
                out.append(text[i : i + 2])
                i += 2
            elif text.startswith("${", i):
                out.append("${")
                stack.append(("interp", 0))
                i += 2
            elif ch == "'":
                out.append("'")
                stack.pop()
                i += 1
            else:
                out.append(ch)
                i += 1
            continue

        # Code or ${...} interpolation mode
        if text.startswith("//", i):
            while i < n and text[i] != "\n":
                i += 1
            continue

        if text.startswith("/*", i):
            out.append(" ")
            i += 2
            while i < n and not text.startswith("*/", i):
                if text[i] == "\n":
                    out.append("\n")
                i += 1
            if text.startswith("*/", i):
                i += 2
            continue

        if text.startswith("'''", i):
            out.append("'''")
            i += 3
            while i < n and not text.startswith("'''", i):
                out.append(text[i])
                i += 1
            if text.startswith("'''", i):
                out.append("'''")
                i += 3
            continue

        ch = text[i]
        if ch == "'":
            out.append("'")
            stack.append("string")
            i += 1
        elif ch == "{" and isinstance(top, tuple):
            stack[-1] = ("interp", top[1] + 1)
            out.append("{")
            i += 1
        elif ch == "}" and isinstance(top, tuple):
            if top[1] == 0:
                stack.pop()
            else:
                stack[-1] = ("interp", top[1] - 1)
            out.append("}")
            i += 1
        else:
            out.append(ch)
            i += 1

    return "".join(out)


def check_planes_overlays(root: Path) -> list[str]:
    findings: list[str] = []

    # 1. planes/security/
    sec_main = root / "planes/security/bicep/main.bicep"
    if not sec_main.is_file():
        findings.append("planes/security/bicep/main.bicep: missing file")
    else:
        text = strip_bicep_comments(sec_main.read_text(encoding="utf-8"))
        if not re.search(r"(?m)^\s*param\s+denySessionHostEastWest\s+bool\s*=\s*true\b", text):
            findings.append(
                "planes/security/bicep/main.bicep: missing default 'param denySessionHostEastWest bool = true'"
            )
        if not re.search(
            r"(?m)^\s*output\s+eastWestIsolationEnabled\s+bool\s*=\s*denySessionHostEastWest\b",
            text,
        ):
            findings.append(
                "planes/security/bicep/main.bicep: missing 'output eastWestIsolationEnabled bool = denySessionHostEastWest'"
            )
        if not re.search(r"(?m)^\s*param\s+containmentEnabled\s+bool\s*=\s*false\b", text):
            findings.append(
                "planes/security/bicep/main.bicep: L1 kill switch 'param containmentEnabled bool = false' must default safe-off"
            )

    sec_params_dir = root / "planes/security/parameters"
    if sec_params_dir.is_dir():
        for bparam in sorted(sec_params_dir.glob("*.bicepparam")):
            bp_text = strip_bicep_comments(bparam.read_text(encoding="utf-8"))
            rel = bparam.relative_to(root).as_posix()
            if re.search(r"(?m)^\s*param\s+denySessionHostEastWest\s*=\s*false\b", bp_text):
                findings.append(f"{rel}: cannot weaken denySessionHostEastWest to false")
            if re.search(r"(?m)^\s*param\s+containmentEnabled\s*=\s*true\b", bp_text):
                findings.append(f"{rel}: cannot pre-arm L1 containmentEnabled to true")

    # 2. planes/intune/
    intune_host_baseline, err = _read_lf_json(
        root / "planes/intune/profiles/settings-catalog/avd-session-host-baseline.json",
        "planes/intune/profiles/settings-catalog/avd-session-host-baseline.json",
    )
    findings.extend(err)
    if intune_host_baseline is not None:
        ids = {s.get("settingId") for s in intune_host_baseline.get("settings", []) if isinstance(s, dict)}
        if not any(sid and "ts_sessions_disconnected_timeout" in sid for sid in ids):
            findings.append("avd-session-host-baseline.json: missing disconnected session timeout setting")

    itar_lockdown, err = _read_lf_json(
        root / "planes/intune/profiles/settings-catalog/itar-cui-session-lockdown.json",
        "planes/intune/profiles/settings-catalog/itar-cui-session-lockdown.json",
    )
    findings.extend(err)
    if itar_lockdown is not None:
        settings_map = {
            s.get("settingId"): s.get("value")
            for s in itar_lockdown.get("settings", [])
            if isinstance(s, dict)
        }
        required_redirection_suffix = "_1"
        for key in (
            "device_vendor_msft_policy_config_remotedesktopservices_clientconnectionredirection_donotallowclipboardredirection",
            "device_vendor_msft_policy_config_remotedesktopservices_printerredirection_donotallowclientprinterredirection",
            "device_vendor_msft_policy_config_remotedesktopservices_deviceredirection_donotallowdriveredirection",
            "device_vendor_msft_policy_config_remotedesktopservices_usbredirection_donotallowusbdeviceredirection",
        ):
            val = str(settings_map.get(key, ""))
            if not val.endswith(required_redirection_suffix):
                findings.append(f"itar-cui-session-lockdown.json: {key} must restrict redirection")
        if settings_map.get("device_vendor_msft_policy_config_remotedesktopservices_avd_fenablescreencaptureprotection") != 1:
            findings.append("itar-cui-session-lockdown.json: screen capture protection must be enabled (1)")

    fslogix_excl, err = _read_lf_json(
        root / "planes/intune/profiles/settings-catalog/avd-defender-fslogix-exclusions.json",
        "planes/intune/profiles/settings-catalog/avd-defender-fslogix-exclusions.json",
    )
    findings.extend(err)
    if fslogix_excl is not None:
        allowed_ext = {".vhd", ".vhdx", ".vhd.lock", ".vhdx.lock", ".vhd.meta", ".vhdx.meta"}
        for item in fslogix_excl.get("settings", []):
            inst = item.get("settingInstance", {})
            if inst.get("settingDefinitionId") == "device_vendor_msft_policy_config_defender_excludedextensions":
                exts = {
                    v.get("value", "").lower()
                    for v in inst.get("simpleSettingCollectionValue", [])
                }
                if not exts or not exts.issubset(allowed_ext):
                    findings.append(
                        f"avd-defender-fslogix-exclusions.json: overly broad excluded extensions {sorted(exts - allowed_ext)}"
                    )

    w365_user, err = _read_lf_json(
        root / "planes/intune/profiles/win365/user-setting.json",
        "planes/intune/profiles/win365/user-setting.json",
    )
    findings.extend(err)
    if w365_user is not None and w365_user.get("localAdminEnabled") is not False:
        findings.append("planes/intune/profiles/win365/user-setting.json: localAdminEnabled must be false")

    # 3. planes/entra/
    ca_dirs = [
        root / "planes/entra/policies/conditional-access",
        root / "planes/entra/baselines/conditional-access",
    ]
    ca_files = [p for d in ca_dirs if d.is_dir() for p in sorted(d.glob("*.json"))]
    if not ca_files:
        findings.append("planes/entra: no conditional-access policy templates found")
    saw_legacy_block = False
    for ca_file in ca_files:
        rel = ca_file.relative_to(root).as_posix()
        doc, err = _read_lf_json(ca_file, rel)
        findings.extend(err)
        if doc is None:
            continue
        if doc.get("state") != "enabledForReportingButNotEnforced":
            findings.append(f"{rel}: CA state must be 'enabledForReportingButNotEnforced'")
        users = doc.get("conditions", {}).get("users", {})
        if not (users.get("excludeUsers") or users.get("excludeGroups")):
            findings.append(f"{rel}: CA policy must specify break-glass excludeUsers or excludeGroups")
        if ca_file.name == "tenant-block-legacy-auth.json":
            built_in = doc.get("grantControls", {}).get("builtInControls", [])
            clients = set(doc.get("conditions", {}).get("clientAppTypes", []))
            if "block" in built_in and {"exchangeActiveSync", "other"}.issubset(clients):
                saw_legacy_block = True
    if not saw_legacy_block:
        findings.append("planes/entra/baselines/conditional-access/tenant-block-legacy-auth.json: missing legacy auth block")

    return findings


def _contains_populated_security_waivers(node: Any) -> bool:
    if isinstance(node, dict):
        if "securityWaivers" in node:
            val = node["securityWaivers"]
            if isinstance(val, list) and len(val) > 0:
                return True
            if val not in (None, []):
                return True
        return any(_contains_populated_security_waivers(v) for v in node.values())
    if isinstance(node, list):
        return any(_contains_populated_security_waivers(v) for v in node)
    return False


def check_no_prepopulated_waivers(root: Path) -> list[str]:
    findings: list[str] = []
    exempt_rel = {"tests/deploy/fixtures/security-waivers-conformance.json"}

    scan_roots = [
        root / "parameters",
        root / "planes",
        root / "contracts/examples",
        root / "tests/deploy/fixtures",
        root / "build/tests/fixtures",
    ]
    for base in scan_roots:
        if not base.exists():
            continue
        for path in sorted(base.rglob("*")):
            if not path.is_file():
                continue
            rel = path.relative_to(root).as_posix()
            if rel in exempt_rel:
                continue
            if path.suffix == ".bicepparam":
                text = path.read_text(encoding="utf-8")
                if re.search(r"\bsecurityWaivers\b", text):
                    findings.append(f"{rel}: committed .bicepparam must not populate securityWaivers")
            elif path.suffix == ".json":
                try:
                    data = json.loads(path.read_text(encoding="utf-8"))
                except (UnicodeDecodeError, json.JSONDecodeError):
                    continue
                if _contains_populated_security_waivers(data):
                    findings.append(f"{rel}: committed preset/fixture must not ship pre-populated securityWaivers[]")

    return findings


def check_root(root: Path) -> list[str]:
    findings: list[str] = []
    findings.extend(check_schemas_and_c38(root))
    findings.extend(check_conformance_fixture(root))
    findings.extend(check_planes_overlays(root))
    findings.extend(check_no_prepopulated_waivers(root))
    return findings


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Verify ADR 0079 secure defaults, C38/waiver conformance, planes overlays, and preset hygiene."
    )
    parser.add_argument(
        "--root",
        type=Path,
        default=Path(__file__).resolve().parents[2],
        help="Repository root directory.",
    )
    args = parser.parse_args(argv)
    root = args.root.resolve()

    findings = check_root(root)
    if findings:
        for item in findings:
            print(f"FAIL {item}", file=sys.stderr)
        return 1

    print("PASS check_secure_defaults_gate: schemas, 21 waiver conformance cases, planes overlays, and preset hygiene clean")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
