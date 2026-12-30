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

from jsonschema import Draft202012Validator, SchemaError

ROOT = Path(__file__).resolve().parent.parent
EMAIL = re.compile(r"\b[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}\b")
FILTER_DEVICE_PROP_RE = re.compile(r"\bdevice\.([A-Za-z][A-Za-z0-9]*)\b")
INTUNE_WINDOWS_FILTER_DEVICE_PROPERTIES = frozenset(
    {
        "cpuArchitecture",
        "deviceCategory",
        "deviceName",
        "deviceOwnership",
        "deviceTrustType",
        "enrollmentProfileName",
        "manufacturer",
        "model",
        "operatingSystemSKU",
        "operatingSystemVersion",
        "osVersion",
    }
)
SECRET_PATTERNS = (
    re.compile(r"-----BEGIN (?:RSA |EC )?PRIVATE KEY-----"),
    re.compile(r"(?i)\b(?:client_secret|api_key|access_token)\s*[:=]\s*['\"][A-Za-z0-9_\-~.]{16,}['\"]"),
)
ALLOWED_DOMAINS = ("example.com", "contoso.com", "users.noreply.github.com")


def validate_intune_manifest(data: Any, label: str, schema: dict[str, Any]) -> list[str]:
    """Validate an intune-manifest.json payload against contracts/intune-manifest.schema.json."""
    errs: list[str] = []
    if not isinstance(data, dict):
        return [f"{label}: manifest root must be a JSON object"]

    required_fields = schema.get(
        "required",
        [
            "schema",
            "environment",
            "targetDeviceGroupId",
            "settingsCatalogProfiles",
            "compliancePolicyId",
        ],
    )
    allowed_props = set(schema.get("properties", {}).keys())

    for req in required_fields:
        if req not in data:
            errs.append(f"{label}: missing required field '{req}'")

    if schema.get("additionalProperties") is False and allowed_props:
        for key in data:
            if key not in allowed_props:
                errs.append(f"{label}: unexpected property '{key}'")

    if "schema" in data and data["schema"] != "avd-ops-intune-manifest/v1":
        errs.append(
            f"{label}: 'schema' must equal 'avd-ops-intune-manifest/v1' (got {data['schema']!r})"
        )

    if "environment" in data and data["environment"] not in ("dev", "test", "prod"):
        errs.append(
            f"{label}: 'environment' must be one of dev, test, prod (got {data['environment']!r})"
        )

    if "cloud" in data and data["cloud"] not in ("commercial", "usgov"):
        errs.append(
            f"{label}: 'cloud' must be one of commercial, usgov (got {data['cloud']!r})"
        )

    if "complianceProfile" in data and data["complianceProfile"] not in ("standard", "itar-cui"):
        errs.append(
            f"{label}: 'complianceProfile' must be one of standard, itar-cui (got {data['complianceProfile']!r})"
        )

    if "targetDeviceGroupId" in data:
        if not isinstance(data["targetDeviceGroupId"], str) or not data["targetDeviceGroupId"].strip():
            errs.append(f"{label}: 'targetDeviceGroupId' must be a non-empty string")

    if "settingsCatalogProfiles" in data:
        profiles = data["settingsCatalogProfiles"]
        if not isinstance(profiles, list) or not profiles:
            errs.append(f"{label}: 'settingsCatalogProfiles' must be a non-empty array of strings")
        elif not all(isinstance(item, str) and item.strip() for item in profiles):
            errs.append(f"{label}: all items in 'settingsCatalogProfiles' must be non-empty strings")

    if "compliancePolicyId" in data:
        if not isinstance(data["compliancePolicyId"], str) or not data["compliancePolicyId"].strip():
            errs.append(f"{label}: 'compliancePolicyId' must be a non-empty string")

    if "assignmentFilters" in data:
        af = data["assignmentFilters"]
        if not isinstance(af, dict):
            errs.append(f"{label}: 'assignmentFilters' must be a JSON object")
        else:
            for fk, fv in af.items():
                if not isinstance(fv, str) or not fv.strip():
                    errs.append(f"{label}: 'assignmentFilters.{fk}' must be a non-empty string")

    if "win365" in data:
        w365 = data["win365"]
        if not isinstance(w365, dict):
            errs.append(f"{label}: 'win365' must be a JSON object")
        else:
            for req_w in ("provisioningPolicyIds", "userSettingsIds"):
                if req_w not in w365:
                    errs.append(f"{label}: missing required field 'win365.{req_w}'")
                elif not isinstance(w365[req_w], list) or not all(
                    isinstance(x, str) and x.strip() for x in w365[req_w]
                ):
                    errs.append(f"{label}: 'win365.{req_w}' must be an array of non-empty strings")

    return errs


