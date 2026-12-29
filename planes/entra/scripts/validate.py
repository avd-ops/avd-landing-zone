#!/usr/bin/env python3
# Personal project, not for production, as is; not affiliated with the author's employer or Microsoft.
"""Validate all JSON templates, contract schemas, and no-leak guardrails in this repository."""

from __future__ import annotations

import argparse
import json
import re
import sys
from pathlib import Path
from typing import Any

ROOT = Path(__file__).resolve().parent.parent
EMAIL = re.compile(r"\b[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}\b")
ALLOWED_DOMAINS = ("example.com", "contoso.com", "contoso.onmicrosoft.us", "users.noreply.github.com")
VALID_CLOUDS = ("commercial", "usgov")
VALID_COMPLIANCE_PROFILES = ("standard", "itar-cui")
VALID_ENVS = ("dev", "test", "prod")
VALID_CA_STATES = ("enabledForReportingButNotEnforced", "enabled", "disabled")
REQUIRED_ROOT_KEYS = {
    "schema",
    "cloud",
    "complianceProfile",
    "environment",
    "prefix",
    "groups",
    "conditionalAccess",
    "entraKerberosReady",
}
REQUIRED_GROUP_KEYS = {
    "avdUsersGroupId",
    "avdAdminsGroupId",
    "sessionHostsDynamicGroupId",
    "breakGlassExcludeGroupId",
}


def validate_manifest_data(data: Any, label: str, errors: list[str]) -> None:
    if not isinstance(data, dict):
        errors.append(f"{label}: manifest root must be a JSON object")
        return

    extra_keys = set(data.keys()) - REQUIRED_ROOT_KEYS
    missing_keys = REQUIRED_ROOT_KEYS - set(data.keys())
    if missing_keys:
        errors.append(f"{label}: missing required keys: {sorted(missing_keys)}")
    if extra_keys:
        errors.append(f"{label}: unexpected keys not allowed by schema: {sorted(extra_keys)}")

    if data.get("schema") != "avd-ops-entra-manifest/v1":
        errors.append(f"{label}: schema must be 'avd-ops-entra-manifest/v1', got {data.get('schema')!r}")

    cloud = data.get("cloud")
    if cloud not in VALID_CLOUDS:
        errors.append(f"{label}: cloud must be one of {VALID_CLOUDS}, got {cloud!r}")

    profile = data.get("complianceProfile")
    if profile not in VALID_COMPLIANCE_PROFILES:
        errors.append(f"{label}: complianceProfile must be one of {VALID_COMPLIANCE_PROFILES}, got {profile!r}")

    env = data.get("environment")
    if env not in VALID_ENVS:
        errors.append(f"{label}: environment must be one of {VALID_ENVS}, got {env!r}")

    prefix = data.get("prefix")
    if not isinstance(prefix, str) or len(prefix) < 2:
        errors.append(f"{label}: prefix must be a string of minLength 2, got {prefix!r}")

    groups = data.get("groups")
    if not isinstance(groups, dict):
        errors.append(f"{label}: groups must be an object")
    else:
        for gk in REQUIRED_GROUP_KEYS:
            gv = groups.get(gk)
            if not isinstance(gv, str) or not gv.strip():
                errors.append(f"{label}: groups.{gk} must be a non-empty string")
        for opt_gk in ("win365UsersGroupId", "cloudPcDynamicGroupId"):
            if opt_gk in groups:
                opt_gv = groups.get(opt_gk)
                if not isinstance(opt_gv, str) or not opt_gv.strip():
                    errors.append(f"{label}: groups.{opt_gk} must be a non-empty string")

    ca_list = data.get("conditionalAccess")
    if not isinstance(ca_list, list):
        errors.append(f"{label}: conditionalAccess must be an array")
    else:
        for idx, item in enumerate(ca_list):
            if not isinstance(item, dict):
                errors.append(f"{label}: conditionalAccess[{idx}] must be an object")
                continue
            for req_k in ("displayName", "state", "policyId"):
                if not isinstance(item.get(req_k), str) or not item.get(req_k, "").strip():
                    errors.append(f"{label}: conditionalAccess[{idx}].{req_k} must be a non-empty string")
            if item.get("state") not in VALID_CA_STATES:
                errors.append(
                    f"{label}: conditionalAccess[{idx}].state must be one of {VALID_CA_STATES}, got {item.get('state')!r}"
                )
            if "complianceProfile" in item and item.get("complianceProfile") not in VALID_COMPLIANCE_PROFILES:
                errors.append(
                    f"{label}: conditionalAccess[{idx}].complianceProfile must be one of {VALID_COMPLIANCE_PROFILES}"
                )
            if "authenticationStrength" in item:
                strength = item.get("authenticationStrength")
                if not isinstance(strength, list) or not all(isinstance(s, str) and s.strip() for s in strength):
                    errors.append(
                        f"{label}: conditionalAccess[{idx}].authenticationStrength must be a list of non-empty strings"
                    )

    kerb = data.get("entraKerberosReady")
    if not isinstance(kerb, bool):
        errors.append(f"{label}: entraKerberosReady must be a boolean, got {kerb!r}")


