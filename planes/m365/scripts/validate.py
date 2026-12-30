#!/usr/bin/env python3
"""Validate all JSON templates, contract schemas, manifests, and no-leak guardrails in this repository."""

from __future__ import annotations

import argparse
import json
import os
import re
import stat
import subprocess
import sys
from pathlib import Path
from typing import Any

from jsonschema import Draft202012Validator, SchemaError

ROOT = Path(__file__).resolve().parent.parent
REPO_ROOT = ROOT.parent.parent
SCHEMA_PATH = ROOT / "contracts" / "m365-manifest.schema.json"
HARDENING_SCHEMA_PATH = ROOT / "contracts" / "m365-hardening-baseline.schema.json"
CLOUD_ENV_PATH = ROOT / "contracts" / "cloud-environments.json"
DEFAULT_BASELINE_PATH = ROOT / "baselines" / "vdi-workplace-baseline.json"
HARDENING_BASELINE_PATH = ROOT / "baselines" / "tenant-hardening-baseline.json"
HANDOFF_SCHEMA_PATH = REPO_ROOT / "contracts" / "schemas" / "m365-greenfield-handoff.schema.json"
EMPTY_GUID = "00000000-0000-0000-0000-000000000000"

EMAIL = re.compile(r"\b[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}\b")
ALLOWED_DOMAINS = ("example.com", "contoso.com", "users.noreply.github.com")
JWT_PATTERN = re.compile(r"\beyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\b")


def check_text_leaks(text: str, label: str, errors: list[str]) -> None:
    """Ensure text does not contain disallowed email domains or raw bearer tokens."""
    for match in EMAIL.finditer(text):
        addr = match.group(0)
        if not any(addr.lower().endswith("@" + d) for d in ALLOWED_DOMAINS):
            errors.append(f"{label}: disallowed email address {addr}")
    if JWT_PATTERN.search(text):
        errors.append(f"{label}: potential raw JWT token detected")


def validate_cloud_environments(data: Any, label: str, errors: list[str]) -> None:
    """Validate C26 contracts/cloud-environments.json structure and required cloud profiles."""
    if not isinstance(data, dict):
        errors.append(f"{label}: C26 root must be a JSON object")
        return
    if data.get("schema") != "avd-cloud-environments/v1":
        errors.append(f"{label}: C26 'schema' must equal 'avd-cloud-environments/v1'")
    clouds = data.get("clouds")
    if not isinstance(clouds, dict):
        errors.append(f"{label}: C26 'clouds' must be an object")
        return

    expected_clouds = {
        "commercial": {
            "azCloudName": "AzureCloud",
            "psEnvironmentName": "AzureCloud",
            "entraEnvironment": "Global",
            "graphEndpoint": "https://graph.microsoft.com",
        },
        "usgov": {
            "azCloudName": "AzureUSGovernment",
            "psEnvironmentName": "AzureUSGovernment",
            "entraEnvironment": "USGov",
            "graphEndpoint": "https://graph.microsoft.us",
        },
    }
    for cloud_id, expected in expected_clouds.items():
        profile = clouds.get(cloud_id)
        if not isinstance(profile, dict):
            errors.append(f"{label}: missing cloud profile '{cloud_id}'")
            continue
        for key, exp_val in expected.items():
            if profile.get(key) != exp_val:
                errors.append(f"{label}: clouds.{cloud_id}.{key} must equal {exp_val!r} (got {profile.get(key)!r})")