def validate_cloud_environments_contract(data: Any, rel_path: Path) -> list[str]:
    """Validate contracts/cloud-environments.json (C26)."""
    errs: list[str] = []
    if not isinstance(data, dict):
        return [f"{rel_path}: contract root must be an object"]
    if data.get("schema") != "avd-cloud-environments/v1":
        errs.append(f"{rel_path}: 'schema' must equal 'avd-cloud-environments/v1'")
    clouds = data.get("clouds")
    if not isinstance(clouds, dict):
        errs.append(f"{rel_path}: 'clouds' must be an object")
        return errs
    for cloud_id, expected_graph in (
        ("commercial", "https://graph.microsoft.com"),
        ("usgov", "https://graph.microsoft.us"),
    ):
        c_obj = clouds.get(cloud_id)
        if not isinstance(c_obj, dict):
            errs.append(f"{rel_path}: missing clouds.{cloud_id}")
            continue
        if c_obj.get("graphEndpoint") != expected_graph:
            errs.append(
                f"{rel_path}: clouds.{cloud_id}.graphEndpoint must equal {expected_graph!r}"
            )
        caps = c_obj.get("capabilities")
        if not isinstance(caps, dict):
            errs.append(f"{rel_path}: clouds.{cloud_id}.capabilities must be an object")
    return errs


def validate_settings_catalog_profile(data: Any, rel_path: Path) -> list[str]:
    """Validate a Settings Catalog profile template."""
    errs: list[str] = []
    if not isinstance(data, dict):
        return [f"{rel_path}: profile root must be an object"]
    for req in ("name", "description", "platforms", "technologies", "settings"):
        if req not in data:
            errs.append(f"{rel_path}: missing required key '{req}'")
    if "name" in data and (not isinstance(data["name"], str) or not data["name"].startswith("[avd-ops]")):
        errs.append(f"{rel_path}: 'name' must be a string starting with '[avd-ops]'")
    if "complianceProfile" in data and data["complianceProfile"] not in ("standard", "itar-cui"):
        errs.append(
            f"{rel_path}: 'complianceProfile' must be one of standard, itar-cui"
        )
    if "targetFilters" in data:
        tf = data["targetFilters"]
        filters_dir = ROOT / "profiles" / "filters"
        available_filters = {p.stem for p in filters_dir.glob("*.json")} if filters_dir.is_dir() else set()
        if not isinstance(tf, list) or not tf:
            errs.append(f"{rel_path}: 'targetFilters' must be a non-empty list of filter names")
        else:
            for item in tf:
                if not isinstance(item, str) or not item.strip():
                    errs.append(f"{rel_path}: 'targetFilters' items must be non-empty strings")
                elif item not in available_filters:
                    errs.append(f"{rel_path}: unknown assignment filter '{item}' in 'targetFilters'")
                elif item == "physical-desktop":
                    errs.append(f"{rel_path}: 'targetFilters' must not target 'physical-desktop'")
    if "settings" in data:
        if not isinstance(data["settings"], list) or not data["settings"]:
            errs.append(f"{rel_path}: 'settings' must be a non-empty list")
        else:
            for idx, item in enumerate(data["settings"]):
                if not isinstance(item, dict):
                    errs.append(f"{rel_path}: settings[{idx}] must be an object")
                elif "settingId" not in item and "settingInstance" not in item:
                    errs.append(
                        f"{rel_path}: settings[{idx}] must contain 'settingId' or 'settingInstance'"
                    )
    return errs