EXPECTED_HARDENING_CA_TEMPLATES = (
    "tenant-block-legacy-auth.json",
    "tenant-require-mfa-all-users.json",
    "tenant-phishing-resistant-mfa-admins.json",
    "tenant-persistent-browser-kmsi.json",
    "tenant-require-compliant-device.json",
)
EXPECTED_ENTRA_CONTROL_IDS = tuple(f"ENTRA-{i:02d}" for i in range(1, 17))
DRAFT_2020_12_URI = "https://json-schema.org/draft/2020-12/schema"


def _check_recursive_no_additional_properties(node: Any, path: str, errors: list[str]) -> None:
    if isinstance(node, dict):
        node_type = node.get("type")
        is_object_schema = node_type == "object" or (isinstance(node_type, list) and "object" in node_type)
        if is_object_schema and node.get("additionalProperties") is not False:
            errors.append(f"{path}: object schema must set 'additionalProperties': false")
        for key, value in node.items():
            if isinstance(value, (dict, list)):
                _check_recursive_no_additional_properties(value, f"{path}.{key}", errors)
    elif isinstance(node, list):
        for idx, item in enumerate(node):
            if isinstance(item, (dict, list)):
                _check_recursive_no_additional_properties(item, f"{path}[{idx}]", errors)


def validate_hardening_ca_template(data: Any, rel: Path, errors: list[str]) -> None:
    if not isinstance(data, dict):
        errors.append(f"{rel}: CA template must be a JSON object")
        return

    display_name = data.get("displayName")
    if not isinstance(display_name, str) or not display_name.startswith("[avd-ops-hardening]"):
        errors.append(f"{rel}: displayName must start with '[avd-ops-hardening]', got {display_name!r}")

    if data.get("state") != "enabledForReportingButNotEnforced":
        errors.append(
            f"{rel}: state must be 'enabledForReportingButNotEnforced', got {data.get('state')!r}"
        )

    conditions = data.get("conditions")
    if not isinstance(conditions, dict):
        errors.append(f"{rel}: conditions must be a JSON object")
        return

    grant_controls = data.get("grantControls")
    session_controls = data.get("sessionControls")
    if grant_controls is None and session_controls is None:
        errors.append(f"{rel}: must define at least one of 'grantControls' or 'sessionControls'")
    if grant_controls is not None and not isinstance(grant_controls, dict):
        errors.append(f"{rel}: grantControls must be an object when present")
    if session_controls is not None and not isinstance(session_controls, dict):
        errors.append(f"{rel}: sessionControls must be an object when present")

    apps = conditions.get("applications", {})
    users = conditions.get("users", {})
    if not isinstance(apps, dict) or not isinstance(users, dict):
        errors.append(f"{rel}: conditions.applications and conditions.users must be objects")
        return

    name = rel.name
    if name == "tenant-block-legacy-auth.json":
        client_types = conditions.get("clientAppTypes", [])
        if not ("exchangeActiveSync" in client_types and "other" in client_types):
            errors.append(f"{rel}: clientAppTypes must include 'exchangeActiveSync' and 'other'")
        built_in = (grant_controls or {}).get("builtInControls", [])
        if "block" not in built_in:
            errors.append(f"{rel}: grantControls.builtInControls must include 'block'")
    elif name == "tenant-require-mfa-all-users.json":
        exclude_roles = users.get("excludeRoles", [])
        if "d29b2b05-8046-44ba-8758-1e26182fcf32" not in exclude_roles:
            errors.append(
                f"{rel}: conditions.users.excludeRoles must exclude Directory Synchronization Accounts (d29b2b05-8046-44ba-8758-1e26182fcf32)"
            )
        exclude_apps = apps.get("excludeApplications", [])
        if "0af06dc6-e4b5-4f28-818e-e78e62d137a5" in exclude_apps:
            errors.append(
                f"{rel}: must NOT exclude Windows 365 (0af06dc6-e4b5-4f28-818e-e78e62d137a5)"
            )
        built_in = (grant_controls or {}).get("builtInControls", [])
        if "mfa" not in built_in:
            errors.append(f"{rel}: grantControls.builtInControls must include 'mfa'")
    elif name == "tenant-phishing-resistant-mfa-admins.json":
        strength = (grant_controls or {}).get("authenticationStrength", {})
        if not isinstance(strength, dict) or strength.get("id") != "00000000-0000-0000-0000-000000000004":
            errors.append(
                f"{rel}: grantControls.authenticationStrength.id must be '00000000-0000-0000-0000-000000000004'"
            )
        if not users.get("includeRoles"):
            errors.append(f"{rel}: conditions.users.includeRoles must be a non-empty list")
    elif name == "tenant-persistent-browser-kmsi.json":
        if apps.get("includeApplications") != ["All"]:
            errors.append(f"{rel}: conditions.applications.includeApplications must be ['All']")
        pb = (session_controls or {}).get("persistentBrowser", {})
        if not isinstance(pb, dict) or pb.get("mode") != "never":
            errors.append(f"{rel}: sessionControls.persistentBrowser.mode must be 'never'")
        sif = (session_controls or {}).get("signInFrequency", {})
        if not isinstance(sif, dict) or sif.get("value") != 8 or sif.get("type") != "hours":
            errors.append(f"{rel}: sessionControls.signInFrequency must default to 8 hours")
    elif name == "tenant-require-compliant-device.json":
        exclude_apps = apps.get("excludeApplications", [])
        if "372140e0-b3b7-4226-8ef9-d57986796201" not in exclude_apps:
            errors.append(
                f"{rel}: conditions.applications.excludeApplications must exclude Azure Windows VM Sign-In (372140e0-b3b7-4226-8ef9-d57986796201)"
            )
        built_in = (grant_controls or {}).get("builtInControls", [])
        if "compliantDevice" not in built_in:
            errors.append(f"{rel}: grantControls.builtInControls must include 'compliantDevice'")