def validate_baseline_data(data: Any, label: str, errors: list[str]) -> None:
    """Validate the structure and values of baselines/vdi-workplace-baseline.json."""
    if not isinstance(data, dict):
        errors.append(f"{label}: baseline root must be a JSON object")
        return

    name = data.get("name")
    if not isinstance(name, str) or not name.strip():
        errors.append(f"{label}: 'name' must be a non-empty string")

    onedrive = data.get("oneDrive")
    if not isinstance(onedrive, dict):
        errors.append(f"{label}: 'oneDrive' must be an object")
    else:
        if not isinstance(onedrive.get("silentAccountConfig"), bool):
            errors.append(f"{label}: 'oneDrive.silentAccountConfig' must be a boolean")
        kfm = onedrive.get("knownFolderMove")
        valid_folders = {"Desktop", "Documents", "Pictures"}
        if not isinstance(kfm, list) or not kfm or not all(isinstance(x, str) and x in valid_folders for x in kfm):
            errors.append(f"{label}: 'oneDrive.knownFolderMove' must be a non-empty list of {sorted(valid_folders)}")
        if not isinstance(onedrive.get("filesOnDemand"), bool):
            errors.append(f"{label}: 'oneDrive.filesOnDemand' must be a boolean")

    teams = data.get("teamsVdi")
    if not isinstance(teams, dict):
        errors.append(f"{label}: 'teamsVdi' must be an object")
    else:
        if teams.get("vdiMediaOptimization") not in ("SlimCore", "SlimCoreAndWebRtc", "WebRtc"):
            errors.append(f"{label}: 'teamsVdi.vdiMediaOptimization' must be 'SlimCore', 'SlimCoreAndWebRtc', or 'WebRtc'")
        if not isinstance(teams.get("disableGpuHardwareAccelerationInSession"), bool):
            errors.append(f"{label}: 'teamsVdi.disableGpuHardwareAccelerationInSession' must be a boolean")

    apps = data.get("m365Apps")
    if not isinstance(apps, dict):
        errors.append(f"{label}: 'm365Apps' must be an object")
    else:
        if not isinstance(apps.get("sharedComputerLicensing"), bool):
            errors.append(f"{label}: 'm365Apps.sharedComputerLicensing' must be a boolean")
        if apps.get("updateChannel") not in ("MonthlyEnterprise", "Current", "SemiAnnual", "SemiAnnualPreview"):
            errors.append(f"{label}: 'm365Apps.updateChannel' must be a supported M365 Apps channel")
        months = apps.get("outlookCachedExchangeSyncMonths")
        if not isinstance(months, int) or isinstance(months, bool) or not (1 <= months <= 24):
            errors.append(f"{label}: 'm365Apps.outlookCachedExchangeSyncMonths' must be an integer between 1 and 24")

    sharepoint = data.get("sharePoint")
    if sharepoint is not None:
        if not isinstance(sharepoint, dict):
            errors.append(f"{label}: 'sharePoint' must be an object")
        else:
            valid_sharing = (
                "disabled",
                "externalUserSharingOnly",
                "externalUserAndGuestSharing",
                "existingExternalUserSharingOnly",
            )
            if sharepoint.get("sharingCapability") not in valid_sharing:
                errors.append(f"{label}: 'sharePoint.sharingCapability' must be one of {list(valid_sharing)}")
            for bool_key in (
                "isUnmanagedSyncAppForTenantRestricted",
                "isResharingByExternalUsersEnabled",
                "isFileActivityNotificationEnabled",
            ):
                if not isinstance(sharepoint.get(bool_key), bool):
                    errors.append(f"{label}: 'sharePoint.{bool_key}' must be a boolean")
            idle = sharepoint.get("idleSessionSignOut")
            if not isinstance(idle, dict):
                errors.append(f"{label}: 'sharePoint.idleSessionSignOut' must be an object")
            else:
                if not isinstance(idle.get("isEnabled"), bool):
                    errors.append(f"{label}: 'sharePoint.idleSessionSignOut.isEnabled' must be a boolean")
                warn_s = idle.get("warnAfterInSeconds")
                signout_s = idle.get("signOutAfterInSeconds")
                if not isinstance(warn_s, int) or isinstance(warn_s, bool) or warn_s <= 0:
                    errors.append(f"{label}: 'sharePoint.idleSessionSignOut.warnAfterInSeconds' must be a positive integer")
                if not isinstance(signout_s, int) or isinstance(signout_s, bool) or signout_s <= 0:
                    errors.append(f"{label}: 'sharePoint.idleSessionSignOut.signOutAfterInSeconds' must be a positive integer")
                if isinstance(warn_s, int) and not isinstance(warn_s, bool) and isinstance(signout_s, int) and not isinstance(signout_s, bool) and signout_s < warn_s:
                    errors.append(f"{label}: 'sharePoint.idleSessionSignOut.signOutAfterInSeconds' must be >= 'warnAfterInSeconds'")
            excluded = sharepoint.get("excludedFileExtensionsForSyncApp")
            if not isinstance(excluded, list) or not all(isinstance(ext, str) and re.fullmatch(r"[A-Za-z0-9_-]+", ext) is not None for ext in excluded):
                errors.append(f"{label}: 'sharePoint.excludedFileExtensionsForSyncApp' must be a list of dotless file extensions (e.g. 'pst', 'ost')")

    cloud_profiles = data.get("cloudProfiles")
    if cloud_profiles is not None:
        if not isinstance(cloud_profiles, dict):
            errors.append(f"{label}: 'cloudProfiles' must be an object")
        else:
            for cid, expected_suffix, expected_mode in (
                ("commercial", ".sharepoint.com", "SlimCoreAndWebRtc"),
                ("usgov", ".sharepoint.us", "WebRtc"),
            ):
                cprof = cloud_profiles.get(cid)
                if not isinstance(cprof, dict):
                    errors.append(f"{label}: 'cloudProfiles.{cid}' must be an object")
                    continue
                if cprof.get("sharePointSuffix") != expected_suffix:
                    errors.append(
                        f"{label}: 'cloudProfiles.{cid}.sharePointSuffix' must be {expected_suffix!r}"
                    )
                if cprof.get("teamsVdiDefaultMode") != expected_mode:
                    errors.append(
                        f"{label}: 'cloudProfiles.{cid}.teamsVdiDefaultMode' must be {expected_mode!r}"
                    )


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