def validate_compliance_profile(data: Any, rel_path: Path) -> list[str]:
    """Validate a compliance policy template."""
    errs: list[str] = []
    if not isinstance(data, dict):
        return [f"{rel_path}: compliance profile root must be an object"]
    if data.get("@odata.type") != "#microsoft.graph.windows10CompliancePolicy":
        errs.append(
            f"{rel_path}: '@odata.type' must be '#microsoft.graph.windows10CompliancePolicy'"
        )
    display_name = data.get("displayName")
    if not isinstance(display_name, str) or not display_name.startswith("[avd-ops]"):
        errs.append(f"{rel_path}: 'displayName' must be a string starting with '[avd-ops]'")
    return errs


def validate_assignment_filter(data: Any, rel_path: Path) -> list[str]:
    """Validate a platform assignment filter template."""
    errs: list[str] = []
    if not isinstance(data, dict):
        return [f"{rel_path}: filter root must be an object"]
    for req in ("displayName", "description", "platform", "rule"):
        if req not in data:
            errs.append(f"{rel_path}: missing required key '{req}'")
    display_name = data.get("displayName")
    if not isinstance(display_name, str) or not display_name.startswith("[avd-ops]"):
        errs.append(f"{rel_path}: 'displayName' must be a string starting with '[avd-ops]'")
    if data.get("platform") != "windows10AndLater":
        errs.append(f"{rel_path}: 'platform' must be 'windows10AndLater'")
    rule = data.get("rule")
    if not isinstance(rule, str) or not rule.strip():
        errs.append(f"{rel_path}: 'rule' must be a non-empty string")
    else:
        for prop in FILTER_DEVICE_PROP_RE.findall(rule):
            if prop not in INTUNE_WINDOWS_FILTER_DEVICE_PROPERTIES:
                errs.append(
                    f"{rel_path}: unsupported Intune assignment filter property 'device.{prop}' in rule"
                )
    return errs


def validate_win365_profile(data: Any, rel_path: Path) -> list[str]:
    """Validate a Windows 365 provisioning policy or user setting template."""
    errs: list[str] = []
    if not isinstance(data, dict):
        return [f"{rel_path}: Windows 365 profile root must be an object"]
    display_name = data.get("displayName")
    if not isinstance(display_name, str) or not display_name.startswith("[avd-ops]"):
        errs.append(f"{rel_path}: 'displayName' must be a string starting with '[avd-ops]'")
    if "enableSingleSignOn" in data and data.get("enableSingleSignOn") is not True:
        errs.append(f"{rel_path}: 'enableSingleSignOn' must be True on Windows 365 provisioning policies")
    if "localAdminEnabled" in data and data.get("localAdminEnabled") is not False:
        errs.append(f"{rel_path}: 'localAdminEnabled' must be False on Windows 365 user settings")
    if "domainJoinConfigurations" in data:
        dj_configs = data["domainJoinConfigurations"]
        if not isinstance(dj_configs, list):
            errs.append(f"{rel_path}: 'domainJoinConfigurations' must be a list")
        else:
            valid_dj_types = {"azureADJoin", "hybridAzureADJoin"}
            for idx, cfg in enumerate(dj_configs):
                if isinstance(cfg, dict) and "domainJoinType" in cfg:
                    dj_type = cfg["domainJoinType"]
                    if dj_type not in valid_dj_types:
                        errs.append(
                            f"{rel_path}: 'domainJoinConfigurations[{idx}].domainJoinType' must be one of "
                            f"{sorted(valid_dj_types)}, got {dj_type!r}"
                        )
    mmd = data.get("microsoftManagedDesktop")
    if isinstance(mmd, dict) and mmd.get("profile") == "":
        errs.append(f"{rel_path}: 'microsoftManagedDesktop.profile' must not be an empty string")
    rp_setting = data.get("restorePointSetting")
    if isinstance(rp_setting, dict) and "frequencyInHours" in rp_setting:
        errs.append(
            f"{rel_path}: deprecated 'restorePointSetting.frequencyInHours' is not allowed; "
            "use 'frequencyType' and 'userRestoreEnabled'"
        )
    if data.get("@odata.type") == "#microsoft.graph.windows10CompliancePolicy":
        errs.extend(validate_compliance_profile(data, rel_path))
        for unsupported_key in ("bitLockerEnabled", "storageRequireEncryption", "secureBootEnabled"):
            if data.get(unsupported_key) is not False:
                errs.append(
                    f"{rel_path}: Windows 365 compliance policy must set '{unsupported_key}' to False "
                    "(guest BitLocker/storage encryption/Secure Boot report Not Compliant or Not Applicable on Cloud PCs)"
                )
    return errs