def validate_hardening_baseline(
    baseline_path: Path, schema_path: Path, errors: list[str]
) -> None:
    if not schema_path.is_file():
        errors.append("contracts/entra-hardening-baseline.schema.json: missing baseline schema file")
        return
    try:
        schema_data = json.loads(schema_path.read_text(encoding="utf-8"))
    except (OSError, UnicodeDecodeError, json.JSONDecodeError) as exc:
        errors.append(f"contracts/entra-hardening-baseline.schema.json: invalid JSON: {exc}")
        return

    if schema_data.get("$schema") != DRAFT_2020_12_URI:
        errors.append(
            f"contracts/entra-hardening-baseline.schema.json: $schema must be {DRAFT_2020_12_URI!r}"
        )
    _check_recursive_no_additional_properties(
        schema_data, "contracts/entra-hardening-baseline.schema.json", errors
    )

    if not baseline_path.is_file():
        errors.append("baselines/tenant-hardening-baseline.json: missing hardening baseline file")
        return
    try:
        baseline_data = json.loads(baseline_path.read_text(encoding="utf-8"))
    except (OSError, UnicodeDecodeError, json.JSONDecodeError) as exc:
        errors.append(f"baselines/tenant-hardening-baseline.json: invalid JSON: {exc}")
        return

    try:
        import jsonschema  # type: ignore

        validator = jsonschema.Draft202012Validator(schema_data)
        for err in sorted(validator.iter_errors(baseline_data), key=lambda e: list(e.path)):
            loc = ".".join(str(p) for p in err.path) or "<root>"
            errors.append(f"baselines/tenant-hardening-baseline.json: schema error at {loc}: {err.message}")
    except ImportError:
        pass

    controls = baseline_data.get("controls", []) if isinstance(baseline_data, dict) else []
    control_ids = [c.get("controlId") for c in controls if isinstance(c, dict)]
    if sorted(control_ids) != sorted(EXPECTED_ENTRA_CONTROL_IDS):
        errors.append(
            f"baselines/tenant-hardening-baseline.json: controls must cover {EXPECTED_ENTRA_CONTROL_IDS[0]}..{EXPECTED_ENTRA_CONTROL_IDS[-1]}, got {control_ids}"
        )

    for c in controls:
        if isinstance(c, dict) and c.get("controlId") == "ENTRA-13":
            templates = c.get("conditionalAccessTemplates", [])
            for tpl_rel in templates:
                if not (ROOT / tpl_rel).is_file():
                    errors.append(
                        f"baselines/tenant-hardening-baseline.json: missing referenced CA template {tpl_rel}"
                    )