def validate_hardening_baseline(data: Any, label: str, schema: dict[str, Any], errors: list[str]) -> None:
    """Validate baselines/tenant-hardening-baseline.json against m365-hardening-baseline.schema.json."""
    validator = Draft202012Validator(schema)
    for err in sorted(validator.iter_errors(data), key=lambda e: list(e.absolute_path)):
        path = ".".join(str(p) for p in err.absolute_path) or "$"
        errors.append(f"{label}: schema validation failed at '{path}': {err.message}")

    if not isinstance(data, dict):
        return

    extends = data.get("extendsBaseline")
    if isinstance(extends, str):
        ext_path = (ROOT / extends).resolve()
        try:
            ext_path.relative_to(ROOT.resolve())
        except ValueError:
            errors.append(f"{label}: extendsBaseline '{extends}' escapes repository root")
        else:
            if not ext_path.is_file():
                errors.append(f"{label}: extendsBaseline '{extends}' does not exist")

    norm = data.get("sharePointNormalized")
    if isinstance(norm, dict):
        exts = norm.get("excludedFileExtensionsForSyncApp")
        if exts != ["pst", "ost"]:
            errors.append(
                f"{label}: 'sharePointNormalized.excludedFileExtensionsForSyncApp' must equal ['pst', 'ost'] (got {exts!r})"
            )

    parity = data.get("cloudParity")
    if isinstance(parity, dict):
        comm = parity.get("commercial", {})
        gov = parity.get("usgov", {})
        if comm.get("exchangeEnvironmentName") != "O365Default" or comm.get("teamsAdminEnvironment") is not None:
            errors.append(f"{label}: commercial cloudParity mismatch")
        if gov.get("exchangeEnvironmentName") != "O365USGovGCCHigh" or gov.get("teamsAdminEnvironment") != "TeamsGCCH":
            errors.append(f"{label}: usgov cloudParity mismatch")

    controls = data.get("controls")
    if isinstance(controls, list):
        ids = [c.get("controlId") for c in controls if isinstance(c, dict)]
        expected_ids = [f"M365-0{i}" for i in range(1, 8)]
        if ids != expected_ids:
            errors.append(f"{label}: controls must cover exact sequence {expected_ids} (got {ids})")

        for ctrl in controls:
            if not isinstance(ctrl, dict):
                continue
            cid = ctrl.get("controlId")
            if cid == "M365-03" and ctrl.get("tier") != "DriftAuditOnly":
                errors.append(f"{label}: M365-03 tier must be 'DriftAuditOnly'")
            if cid == "M365-01":
                for prop in ctrl.get("properties", []):
                    if isinstance(prop, dict) and prop.get("name") == "excludedFileExtensionsForSyncApp":
                        for posture_key in ("standard", "itar-cui"):
                            if prop.get(posture_key) != ["pst", "ost"]:
                                errors.append(
                                    f"{label}: M365-01 excludedFileExtensionsForSyncApp.{posture_key} must equal ['pst', 'ost']"
                                )