def assert_recursive_no_additional_properties(node: Any, label: str, path: str = "$") -> list[str]:
    """Ensure every object schema node specifies additionalProperties: false."""
    errs: list[str] = []
    if not isinstance(node, dict):
        return errs

    node_type = node.get("type")
    is_object = node_type == "object" or (isinstance(node_type, list) and "object" in node_type)
    if is_object and node.get("additionalProperties") is not False:
        errs.append(f"{label}: object schema at '{path}' must set additionalProperties: false")

    for container_key in ("properties", "$defs", "definitions"):
        container = node.get(container_key)
        if isinstance(container, dict):
            for prop_name, sub_schema in container.items():
                errs.extend(
                    assert_recursive_no_additional_properties(
                        sub_schema, label, f"{path}.{container_key}.{prop_name}"
                    )
                )

    for single_key in ("items", "additionalProperties", "not"):
        sub = node.get(single_key)
        if isinstance(sub, dict):
            errs.extend(assert_recursive_no_additional_properties(sub, label, f"{path}.{single_key}"))

    for list_key in ("allOf", "anyOf", "oneOf", "prefixItems"):
        sub_list = node.get(list_key)
        if isinstance(sub_list, list):
            for idx, item in enumerate(sub_list):
                errs.extend(assert_recursive_no_additional_properties(item, label, f"{path}.{list_key}[{idx}]"))

    return errs