def validate_repo(manifest_path: Path | None = None) -> list[str]:
    errors: list[str] = []

    schema_file = ROOT / "contracts" / "entra-manifest.schema.json"
    if not schema_file.is_file():
        errors.append("contracts/entra-manifest.schema.json: missing contract schema file")

    c26_file = ROOT / "contracts" / "cloud-environments.json"
    if not c26_file.is_file():
        errors.append("contracts/cloud-environments.json: missing C26 cloud environments contract file")
    else:
        try:
            c26_data = json.loads(c26_file.read_text(encoding="utf-8"))
            if c26_data.get("schema") != "avd-cloud-environments/v1":
                errors.append("contracts/cloud-environments.json: schema must be 'avd-cloud-environments/v1'")
            clouds = c26_data.get("clouds", {})
            for req_cloud in VALID_CLOUDS:
                if req_cloud not in clouds:
                    errors.append(f"contracts/cloud-environments.json: missing clouds.{req_cloud}")
        except Exception as exc:
            errors.append(f"contracts/cloud-environments.json: invalid JSON: {exc}")

    validate_hardening_baseline(
        ROOT / "baselines" / "tenant-hardening-baseline.json",
        ROOT / "contracts" / "entra-hardening-baseline.schema.json",
        errors,
    )

    ca_baseline_dir = ROOT / "baselines" / "conditional-access"
    for expected_tpl in EXPECTED_HARDENING_CA_TEMPLATES:
        if not (ca_baseline_dir / expected_tpl).is_file():
            errors.append(f"baselines/conditional-access/{expected_tpl}: missing hardening CA template")

    for jf in ROOT.rglob("*.json"):
        if ".git" in jf.parts:
            continue
        rel = jf.relative_to(ROOT)
        try:
            data = json.loads(jf.read_text(encoding="utf-8"))
        except Exception as exc:
            errors.append(f"{rel}: invalid JSON: {exc}")
            continue
        if not isinstance(data, (dict, list)):
            errors.append(f"{rel}: root must be object or array")
            continue

        if jf.parent == ROOT / "policies" / "conditional-access" and isinstance(data, dict):
            for req in ("displayName", "state", "conditions"):
                if req not in data:
                    errors.append(f"{rel}: missing required key '{req}'")
            if data.get("state") not in VALID_CA_STATES:
                errors.append(f"{rel}: invalid state {data.get('state')!r}")
        elif jf.parent == ca_baseline_dir and jf.name.startswith("tenant-"):
            validate_hardening_ca_template(data, rel, errors)

    for shf in ROOT.rglob("*.sh"):
        if ".git" in shf.parts:
            continue
        raw_bytes = shf.read_bytes()
        if b"\r\n" in raw_bytes:
            errors.append(f"{shf.relative_to(ROOT)}: contains CRLF line endings; must use LF (\\n)")

    for tf in ROOT.rglob("*"):
        if ".git" in tf.parts or not tf.is_file():
            continue
        try:
            text = tf.read_text(encoding="utf-8")
        except Exception:
            continue
        for m in EMAIL.finditer(text):
            addr = m.group(0)
            if not any(addr.endswith("@" + d) for d in ALLOWED_DOMAINS):
                errors.append(f"{tf.relative_to(ROOT)}: disallowed email address {addr}")

    if manifest_path is not None:
        if not manifest_path.is_file():
            errors.append(f"{manifest_path}: manifest file does not exist")
        else:
            try:
                manifest_data = json.loads(manifest_path.read_text(encoding="utf-8"))
                validate_manifest_data(manifest_data, str(manifest_path), errors)
            except Exception as exc:
                errors.append(f"{manifest_path}: invalid JSON: {exc}")

    return errors


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--manifest", type=Path, default=None, help="Path to an entra-manifest.json file to validate")
    args = parser.parse_args(argv)

    errors = validate_repo(args.manifest)
    if errors:
        for e in errors:
            print(f"::error::{e}")
        return 1

    print("All JSON templates, schemas, and leak checks passed.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