def validate_m365_manifest(manifest_path: Path, schema: dict[str, Any], errors: list[str]) -> None:
    """Validate an emitted m365-manifest.json against contracts/m365-manifest.schema.json."""
    label = str(manifest_path)
    if not manifest_path.is_file():
        errors.append(f"{label}: manifest file does not exist")
        return

    try:
        raw = manifest_path.read_text(encoding="utf-8")
        check_text_leaks(raw, label, errors)
        data = json.loads(raw)
    except Exception as exc:
        errors.append(f"{label}: invalid JSON: {exc}")
        return

    if not isinstance(data, dict):
        errors.append(f"{label}: manifest root must be an object")
        return

    required = schema.get("required", [])
    properties = schema.get("properties", {})
    additional_allowed = schema.get("additionalProperties", True)

    for req_key in required:
        if req_key not in data:
            errors.append(f"{label}: missing required property '{req_key}'")

    if additional_allowed is False:
        for key in data:
            if key not in properties:
                errors.append(f"{label}: additional property '{key}' is not allowed by schema")

    for key, prop_schema in properties.items():
        if key not in data:
            continue
        val = data[key]
        if "const" in prop_schema and val != prop_schema["const"]:
            errors.append(f"{label}: property '{key}' must equal '{prop_schema['const']}' (got {val!r})")
        expected_type = prop_schema.get("type")
        if expected_type == "string":
            if not isinstance(val, str):
                errors.append(f"{label}: property '{key}' must be a string")
            elif "enum" in prop_schema and val not in prop_schema["enum"]:
                errors.append(f"{label}: property '{key}' must be one of {prop_schema['enum']} (got {val!r})")
        elif expected_type == "boolean":
            if not isinstance(val, bool):
                errors.append(f"{label}: property '{key}' must be a boolean")

    cloud = data.get("cloud")
    sp_suffix = data.get("sharePointSuffix")
    if cloud == "usgov" and sp_suffix is not None and sp_suffix != ".sharepoint.us":
        errors.append(f"{label}: 'sharePointSuffix' must be '.sharepoint.us' when cloud is 'usgov' (got {sp_suffix!r})")
    elif cloud == "commercial" and sp_suffix is not None and sp_suffix != ".sharepoint.com":
        errors.append(f"{label}: 'sharePointSuffix' must be '.sharepoint.com' when cloud is 'commercial' (got {sp_suffix!r})")


def _path_has_reparse_point(path: Path) -> bool:
    """Return True if path or any existing ancestor traverses a symlink, junction, or reparse point."""
    reparse_flag = getattr(stat, "FILE_ATTRIBUTE_REPARSE_POINT", 0x0400)
    is_junction = getattr(os.path, "isjunction", None)
    cur = Path(os.path.abspath(path))
    while True:
        if cur.exists() or cur.is_symlink():
            if cur.is_symlink():
                return True
            if callable(is_junction) and is_junction(cur):
                return True
            try:
                st = cur.lstat()
            except OSError:
                return True
            if getattr(st, "st_file_attributes", 0) & reparse_flag:
                return True
        parent = cur.parent
        if parent == cur:
            break
        cur = parent
    return False


def _collect_handoff_property_tokens(value: Any, tokens: list[str]) -> None:
    """Collect property names and scalar strings from baselineResources[].properties[] values."""
    if isinstance(value, str):
        tokens.append(value)
    elif isinstance(value, list):
        for item in value:
            if isinstance(item, str):
                tokens.append(item)
            elif isinstance(item, dict):
                name = item.get("name")
                if isinstance(name, str):
                    tokens.append(name)
                _collect_handoff_property_tokens(item.get("value"), tokens)