def validate_enrollment_profile(data: Any, rel_path: Path) -> list[str]:
    """Validate an Intune enrollment restriction bundle or device limit template."""
    errs: list[str] = []
    if not isinstance(data, dict):
        return [f"{rel_path}: enrollment profile root must be an object"]

    if data.get("schema") == "avd-ops-intune-platform-restrictions/v1":
        policies = data.get("policies")
        if not isinstance(policies, list) or not policies:
            return [f"{rel_path}: 'policies' must be a non-empty array"]
        allowed_platforms = {"windows", "ios", "android", "androidForWork", "mac", "linux"}
        required_platforms = {"windows", "ios", "android", "androidForWork", "mac"}
        seen_platforms: set[str] = set()
        win_personal_blocked: bool | None = None
        for idx, pol in enumerate(policies):
            item_label = f"{rel_path}: policies[{idx}]"
            if not isinstance(pol, dict):
                errs.append(f"{item_label} must be an object")
                continue
            if pol.get("@odata.type") != "#microsoft.graph.deviceEnrollmentPlatformRestrictionConfiguration":
                errs.append(
                    f"{item_label}['@odata.type'] must be '#microsoft.graph.deviceEnrollmentPlatformRestrictionConfiguration'"
                )
            display_name = pol.get("displayName")
            if not isinstance(display_name, str) or not display_name.startswith("[avd-ops-hardening]"):
                errs.append(f"{item_label}.displayName must start with '[avd-ops-hardening]'")
            platform_type = pol.get("platformType")
            if not isinstance(platform_type, str) or platform_type not in allowed_platforms:
                errs.append(
                    f"{item_label}.platformType must be one of {sorted(allowed_platforms)}"
                )
            elif platform_type in seen_platforms:
                errs.append(f"{item_label}.platformType '{platform_type}' is duplicated")
            else:
                seen_platforms.add(platform_type)
            restriction = pol.get("platformRestriction")
            if not isinstance(restriction, dict):
                errs.append(f"{item_label}.platformRestriction must be an object")
                continue
            if restriction.get("@odata.type") != "#microsoft.graph.deviceEnrollmentPlatformRestriction":
                errs.append(
                    f"{item_label}['platformRestriction']['@odata.type'] must be '#microsoft.graph.deviceEnrollmentPlatformRestriction'"
                )
            for flag in ("platformBlocked", "personalDeviceEnrollmentBlocked"):
                if not isinstance(restriction.get(flag), bool):
                    errs.append(f"{item_label}.platformRestriction.{flag} must be a boolean")
            if platform_type == "windows":
                win_personal_blocked = restriction.get("personalDeviceEnrollmentBlocked")
        missing = sorted(required_platforms - seen_platforms)
        if missing:
            errs.append(f"{rel_path}: missing required platformType entries: {missing}")
        if "windows" in seen_platforms and win_personal_blocked is not True:
            errs.append(
                f"{rel_path}: windows policy 'platformRestriction.personalDeviceEnrollmentBlocked' must be true"
            )
        return errs

    odata_type = data.get("@odata.type")
    if odata_type == "#microsoft.graph.deviceEnrollmentLimitConfiguration":
        display_name = data.get("displayName")
        if not isinstance(display_name, str) or not display_name.startswith("[avd-ops-hardening]"):
            errs.append(f"{rel_path}: 'displayName' must start with '[avd-ops-hardening]'")
        limit = data.get("limit")
        if not isinstance(limit, int) or isinstance(limit, bool) or not (1 <= limit <= 15):
            errs.append(f"{rel_path}: 'limit' must be an integer between 1 and 15")
    else:
        errs.append(
            f"{rel_path}: must use schema 'avd-ops-intune-platform-restrictions/v1' with per-platform "
            "'#microsoft.graph.deviceEnrollmentPlatformRestrictionConfiguration' policies or "
            "'@odata.type' = '#microsoft.graph.deviceEnrollmentLimitConfiguration' "
            "(single-policy multi-platform '#microsoft.graph.deviceEnrollmentPlatformRestrictionsConfiguration' POST is rejected by live Intune)"
        )
    return errs


def validate_hardening_baseline(data: Any, rel_path: Path, schema: dict[str, Any]) -> list[str]:
    """Validate baselines/tenant-hardening-baseline.json against intune-hardening-baseline.schema.json."""
    errs: list[str] = []
    validator = Draft202012Validator(schema)
    for error in sorted(validator.iter_errors(data), key=lambda e: list(e.absolute_path)):
        path = ".".join(str(p) for p in error.absolute_path) or "$"
        errs.append(f"{rel_path}: schema validation failed at '{path}': {error.message}")

    if not isinstance(data, dict):
        return errs

    controls = data.get("controls")
    if isinstance(controls, list):
        ids = [c.get("controlId") for c in controls if isinstance(c, dict)]
        expected_ids = [f"INTUNE-0{i}" for i in range(1, 7)]
        if ids != expected_ids:
            errs.append(f"{rel_path}: controls must cover exact sequence {expected_ids} (got {ids})")

        expected_tiers = {
            "INTUNE-01": "TierB",
            "INTUNE-02": "TierB",
            "INTUNE-03": "TierA",
            "INTUNE-04": "DriftAuditOnly",
            "INTUNE-05": "TierA",
            "INTUNE-06": "TierB",
        }
        for ctrl in controls:
            if not isinstance(ctrl, dict):
                continue
            cid = ctrl.get("controlId")
            if cid in expected_tiers and ctrl.get("tier") != expected_tiers[cid]:
                errs.append(
                    f"{rel_path}: {cid} tier must be {expected_tiers[cid]!r} (got {ctrl.get('tier')!r})"
                )
            for ref in ctrl.get("profileRefs", []):
                if not isinstance(ref, str):
                    continue
                target = (ROOT / ref).resolve()
                try:
                    target.relative_to(ROOT.resolve())
                except ValueError:
                    errs.append(f"{rel_path}: {cid} profileRef '{ref}' escapes repository root")
                    continue
                if not target.is_file():
                    errs.append(f"{rel_path}: {cid} profileRef '{ref}' does not exist")
    return errs