def validate_greenfield_handoff(
    data: Any,
    label: str,
    schema: dict[str, Any],
    errors: list[str],
    *,
    handoff_path: Path | None = None,
    repo_root: Path = REPO_ROOT,
) -> None:
    """Validate an m365-greenfield-handoff/v1 payload against schema and semantic rules (a)-(d)."""
    validator = Draft202012Validator(schema)
    for err in sorted(validator.iter_errors(data), key=lambda e: list(e.absolute_path)):
        path = ".".join(str(p) for p in err.absolute_path) or "$"
        errors.append(f"{label}: schema validation failed at '{path}': {err.message}")

    if not isinstance(data, dict):
        return

    utcm = data.get("utcm")
    if isinstance(utcm, dict):
        api_version = utcm.get("apiVersion")
        monitor = utcm.get("monitor")
        if isinstance(monitor, dict):
            baseline = monitor.get("baseline")
            if isinstance(baseline, dict):
                resources = baseline.get("baselineResources")
                # Rule (a): capabilityTier == "beta-monitor" requires utcm.apiVersion == "beta"
                if isinstance(resources, list):
                    for idx, res in enumerate(resources):
                        if (
                            isinstance(res, dict)
                            and res.get("capabilityTier") == "beta-monitor"
                            and api_version != "beta"
                        ):
                            errors.append(
                                f"{label}: baselineResources[{idx}] capabilityTier 'beta-monitor' requires utcm.apiVersion == 'beta'"
                            )

                # Rule (b): monitorOnly with inline baseline requires 4 * len(baselineResources) <= dailyResourceCount <= 800
                if utcm.get("mode") == "monitorOnly" and isinstance(resources, list):
                    daily_count = monitor.get("dailyResourceCount")
                    if isinstance(daily_count, int) and not isinstance(daily_count, bool):
                        min_required = 4 * len(resources)
                        if daily_count < min_required or daily_count > 800:
                            errors.append(
                                f"{label}: utcm.monitor.dailyResourceCount ({daily_count}) must be between {min_required} (4 * {len(resources)} baselineResources) and 800"
                            )

                # Rule (d): every baseline.parameters[].displayName must be referenced by at least one baselineResources[].properties[]
                parameters = baseline.get("parameters")
                if isinstance(parameters, list) and parameters:
                    tokens: list[str] = []
                    if isinstance(resources, list):
                        for res in resources:
                            if isinstance(res, dict):
                                for prop in res.get("properties", []):
                                    if isinstance(prop, dict):
                                        pname = prop.get("name")
                                        if isinstance(pname, str):
                                            tokens.append(pname)
                                        _collect_handoff_property_tokens(prop.get("value"), tokens)
                    for pidx, param in enumerate(parameters):
                        if isinstance(param, dict):
                            dname = param.get("displayName")
                            if isinstance(dname, str) and dname and not any(dname in tok for tok in tokens):
                                errors.append(
                                    f"{label}: baseline.parameters[{pidx}] displayName '{dname}' must be referenced by at least one baselineResources property"
                                )

    # Rule (c): local-attach tenant binding, non-empty GUID, reparse-point check, and repo gitignore guard
    if handoff_path is not None and _path_has_reparse_point(handoff_path):
        errors.append(f"{label}: symlink or reparse point is forbidden at '{handoff_path}'")
        return

    if data.get("exportMode") == "local-attach":
        upstream = data.get("upstreamContracts")
        bridge = data.get("verificationBridge")
        u_tid = upstream.get("tenantId") if isinstance(upstream, dict) else None
        v_tid = bridge.get("tenantId") if isinstance(bridge, dict) else None
        if isinstance(u_tid, str) and isinstance(v_tid, str):
            if u_tid.lower() == EMPTY_GUID or v_tid.lower() == EMPTY_GUID:
                errors.append(f"{label}: local-attach tenantId must not be all-zero '{EMPTY_GUID}'")
            elif u_tid.lower() != v_tid.lower():
                errors.append(
                    f"{label}: local-attach upstreamContracts.tenantId ({u_tid}) must match verificationBridge.tenantId ({v_tid})"
                )

        if handoff_path is not None:
            resolved_handoff = handoff_path.resolve()
            resolved_repo = repo_root.resolve()
            if resolved_handoff.is_relative_to(resolved_repo):
                rel_posix = resolved_handoff.relative_to(resolved_repo).as_posix()
                proc = subprocess.run(
                    ["git", "-C", str(resolved_repo), "check-ignore", "-q", "--", rel_posix],
                    capture_output=True,
                    text=True,
                    check=False,
                )
                if proc.returncode != 0:
                    errors.append(
                        f"{label}: local-attach handoff inside repository ('{rel_posix}') must be gitignored (e.g. *local-attach*.json)"
                    )