def validate_app_manifest(data: Any, rel_path: Path) -> list[str]:
    """Validate a declarative core host app manifest (avd-assess methods/intune.md step 8)."""
    errs: list[str] = []
    if not isinstance(data, dict):
        return [f"{rel_path}: app manifest root must be an object"]
    name = data.get("name")
    if not isinstance(name, str) or not name.startswith("[avd-ops]"):
        errs.append(f"{rel_path}: 'name' must be a string starting with '[avd-ops]'")
    if "targetFilters" in data:
        tf = data["targetFilters"]
        if not isinstance(tf, list) or "physical-desktop" in tf:
            errs.append(f"{rel_path}: 'targetFilters' must be a list not targeting 'physical-desktop'")
    apps = data.get("apps")
    if not isinstance(apps, list) or not apps:
        errs.append(f"{rel_path}: 'apps' must be a non-empty list")
        return errs
    for idx, app in enumerate(apps):
        if not isinstance(app, dict):
            errs.append(f"{rel_path}: apps[{idx}] must be an object")
            continue
        if app.get("installContext") != "system":
            errs.append(f"{rel_path}: apps[{idx}].installContext must be 'system'")
        if app.get("intent") != "required":
            errs.append(f"{rel_path}: apps[{idx}].intent must be 'required'")
        if app.get("targetType") != "deviceGroup":
            errs.append(f"{rel_path}: apps[{idx}].targetType must be 'deviceGroup'")
    return errs


def scan_text_for_leaks(text: str, label: str) -> list[str]:
    """Check text content for disallowed emails or leaked secret patterns."""
    errs: list[str] = []
    for match in EMAIL.finditer(text):
        addr = match.group(0)
        if not any(addr.endswith("@" + domain) for domain in ALLOWED_DOMAINS):
            errs.append(f"{label}: disallowed email address {addr}")
    for pat in SECRET_PATTERNS:
        if pat.search(text):
            errs.append(f"{label}: potential secret or private key pattern detected")
    return errs


def run_validation(manifest_path: Path | None = None) -> list[str]:
    """Run repository and optional manifest validation, returning any errors."""
    errors: list[str] = []

    schema_file = ROOT / "contracts" / "intune-manifest.schema.json"
    try:
        schema_data = json.loads(schema_file.read_text(encoding="utf-8"))
    except Exception as exc:
        return [f"contracts/intune-manifest.schema.json: failed to load schema: {exc}"]

    c26_file = ROOT / "contracts" / "cloud-environments.json"
    if not c26_file.is_file():
        errors.append("contracts/cloud-environments.json: missing C26 cloud environments contract")
    else:
        try:
            c26_data = json.loads(c26_file.read_text(encoding="utf-8"))
            errors.extend(validate_cloud_environments_contract(c26_data, c26_file.relative_to(ROOT)))
        except Exception as exc:
            errors.append(f"contracts/cloud-environments.json: invalid JSON: {exc}")

    hardening_schema_file = ROOT / "contracts" / "intune-hardening-baseline.schema.json"
    hardening_schema_data: dict[str, Any] | None = None
    if not hardening_schema_file.is_file():
        errors.append("contracts/intune-hardening-baseline.schema.json: missing hardening baseline schema")
    else:
        try:
            hardening_schema_data = json.loads(hardening_schema_file.read_text(encoding="utf-8"))
            Draft202012Validator.check_schema(hardening_schema_data)
            if hardening_schema_data.get("$schema") != "https://json-schema.org/draft/2020-12/schema":
                errors.append(
                    "contracts/intune-hardening-baseline.schema.json: '$schema' must be Draft 2020-12"
                )
            errors.extend(
                assert_recursive_no_additional_properties(
                    hardening_schema_data, "contracts/intune-hardening-baseline.schema.json"
                )
            )
        except (OSError, json.JSONDecodeError, SchemaError) as exc:
            errors.append(f"contracts/intune-hardening-baseline.schema.json: invalid schema: {exc}")
            hardening_schema_data = None

    for req_enrollment in ("platform-restrictions.json", "device-limit-restriction.json"):
        if not (ROOT / "profiles" / "enrollment" / req_enrollment).is_file():
            errors.append(f"profiles/enrollment/{req_enrollment}: missing enrollment template")

    hardening_baseline_file = ROOT / "baselines" / "tenant-hardening-baseline.json"
    if not hardening_baseline_file.is_file():
        errors.append("baselines/tenant-hardening-baseline.json: missing tenant hardening baseline")
    elif hardening_schema_data is not None:
        try:
            hb_data = json.loads(hardening_baseline_file.read_text(encoding="utf-8"))
            errors.extend(
                validate_hardening_baseline(
                    hb_data, hardening_baseline_file.relative_to(ROOT), hardening_schema_data
                )
            )
        except (OSError, json.JSONDecodeError) as exc:
            errors.append(f"baselines/tenant-hardening-baseline.json: invalid JSON: {exc}")

    for jf in sorted(ROOT.rglob("*.json")):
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

        if jf.parent == ROOT / "profiles" / "settings-catalog":
            errors.extend(validate_settings_catalog_profile(data, rel))
        elif jf.parent == ROOT / "profiles" / "compliance":
            errors.extend(validate_compliance_profile(data, rel))
        elif jf.parent == ROOT / "profiles" / "filters":
            errors.extend(validate_assignment_filter(data, rel))
        elif jf.parent == ROOT / "profiles" / "win365":
            errors.extend(validate_win365_profile(data, rel))
        elif jf.parent == ROOT / "profiles" / "apps":
            errors.extend(validate_app_manifest(data, rel))
        elif jf.parent == ROOT / "profiles" / "enrollment":
            errors.extend(validate_enrollment_profile(data, rel))

    for tf in sorted(ROOT.rglob("*")):
        if ".git" in tf.parts or "__pycache__" in tf.parts or not tf.is_file():
            continue
        try:
            text = tf.read_text(encoding="utf-8")
        except Exception:
            continue
        errors.extend(scan_text_for_leaks(text, str(tf.relative_to(ROOT))))

    if manifest_path is not None:
        resolved = manifest_path.resolve()
        label = str(manifest_path)
        if not resolved.is_file():
            errors.append(f"{label}: manifest file does not exist")
        else:
            try:
                raw_manifest = resolved.read_text(encoding="utf-8")
                manifest_data = json.loads(raw_manifest)
            except Exception as exc:
                errors.append(f"{label}: invalid JSON: {exc}")
            else:
                errors.extend(validate_intune_manifest(manifest_data, label, schema_data))
                errors.extend(scan_text_for_leaks(raw_manifest, label))

    return errors


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Validate avd-intune JSON templates, schemas, and no-leak rules."
    )
    parser.add_argument(
        "--manifest",
        type=Path,
        default=None,
        help="Optional path to an emitted intune-manifest.json to validate against the contract schema.",
    )
    args = parser.parse_args(argv)

    errors = run_validation(manifest_path=args.manifest)
    if errors:
        for err in errors:
            print(f"::error::{err}")
        return 1

    print("All JSON templates, schemas, and leak checks passed.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