def run_validation(
    manifest_paths: list[Path] | None = None,
    baseline_path: Path | None = None,
    handoff_paths: list[Path] | None = None,
) -> list[str]:
    """Run repository and manifest validations and return a list of error strings."""
    errors: list[str] = []

    for jf in ROOT.rglob("*.json"):
        if ".git" in jf.parts:
            continue
        try:
            data = json.loads(jf.read_text(encoding="utf-8"))
        except Exception as exc:
            errors.append(f"{jf.relative_to(ROOT)}: invalid JSON: {exc}")
            continue
        if not isinstance(data, (dict, list)):
            errors.append(f"{jf.relative_to(ROOT)}: root must be object or array")

    for tf in ROOT.rglob("*"):
        if ".git" in tf.parts or "__pycache__" in tf.parts or not tf.is_file():
            continue
        try:
            text = tf.read_text(encoding="utf-8")
        except Exception:
            continue
        check_text_leaks(text, str(tf.relative_to(ROOT)), errors)

    schema_data: dict[str, Any] = {}
    if not SCHEMA_PATH.is_file():
        errors.append("contracts/m365-manifest.schema.json: missing schema file")
    else:
        try:
            schema_data = json.loads(SCHEMA_PATH.read_text(encoding="utf-8"))
        except Exception as exc:
            errors.append(f"contracts/m365-manifest.schema.json: invalid JSON: {exc}")

    if not CLOUD_ENV_PATH.is_file():
        errors.append("contracts/cloud-environments.json: missing C26 contract file")
    else:
        try:
            c26_data = json.loads(CLOUD_ENV_PATH.read_text(encoding="utf-8"))
            validate_cloud_environments(c26_data, "contracts/cloud-environments.json", errors)
        except Exception as exc:
            errors.append(f"contracts/cloud-environments.json: invalid JSON: {exc}")

    target_baseline = baseline_path or DEFAULT_BASELINE_PATH
    if not target_baseline.is_file():
        errors.append(f"{target_baseline}: missing baseline file")
    else:
        try:
            b_data = json.loads(target_baseline.read_text(encoding="utf-8"))
            validate_baseline_data(b_data, str(target_baseline), errors)
        except Exception as exc:
            errors.append(f"{target_baseline}: invalid JSON: {exc}")

    hardening_schema_data: dict[str, Any] | None = None
    if not HARDENING_SCHEMA_PATH.is_file():
        errors.append("contracts/m365-hardening-baseline.schema.json: missing hardening schema file")
    else:
        try:
            hardening_schema_data = json.loads(HARDENING_SCHEMA_PATH.read_text(encoding="utf-8"))
            Draft202012Validator.check_schema(hardening_schema_data)
            if hardening_schema_data.get("$schema") != "https://json-schema.org/draft/2020-12/schema":
                errors.append("contracts/m365-hardening-baseline.schema.json: '$schema' must be Draft 2020-12")
            errors.extend(
                assert_recursive_no_additional_properties(
                    hardening_schema_data, "contracts/m365-hardening-baseline.schema.json"
                )
            )
        except (OSError, json.JSONDecodeError, SchemaError) as exc:
            errors.append(f"contracts/m365-hardening-baseline.schema.json: invalid schema: {exc}")
            hardening_schema_data = None

    if not HARDENING_BASELINE_PATH.is_file():
        errors.append("baselines/tenant-hardening-baseline.json: missing tenant hardening baseline file")
    elif hardening_schema_data is not None:
        try:
            hb_data = json.loads(HARDENING_BASELINE_PATH.read_text(encoding="utf-8"))
            validate_hardening_baseline(
                hb_data, "baselines/tenant-hardening-baseline.json", hardening_schema_data, errors
            )
        except (OSError, json.JSONDecodeError) as exc:
            errors.append(f"baselines/tenant-hardening-baseline.json: invalid JSON: {exc}")

    if manifest_paths and schema_data:
        for mp in manifest_paths:
            validate_m365_manifest(mp, schema_data, errors)

    handoff_schema_data: dict[str, Any] | None = None
    if HANDOFF_SCHEMA_PATH.is_file():
        try:
            handoff_schema_data = json.loads(HANDOFF_SCHEMA_PATH.read_text(encoding="utf-8"))
            Draft202012Validator.check_schema(handoff_schema_data)
        except (OSError, json.JSONDecodeError, SchemaError) as exc:
            errors.append(f"contracts/schemas/m365-greenfield-handoff.schema.json: invalid schema: {exc}")
            handoff_schema_data = None

        if handoff_schema_data is not None:
            examples_dir = REPO_ROOT / "contracts" / "examples"
            if examples_dir.is_dir():
                for example_path in sorted(examples_dir.glob("m365-greenfield-handoff.*.example.json")):
                    rel_label = example_path.relative_to(REPO_ROOT).as_posix()
                    try:
                        raw = example_path.read_text(encoding="utf-8")
                        check_text_leaks(raw, rel_label, errors)
                        ex_data = json.loads(raw)
                    except (OSError, UnicodeDecodeError, json.JSONDecodeError) as exc:
                        errors.append(f"{rel_label}: invalid JSON: {exc}")
                    else:
                        validate_greenfield_handoff(
                            ex_data,
                            rel_label,
                            handoff_schema_data,
                            errors,
                            handoff_path=example_path,
                            repo_root=REPO_ROOT,
                        )

    if handoff_paths:
        if handoff_schema_data is None:
            errors.append("contracts/schemas/m365-greenfield-handoff.schema.json: missing or invalid schema for --handoff")
        else:
            for hp in handoff_paths:
                label = str(hp)
                if _path_has_reparse_point(hp):
                    errors.append(f"{label}: symlink or reparse point is forbidden")
                    continue
                if not hp.is_file():
                    errors.append(f"{label}: handoff file does not exist")
                    continue
                try:
                    raw = hp.read_text(encoding="utf-8")
                    check_text_leaks(raw, label, errors)
                    h_data = json.loads(raw)
                except (OSError, UnicodeDecodeError, json.JSONDecodeError) as exc:
                    errors.append(f"{label}: invalid JSON: {exc}")
                else:
                    validate_greenfield_handoff(
                        h_data,
                        label,
                        handoff_schema_data,
                        errors,
                        handoff_path=hp,
                        repo_root=REPO_ROOT,
                    )

    return errors


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--manifest",
        action="append",
        default=[],
        help="Path to an m365-manifest.json file to validate against contracts/m365-manifest.schema.json",
    )
    parser.add_argument(
        "--baseline",
        help="Optional path to a workplace baseline JSON file to validate",
    )
    parser.add_argument(
        "--handoff",
        action="append",
        default=[],
        help="Optional path to an m365-greenfield-handoff/v1 JSON file to validate",
    )
    args = parser.parse_args(argv)

    manifest_paths = [Path(p) for p in args.manifest]
    baseline_path = Path(args.baseline) if args.baseline else None
    handoff_paths = [Path(p) for p in args.handoff]
    errors = run_validation(
        manifest_paths=manifest_paths,
        baseline_path=baseline_path,
        handoff_paths=handoff_paths,
    )

    if errors:
        for err in errors:
            print(f"::error::{err}")
        return 1

    print("All JSON templates, schemas, and leak checks passed.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
