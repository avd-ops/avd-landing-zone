#!/usr/bin/env python3
# Personal project, not for production, as is; not affiliated with the author's employer or Microsoft.
"""Offline unit and integration tests for avd-intune scripts, profiles, and contracts."""

from __future__ import annotations

import hashlib
import importlib.util
import json
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SCRIPTS_DIR = ROOT / "scripts"
PROFILES_DIR = ROOT / "profiles"


def _load_intune_validate():
    spec = importlib.util.spec_from_file_location("avd_intune_validate", SCRIPTS_DIR / "validate.py")
    assert spec is not None and spec.loader is not None
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


validate = _load_intune_validate()


SAMPLE_ENTRA_MANIFEST = {
    "schema": "avd-ops-entra-manifest/v1",
    "environment": "dev",
    "prefix": "contoso",
    "groups": {
        "avdUsersGroupId": "00000000-0000-0000-0000-000000000010",
        "avdAdminsGroupId": "00000000-0000-0000-0000-000000000011",
        "sessionHostsDynamicGroupId": "00000000-0000-0000-0000-000000000012",
        "breakGlassExcludeGroupId": "00000000-0000-0000-0000-000000000013",
    },
    "conditionalAccess": [
        {
            "displayName": "[avd-ops-contoso-dev] AVD MFA Policy",
            "state": "enabledForReportingButNotEnforced",
            "policyId": "00000000-0000-0000-0000-000000000020",
        }
    ],
    "entraKerberosReady": True,
}


class TestAvdIntune(unittest.TestCase):
    """Test suite for avd-intune validation, deployment, idempotency, and teardown."""

    def test_repository_validation_passes(self) -> None:
        errors = validate.run_validation()
        self.assertEqual(errors, [], f"Expected zero validation errors, got: {errors}")

    def test_settings_catalog_covers_all_required_areas(self) -> None:
        sc_dir = PROFILES_DIR / "settings-catalog"
        files = sorted(sc_dir.glob("*.json"))
        self.assertGreaterEqual(len(files), 3)

        all_setting_ids: set[str] = set()
        for f in files:
            data = json.loads(f.read_text(encoding="utf-8"))
            for s in data.get("settings", []):
                if "settingId" in s:
                    all_setting_ids.add(s["settingId"])
                elif "settingInstance" in s:
                    all_setting_ids.add(s["settingInstance"].get("settingDefinitionId", ""))
        oma_dir = PROFILES_DIR / "custom-oma-uri"
        if oma_dir.is_dir():
            for f in sorted(oma_dir.glob("*.json")):
                data = json.loads(f.read_text(encoding="utf-8"))
                for o in data.get("omaSettings", []):
                    if "omaUri" in o:
                        all_setting_ids.add(o["omaUri"])

        joined = " ".join(all_setting_ids)
        self.assertIn("fslogix", joined.lower(), "FSLogix settings must be present")
        self.assertIn("ts_client_turn_off_udp", joined.lower(), "RDP UDP/Shortpath setting must be present")
        self.assertIn("ts_sessions_disconnected_timeout_2", joined.lower(), "Session timeout limit must be present")
        self.assertIn("deferqualityupdatesperiodindays", joined.lower(), "Windows Update ring settings must be present")
        self.assertIn("defender_allowrealtimemonitoring", joined.lower(), "Defender Antivirus baseline must be present")
        self.assertIn("defender_excludedpaths", joined.lower(), "Defender FSLogix/AVD exclusions must be present")
        self.assertIn("defender_attacksurfacereductionrules", joined.lower(), "Defender ASR rules must be present")
        self.assertIn("profilesroamidentity", joined.lower(), "FSLogix RoamIdentity off setting must be present")

    def test_manifest_schema_validation_rejects_invalid_payloads(self) -> None:
        schema = json.loads((ROOT / "contracts" / "intune-manifest.schema.json").read_text(encoding="utf-8"))
        valid_payload = {
            "schema": "avd-ops-intune-manifest/v1",
            "environment": "dev",
            "targetDeviceGroupId": "00000000-0000-0000-0000-000000000012",
            "settingsCatalogProfiles": ["00000000-0000-0000-0000-000000000101"],
            "compliancePolicyId": "00000000-0000-0000-0000-000000000201",
        }
        self.assertEqual(validate.validate_intune_manifest(valid_payload, "valid", schema), [])

        bad_extra = dict(valid_payload, extraField="not-allowed")
        errs = validate.validate_intune_manifest(bad_extra, "bad_extra", schema)
        self.assertTrue(any("unexpected property 'extraField'" in e for e in errs))

        bad_env = dict(valid_payload, environment="staging")
        errs = validate.validate_intune_manifest(bad_env, "bad_env", schema)
        self.assertTrue(any("environment" in e for e in errs))

    def test_deploy_dry_run_emits_valid_manifests(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            entra_path = tmp_path / "entra-manifest.json"
            intune_path = tmp_path / "intune-manifest.json"
            run_path = tmp_path / "intune-run-manifest.json"

            entra_path.write_text(json.dumps(SAMPLE_ENTRA_MANIFEST), encoding="utf-8")

            proc = subprocess.run(
                [
                    "pwsh",
                    "-NoProfile",
                    "-File",
                    str(SCRIPTS_DIR / "Deploy-AvdIntune.ps1"),
                    "-EntraManifestPath",
                    str(entra_path),
                    "-OutputPath",
                    str(intune_path),
                    "-RunManifestPath",
                    str(run_path),
                    "-DryRun",
                ],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(proc.returncode, 0, f"Deploy-AvdIntune.ps1 failed:\n{proc.stderr}\n{proc.stdout}")
            self.assertTrue(intune_path.is_file())
            self.assertTrue(run_path.is_file())

            intune_manifest = json.loads(intune_path.read_text(encoding="utf-8"))
            self.assertEqual(intune_manifest["schema"], "avd-ops-intune-manifest/v1")
            self.assertEqual(intune_manifest["environment"], "dev")
            self.assertEqual(
                intune_manifest["targetDeviceGroupId"],
                "00000000-0000-0000-0000-000000000012",
            )
            self.assertEqual(len(intune_manifest["settingsCatalogProfiles"]), 5)
            self.assertEqual(len(intune_manifest["deviceConfigurationProfiles"]), 1)
            self.assertTrue(intune_manifest["compliancePolicyId"])

            run_manifest = json.loads(run_path.read_text(encoding="utf-8"))
            self.assertEqual(run_manifest["stampPrefix"], "[avd-ops-contoso-dev]")
            self.assertEqual(len(run_manifest["resources"]), 7)
            for res in run_manifest["resources"]:
                self.assertTrue(res["displayName"].startswith("[avd-ops-contoso-dev] "))
                self.assertTrue(res["created"])
                self.assertEqual(res["assignedTo"], "00000000-0000-0000-0000-000000000012")

    def test_idempotent_crud_and_assignments_with_mock_graph(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            entra_path = tmp_path / "entra-manifest.json"
            intune_path = tmp_path / "intune-manifest.json"
            run_path = tmp_path / "intune-run-manifest.json"
            calls_path = tmp_path / "graph-calls.json"
            entra_path.write_text(json.dumps(SAMPLE_ENTRA_MANIFEST), encoding="utf-8")

            ps_test_script = tmp_path / "run-idempotency.ps1"
            ps_test_script.write_text(
                f"""
$ErrorActionPreference = 'Stop'
$store = @{{
    configurationPolicies = @{{}}
    deviceConfigurations = @{{}}
    deviceCompliancePolicies = @{{}}
    secureByDefault = $false
}}
$calls = [System.Collections.Generic.List[object]]::new()
$state = @{{ counter = 100 }}

$invoker = ({{
    param($Method, $Uri, $Body)
    $calls.Add([ordered]@{{
        method = $Method
        uri    = $Uri
        body   = $Body
    }})
    if ($Method -eq 'GET' -and $Uri -like '*/subscribedSkus*') {{
        return [pscustomobject]@{{
            value = @([pscustomobject]@{{
                skuPartNumber = 'SPE_E5'
                capabilityStatus = 'Enabled'
                servicePlans = @([pscustomobject]@{{
                    servicePlanName = 'INTUNE_A'
                    provisioningStatus = 'Success'
                }})
            }})
        }}
    }}
    if ($Method -eq 'GET' -and $Uri -like '*/deviceEnrollmentConfigurations*') {{
        return [pscustomobject]@{{
            value = @([pscustomobject]@{{
                id = '00000000-0000-0000-0000-000000000001'
                displayName = 'Default Restrictions'
                windowsRestriction = [pscustomobject]@{{ platformBlocked = $false }}
            }})
        }}
    }}
    if ($Method -eq 'GET' -and $Uri -like '*/configurationPolicies?*$filter=*') {{
        $vals = @($store.configurationPolicies.Values)
        return [pscustomobject]@{{ value = $vals }}
    }}
    if ($Method -eq 'POST' -and $Uri -eq 'https://graph.microsoft.com/beta/deviceManagement/configurationPolicies') {{
        $state.counter++
        $id = "00000000-0000-0000-0000-000000000$($state.counter)"
        $obj = [pscustomobject]@{{ id = $id; name = [string]$Body['name'] }}
        $store.configurationPolicies[$id] = $obj
        return $obj
    }}
    if ($Method -eq 'PATCH' -and $Uri -like '*/configurationPolicies/*') {{
        return [pscustomobject]@{{ status = 'updated' }}
    }}
    if ($Method -eq 'GET' -and $Uri -like '*/deviceConfigurations?*$filter=*') {{
        $vals = @($store.deviceConfigurations.Values)
        return [pscustomobject]@{{ value = $vals }}
    }}
    if ($Method -eq 'POST' -and $Uri -eq 'https://graph.microsoft.com/v1.0/deviceManagement/deviceConfigurations') {{
        $state.counter++
        $id = "00000000-0000-0000-0000-000000000$($state.counter)"
        $obj = [pscustomobject]@{{ id = $id; displayName = [string]$Body['displayName'] }}
        $store.deviceConfigurations[$id] = $obj
        return $obj
    }}
    if ($Method -eq 'PATCH' -and $Uri -like '*/deviceConfigurations/*') {{
        return [pscustomobject]@{{ status = 'updated' }}
    }}
    if ($Method -eq 'GET' -and $Uri -like '*/deviceCompliancePolicies?*$filter=*') {{
        $vals = @($store.deviceCompliancePolicies.Values)
        return [pscustomobject]@{{ value = $vals }}
    }}
    if ($Method -eq 'POST' -and $Uri -eq 'https://graph.microsoft.com/beta/deviceManagement/deviceCompliancePolicies') {{
        $state.counter++
        $id = "00000000-0000-0000-0000-000000000$($state.counter)"
        $obj = [pscustomobject]@{{ id = $id; displayName = [string]$Body['displayName'] }}
        $store.deviceCompliancePolicies[$id] = $obj
        return $obj
    }}
    if ($Method -eq 'PATCH' -and $Uri -like '*/deviceCompliancePolicies/*') {{
        return [pscustomobject]@{{ status = 'updated' }}
    }}
    if ($Method -eq 'GET' -and $Uri -like '*/deviceManagement/settings*') {{
        return [pscustomobject]@{{ secureByDefault = $store.secureByDefault }}
    }}
    if ($Method -eq 'PATCH' -and $Uri -match '/deviceManagement$') {{
        $store.secureByDefault = [bool]$Body['settings']['secureByDefault']
        return [pscustomobject]@{{ secureByDefault = $store.secureByDefault }}
    }}
    if ($Method -eq 'POST' -and $Uri -like '*/assign') {{
        return [pscustomobject]@{{ status = 'assigned' }}
    }}
    throw "Unexpected Graph call: $Method $Uri"
}}).GetNewClosure()

& '{SCRIPTS_DIR / "Deploy-AvdIntune.ps1"}' `
    -EntraManifestPath '{entra_path}' `
    -OutputPath '{intune_path}' `
    -RunManifestPath '{run_path}' `
    -GraphInvoker $invoker

$run1 = Get-Content -LiteralPath '{run_path}' -Raw | ConvertFrom-Json

& '{SCRIPTS_DIR / "Deploy-AvdIntune.ps1"}' `
    -EntraManifestPath '{entra_path}' `
    -OutputPath '{intune_path}' `
    -RunManifestPath '{run_path}' `
    -GraphInvoker $invoker

$run2 = Get-Content -LiteralPath '{run_path}' -Raw | ConvertFrom-Json

[ordered]@{{
    run1  = $run1
    run2  = $run2
    calls = $calls
}} | ConvertTo-Json -Depth 15 | Set-Content -LiteralPath '{calls_path}' -Encoding UTF8
""",
                encoding="utf-8",
            )

            proc = subprocess.run(
                ["pwsh", "-NoProfile", "-File", str(ps_test_script)],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(proc.returncode, 0, f"Idempotency script failed:\n{proc.stderr}\n{proc.stdout}")

            result = json.loads(calls_path.read_text(encoding="utf-8"))
            run1_resources = result["run1"]["resources"]
            run2_resources = result["run2"]["resources"]

            self.assertTrue(all(r["created"] is True for r in run1_resources))
            self.assertTrue(all(r["created"] is False for r in run2_resources))
            self.assertEqual(
                [r["id"] for r in run1_resources],
                [r["id"] for r in run2_resources],
            )

            assign_calls = [c for c in result["calls"] if c["uri"].endswith("/assign")]
            self.assertEqual(len(assign_calls), 14)
            settings_patches = [
                c for c in result["calls"]
                if c["method"] == "PATCH" and c["uri"].endswith("/deviceManagement")
            ]
            self.assertEqual(len(settings_patches), 1)
            self.assertTrue(settings_patches[0]["body"]["settings"]["secureByDefault"])
            self.assertTrue(result["run1"]["tenantComplianceSecureByDefault"])
            for ac in assign_calls:
                target = ac["body"]["assignments"][0]["target"]
                self.assertEqual(target["@odata.type"], "#microsoft.graph.groupAssignmentTarget")
                self.assertEqual(target["groupId"], "00000000-0000-0000-0000-000000000012")

    def test_preflight_fails_when_license_missing_or_enrollment_blocked(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            entra_path = tmp_path / "entra-manifest.json"
            entra_path.write_text(json.dumps(SAMPLE_ENTRA_MANIFEST), encoding="utf-8")

            no_license_script = tmp_path / "no-license.ps1"
            no_license_script.write_text(
                f"""
$invoker = {{
    param($Method, $Uri, $Body)
    return [pscustomobject]@{{ value = @() }}
}}
& '{SCRIPTS_DIR / "Deploy-AvdIntune.ps1"}' -EntraManifestPath '{entra_path}' -GraphInvoker $invoker
""",
                encoding="utf-8",
            )
            proc = subprocess.run(
                ["pwsh", "-NoProfile", "-File", str(no_license_script)],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertNotEqual(proc.returncode, 0)
            self.assertIn("Intune license preflight failed", proc.stderr + proc.stdout)

            blocked_enrollment_script = tmp_path / "blocked-enrollment.ps1"
            blocked_enrollment_script.write_text(
                f"""
$invoker = {{
    param($Method, $Uri, $Body)
    if ($Uri -like '*/subscribedSkus*') {{
        return [pscustomobject]@{{
            value = @([pscustomobject]@{{
                capabilityStatus = 'Enabled'
                servicePlans = @([pscustomobject]@{{
                    servicePlanName = 'INTUNE_A'
                    provisioningStatus = 'Success'
                }})
            }})
        }}
    }}
    return [pscustomobject]@{{
        value = @([pscustomobject]@{{
            id = '00000000-0000-0000-0000-000000000099'
            displayName = 'Block Windows'
            windowsRestriction = [pscustomobject]@{{ platformBlocked = $true }}
        }})
    }}
}}
& '{SCRIPTS_DIR / "Deploy-AvdIntune.ps1"}' -EntraManifestPath '{entra_path}' -GraphInvoker $invoker
""",
                encoding="utf-8",
            )
            proc2 = subprocess.run(
                ["pwsh", "-NoProfile", "-File", str(blocked_enrollment_script)],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertNotEqual(proc2.returncode, 0)
            self.assertIn("MDM enrollment check failed", proc2.stderr + proc2.stdout)

    def test_remove_avd_intune_enforces_discard_last_copy_and_selective_delete(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            run_path = tmp_path / "intune-run-manifest.json"
            out_path = tmp_path / "teardown-result.json"

            sample_run = {
                "schema": "avd-ops-intune-run-manifest/v1",
                "stampPrefix": "[avd-ops-contoso-dev]",
                "environment": "dev",
                "prefix": "contoso",
                "targetDeviceGroupId": "00000000-0000-0000-0000-000000000012",
                "avdUsersGroupId": "00000000-0000-0000-0000-000000000010",
                "resources": [
                    {
                        "resourceType": "configurationPolicy",
                        "id": "00000000-0000-0000-0000-000000000101",
                        "displayName": "[avd-ops-contoso-dev] Created Baseline",
                        "created": True,
                    },
                    {
                        "resourceType": "configurationPolicy",
                        "id": "00000000-0000-0000-0000-000000000102",
                        "displayName": "[avd-ops-contoso-dev] Preexisting Baseline",
                        "created": False,
                    },
                    {
                        "resourceType": "deviceCompliancePolicy",
                        "id": "00000000-0000-0000-0000-000000000103",
                        "displayName": "[other-prefix] Unrelated Policy",
                        "created": True,
                    },
                    {
                        "resourceType": "deviceCompliancePolicy",
                        "id": "00000000-0000-0000-0000-000000000104",
                        "displayName": "[avd-ops-contoso-dev] Created Compliance",
                        "created": True,
                    },
                ],
            }
            run_path.write_text(json.dumps(sample_run), encoding="utf-8")

            # 1. Must fail without -DiscardLastCopy
            proc_fail = subprocess.run(
                [
                    "pwsh",
                    "-NoProfile",
                    "-File",
                    str(SCRIPTS_DIR / "Remove-AvdIntune.ps1"),
                    "-RunManifestPath",
                    str(run_path),
                    "-DryRun",
                    "-Confirm:$false",
                ],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertNotEqual(proc_fail.returncode, 0)
            self.assertIn("-DiscardLastCopy", proc_fail.stderr + proc_fail.stdout)

            # 2. Succeeds with -DiscardLastCopy and only deletes created=true matching prefix
            teardown_script = tmp_path / "run-teardown.ps1"
            teardown_script.write_text(
                f"""
$deletedUris = [System.Collections.Generic.List[string]]::new()
$invoker = {{
    param($Method, $Uri, $Body)
    $deletedUris.Add("$Method $Uri")
    return [pscustomobject]@{{ status = 'deleted' }}
}}
$summary = & '{SCRIPTS_DIR / "Remove-AvdIntune.ps1"}' `
    -RunManifestPath '{run_path}' `
    -DiscardLastCopy `
    -GraphInvoker $invoker `
    -Confirm:$false

[ordered]@{{
    summary     = $summary
    deletedUris = $deletedUris
}} | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath '{out_path}' -Encoding UTF8
""",
                encoding="utf-8",
            )
            proc_ok = subprocess.run(
                ["pwsh", "-NoProfile", "-File", str(teardown_script)],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(proc_ok.returncode, 0, f"Teardown failed:\n{proc_ok.stderr}\n{proc_ok.stdout}")
            teardown_data = json.loads(out_path.read_text(encoding="utf-8"))
            self.assertEqual(
                teardown_data["summary"]["removedIds"],
                [
                    "00000000-0000-0000-0000-000000000101",
                    "00000000-0000-0000-0000-000000000104",
                ],
            )
            self.assertEqual(
                teardown_data["summary"]["skippedIds"],
                [
                    "00000000-0000-0000-0000-000000000102",
                    "00000000-0000-0000-0000-000000000103",
                ],
            )
            self.assertEqual(len(teardown_data["deletedUris"]), 2)

    def test_deploy_with_assignment_filters_and_win365(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            entra_path = tmp_path / "entra-manifest.json"
            intune_path = tmp_path / "intune-manifest.json"
            run_path = tmp_path / "intune-run-manifest.json"

            entra_path.write_text(json.dumps(SAMPLE_ENTRA_MANIFEST), encoding="utf-8")

            proc = subprocess.run(
                [
                    "pwsh",
                    "-NoProfile",
                    "-File",
                    str(SCRIPTS_DIR / "Deploy-AvdIntune.ps1"),
                    "-EntraManifestPath",
                    str(entra_path),
                    "-OutputPath",
                    str(intune_path),
                    "-RunManifestPath",
                    str(run_path),
                    "-DeployAssignmentFilters",
                    "-IncludeWin365",
                    "-DryRun",
                ],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(proc.returncode, 0, f"Deploy-AvdIntune.ps1 -IncludeWin365 failed:\n{proc.stderr}\n{proc.stdout}")
            intune_manifest = json.loads(intune_path.read_text(encoding="utf-8"))
            self.assertIn("assignmentFilters", intune_manifest)
            self.assertEqual(
                set(intune_manifest["assignmentFilters"].keys()),
                {"avd-multisession", "avd-personal", "avd-isolated", "win365-cloudpc", "physical-desktop"},
            )
            self.assertIn("win365", intune_manifest)
            self.assertEqual(len(intune_manifest["win365"]["provisioningPolicyIds"]), 1)
            self.assertEqual(len(intune_manifest["win365"]["userSettingsIds"]), 1)

            run_manifest = json.loads(run_path.read_text(encoding="utf-8"))
            self.assertEqual(len(run_manifest["resources"]), 15)
            resource_types = [r["resourceType"] for r in run_manifest["resources"]]
            self.assertEqual(resource_types.count("assignmentFilter"), 5)
            self.assertEqual(resource_types.count("deviceCompliancePolicy"), 2)
            self.assertEqual(resource_types.count("cloudPcProvisioningPolicy"), 1)
            self.assertEqual(resource_types.count("cloudPcUserSetting"), 1)
            self.assertTrue(any(r["sourceFile"] == "compliance-policy.json" for r in run_manifest["resources"]))

            # Also verify Cloud PC compliance policy targets cloudPcDynamicGroupId when present
            entra_w365_path = tmp_path / "entra-w365-group.json"
            entra_w365 = json.loads(json.dumps(SAMPLE_ENTRA_MANIFEST))
            entra_w365["groups"]["cloudPcDynamicGroupId"] = "00000000-0000-0000-0000-000000000099"
            entra_w365_path.write_text(json.dumps(entra_w365), encoding="utf-8")
            run_w365_path = tmp_path / "intune-run-w365-group.json"
            proc_grp = subprocess.run(
                [
                    "pwsh",
                    "-NoProfile",
                    "-File",
                    str(SCRIPTS_DIR / "Deploy-AvdIntune.ps1"),
                    "-EntraManifestPath",
                    str(entra_w365_path),
                    "-OutputPath",
                    str(tmp_path / "intune-w365-group.json"),
                    "-RunManifestPath",
                    str(run_w365_path),
                    "-DeployAssignmentFilters",
                    "-IncludeWin365",
                    "-DryRun",
                ],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(proc_grp.returncode, 0, f"{proc_grp.stderr}\n{proc_grp.stdout}")
            w365_comp_res = [
                r for r in json.loads(run_w365_path.read_text(encoding="utf-8"))["resources"]
                if r["sourceFile"] == "compliance-policy.json"
            ]
            self.assertEqual(len(w365_comp_res), 1)
            self.assertEqual(w365_comp_res[0]["assignedTo"], "00000000-0000-0000-0000-000000000099")

    def test_c26_cloud_environments_contract_matches_avd_assess(self) -> None:
        c26_path = ROOT / "contracts" / "cloud-environments.json"
        self.assertTrue(c26_path.is_file(), "contracts/cloud-environments.json must exist")
        raw_bytes = c26_path.read_bytes()
        self.assertEqual(
            hashlib.sha256(raw_bytes).hexdigest(),
            "1f7bf112fc47b98f97f1da0def19342e21b5c7b388b3434a5fdbbf2cd1f456fe",
        )
        c26 = json.loads(raw_bytes.decode("utf-8"))
        self.assertEqual(c26["schema"], "avd-cloud-environments/v1")
        self.assertEqual(c26["clouds"]["commercial"]["graphEndpoint"], "https://graph.microsoft.com")
        self.assertEqual(c26["clouds"]["usgov"]["graphEndpoint"], "https://graph.microsoft.us")
        self.assertEqual(c26["clouds"]["usgov"]["entraEnvironment"], "USGov")
        self.assertTrue(c26["clouds"]["usgov"]["capabilities"]["win365MicrosoftHostedNetwork"])
        self.assertTrue(c26["clouds"]["usgov"]["capabilities"]["win365AzureNetworkConnection"])
        self.assertTrue(c26["clouds"]["commercial"]["capabilities"]["win365FrontlineShared"])
        self.assertTrue(c26["clouds"]["usgov"]["capabilities"]["win365Frontline"])
        self.assertFalse(c26["clouds"]["usgov"]["capabilities"]["win365FrontlineShared"])
        self.assertTrue(c26["clouds"]["usgov"]["capabilities"]["win365Supported"])
        self.assertFalse(c26["clouds"]["usgov"]["capabilities"]["win365RequiresAnc"])
        self.assertTrue(c26["clouds"]["usgov"]["capabilities"]["win365CrossCloudAnc"])

    def test_usgov_deploy_routes_to_graph_microsoft_us_and_deploys_itar_cui_lockdown(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            entra_path = tmp_path / "entra-manifest.json"
            intune_path = tmp_path / "intune-manifest.json"
            run_path = tmp_path / "intune-run-manifest.json"
            uris_path = tmp_path / "recorded-uris.json"

            usgov_entra = dict(SAMPLE_ENTRA_MANIFEST, cloud="usgov", complianceProfile="itar-cui")
            entra_path.write_text(json.dumps(usgov_entra), encoding="utf-8")

            ps_script = tmp_path / "run-usgov.ps1"
            ps_script.write_text(
                f"""
$ErrorActionPreference = 'Stop'
$uris = [System.Collections.Generic.List[string]]::new()
$invoker = {{
    param($Method, $Uri, $Body)
    $uris.Add($Uri)
    if ($Method -eq 'GET' -and $Uri -like '*/subscribedSkus*') {{
        return [pscustomobject]@{{
            value = @([pscustomobject]@{{
                skuPartNumber = 'SPE_E5_GOV'
                capabilityStatus = 'Enabled'
                servicePlans = @([pscustomobject]@{{
                    servicePlanName = 'INTUNE_A'
                    provisioningStatus = 'Success'
                }})
            }})
        }}
    }}
    if ($Method -eq 'GET') {{
        return [pscustomobject]@{{ value = @() }}
    }}
    if ($Method -eq 'POST' -and $Uri -notlike '*/assign') {{
        return [pscustomobject]@{{ id = [guid]::NewGuid().ToString() }}
    }}
    return [pscustomobject]@{{ status = 'ok' }}
}}.GetNewClosure()

& '{SCRIPTS_DIR / "Deploy-AvdIntune.ps1"}' `
    -EntraManifestPath '{entra_path}' `
    -OutputPath '{intune_path}' `
    -RunManifestPath '{run_path}' `
    -Cloud 'usgov' `
    -GraphInvoker $invoker

$uris | ConvertTo-Json | Set-Content -LiteralPath '{uris_path}' -Encoding UTF8
""",
                encoding="utf-8",
            )
            proc = subprocess.run(
                ["pwsh", "-NoProfile", "-File", str(ps_script)],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(proc.returncode, 0, f"USGov deploy failed:\n{proc.stderr}\n{proc.stdout}")

            recorded_uris = json.loads(uris_path.read_text(encoding="utf-8"))
            self.assertGreater(len(recorded_uris), 0)
            for uri in recorded_uris:
                self.assertTrue(
                    uri.startswith("https://graph.microsoft.us/"),
                    f"Expected graph.microsoft.us URI in usgov, got {uri}",
                )

            intune_manifest = json.loads(intune_path.read_text(encoding="utf-8"))
            self.assertEqual(intune_manifest["cloud"], "usgov")
            self.assertEqual(intune_manifest["complianceProfile"], "itar-cui")
            self.assertEqual(len(intune_manifest["settingsCatalogProfiles"]), 6)

            run_manifest = json.loads(run_path.read_text(encoding="utf-8"))
            self.assertEqual(run_manifest["cloud"], "usgov")
            self.assertEqual(run_manifest["complianceProfile"], "itar-cui")
            source_files = [r["sourceFile"] for r in run_manifest["resources"]]
            self.assertIn("itar-cui-session-lockdown.json", source_files)

    def test_cross_cloud_mismatch_and_win365_gov_anc_enforcement(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            entra_path = tmp_path / "entra-manifest.json"
            usgov_entra = dict(SAMPLE_ENTRA_MANIFEST, cloud="usgov")
            entra_path.write_text(json.dumps(usgov_entra), encoding="utf-8")

            # 1. Cross-cloud mismatch between entra-manifest.json (usgov) and -Cloud commercial
            proc_mismatch = subprocess.run(
                [
                    "pwsh",
                    "-NoProfile",
                    "-File",
                    str(SCRIPTS_DIR / "Deploy-AvdIntune.ps1"),
                    "-EntraManifestPath",
                    str(entra_path),
                    "-OutputPath",
                    str(tmp_path / "out1.json"),
                    "-RunManifestPath",
                    str(tmp_path / "run1.json"),
                    "-Cloud",
                    "commercial",
                    "-DryRun",
                ],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertNotEqual(proc_mismatch.returncode, 0)
            self.assertIn("Cloud boundary mismatch", proc_mismatch.stderr + proc_mismatch.stdout)

            # 2. Win365 in usgov supports MHN without requiring an ANC per synced C26 capabilities
            proc_mhn = subprocess.run(
                [
                    "pwsh",
                    "-NoProfile",
                    "-File",
                    str(SCRIPTS_DIR / "Deploy-AvdIntune.ps1"),
                    "-EntraManifestPath",
                    str(entra_path),
                    "-OutputPath",
                    str(tmp_path / "out2.json"),
                    "-RunManifestPath",
                    str(tmp_path / "run2.json"),
                    "-Cloud",
                    "usgov",
                    "-IncludeWin365",
                    "-Win365NetworkMode",
                    "mhn",
                    "-DryRun",
                ],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(proc_mhn.returncode, 0, proc_mhn.stderr + proc_mhn.stdout)
            mhn_manifest = json.loads((tmp_path / "out2.json").read_text(encoding="utf-8"))
            self.assertEqual(mhn_manifest["cloud"], "usgov")
            self.assertEqual(len(mhn_manifest["win365"]["provisioningPolicyIds"]), 1)

            # 3. Win365 in usgov supports Frontline Dedicated but fails closed for Frontline Shared per C26
            proc_fl_ded = subprocess.run(
                [
                    "pwsh",
                    "-NoProfile",
                    "-File",
                    str(SCRIPTS_DIR / "Deploy-AvdIntune.ps1"),
                    "-EntraManifestPath",
                    str(entra_path),
                    "-OutputPath",
                    str(tmp_path / "out3_ded.json"),
                    "-RunManifestPath",
                    str(tmp_path / "run3_ded.json"),
                    "-Cloud",
                    "usgov",
                    "-IncludeWin365",
                    "-Win365ProvisioningMode",
                    "frontlineDedicated",
                    "-DryRun",
                ],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(proc_fl_ded.returncode, 0, proc_fl_ded.stderr + proc_fl_ded.stdout)
            fl_ded_manifest = json.loads((tmp_path / "out3_ded.json").read_text(encoding="utf-8"))
            self.assertEqual(fl_ded_manifest["cloud"], "usgov")
            self.assertEqual(len(fl_ded_manifest["win365"]["provisioningPolicyIds"]), 1)

            proc_fl = subprocess.run(
                [
                    "pwsh",
                    "-NoProfile",
                    "-File",
                    str(SCRIPTS_DIR / "Deploy-AvdIntune.ps1"),
                    "-EntraManifestPath",
                    str(entra_path),
                    "-OutputPath",
                    str(tmp_path / "out3.json"),
                    "-RunManifestPath",
                    str(tmp_path / "run3.json"),
                    "-Cloud",
                    "usgov",
                    "-IncludeWin365",
                    "-Win365ProvisioningMode",
                    "frontlineShared",
                    "-DryRun",
                ],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertNotEqual(proc_fl.returncode, 0)
            self.assertIn("win365FrontlineShared", proc_fl.stderr + proc_fl.stdout)

            # 4. Win365 in usgov accepts explicit -Win365AncId and attaches domainJoinConfigurations
            proc_anc = subprocess.run(
                [
                    "pwsh",
                    "-NoProfile",
                    "-File",
                    str(SCRIPTS_DIR / "Deploy-AvdIntune.ps1"),
                    "-EntraManifestPath",
                    str(entra_path),
                    "-OutputPath",
                    str(tmp_path / "out4.json"),
                    "-RunManifestPath",
                    str(tmp_path / "run4.json"),
                    "-Cloud",
                    "usgov",
                    "-IncludeWin365",
                    "-Win365NetworkMode",
                    "anc",
                    "-Win365AncId",
                    "00000000-0000-0000-0000-000000000999",
                    "-DryRun",
                ],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(proc_anc.returncode, 0, proc_anc.stderr + proc_anc.stdout)
            anc_manifest = json.loads((tmp_path / "out4.json").read_text(encoding="utf-8"))
            self.assertEqual(anc_manifest["cloud"], "usgov")
            self.assertEqual(len(anc_manifest["win365"]["provisioningPolicyIds"]), 1)

    def test_usgov_cloud_ps1_suite_passes(self) -> None:
        proc = subprocess.run(
            ["pwsh", "-NoProfile", "-File", str(ROOT / "tests" / "UsGovCloud.Tests.ps1")],
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(
            proc.returncode,
            0,
            f"tests/UsGovCloud.Tests.ps1 failed:\n{proc.stderr}\n{proc.stdout}",
        )

    def test_defender_policies_target_vdi_filters_without_physical_desktop(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            entra_path = tmp_path / "entra-manifest.json"
            intune_path = tmp_path / "intune-manifest.json"
            run_path = tmp_path / "intune-run-manifest.json"
            calls_path = tmp_path / "graph-calls.json"
            entra_path.write_text(json.dumps(SAMPLE_ENTRA_MANIFEST), encoding="utf-8")

            ps_script = tmp_path / "run-defender-filters.ps1"
            ps_script.write_text(
                f"""
$ErrorActionPreference = 'Stop'
$calls = [System.Collections.Generic.List[object]]::new()
$state = @{{ counter = 100 }}
$invoker = ({{
    param($Method, $Uri, $Body)
    $calls.Add([ordered]@{{ method = $Method; uri = $Uri; body = $Body }})
    if ($Method -eq 'GET' -and $Uri -like '*/subscribedSkus*') {{
        return [pscustomobject]@{{
            value = @([pscustomobject]@{{
                skuPartNumber = 'SPE_E5'
                capabilityStatus = 'Enabled'
                servicePlans = @([pscustomobject]@{{
                    servicePlanName = 'INTUNE_A'
                    provisioningStatus = 'Success'
                }})
            }})
        }}
    }}
    if ($Method -eq 'GET') {{
        return [pscustomobject]@{{ value = @() }}
    }}
    if ($Method -eq 'POST' -and $Uri -notlike '*/assign') {{
        $state.counter++
        $id = "00000000-0000-0000-0000-000000000$($state.counter)"
        return [pscustomobject]@{{ id = $id }}
    }}
    return [pscustomobject]@{{ status = 'ok' }}
}}).GetNewClosure()

& '{SCRIPTS_DIR / "Deploy-AvdIntune.ps1"}' `
    -EntraManifestPath '{entra_path}' `
    -OutputPath '{intune_path}' `
    -RunManifestPath '{run_path}' `
    -DeployAssignmentFilters `
    -GraphInvoker $invoker

$calls | ConvertTo-Json -Depth 15 | Set-Content -LiteralPath '{calls_path}' -Encoding UTF8
""",
                encoding="utf-8",
            )
            proc = subprocess.run(
                ["pwsh", "-NoProfile", "-File", str(ps_script)],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(proc.returncode, 0, f"Defender filter deploy failed:\n{proc.stderr}\n{proc.stdout}")

            intune_manifest = json.loads(intune_path.read_text(encoding="utf-8"))
            filters = intune_manifest["assignmentFilters"]
            expected_vdi_filters = {
                filters["avd-multisession"],
                filters["avd-personal"],
                filters["win365-cloudpc"],
            }
            physical_filter_id = filters["physical-desktop"]

            run_manifest = json.loads(run_path.read_text(encoding="utf-8"))
            defender_ids = {
                r["id"]
                for r in run_manifest["resources"]
                if r["sourceFile"] in {
                    "avd-defender-antivirus-baseline.json",
                    "avd-defender-fslogix-exclusions.json",
                    "avd-defender-asr-rules.json",
                }
            }
            self.assertEqual(len(defender_ids), 3)

            calls = json.loads(calls_path.read_text(encoding="utf-8"))
            for policy_id in defender_ids:
                assign_call = next(
                    c for c in calls if c["uri"].endswith(f"/configurationPolicies/{policy_id}/assign")
                )
                assignments = assign_call["body"]["assignments"]
                group_ids = [a["target"]["groupId"] for a in assignments]
                self.assertEqual(len(group_ids), len(set(group_ids)), "Intune /assign rejects duplicate groupId targets")
                self.assertEqual(len(assignments), 1)
                self.assertEqual(assignments[0]["target"]["deviceAndAppManagementAssignmentFilterId"], physical_filter_id)
                self.assertEqual(assignments[0]["target"]["deviceAndAppManagementAssignmentFilterType"], "exclude")

    def test_evergreen_app_manifest_and_sync_dry_run(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            out_path = Path(tmp) / "evergreen-apps-resolved.json"
            proc = subprocess.run(
                [
                    "pwsh",
                    "-NoProfile",
                    "-File",
                    str(SCRIPTS_DIR / "Sync-EvergreenApps.ps1"),
                    "-OutputPath",
                    str(out_path),
                    "-DryRun",
                ],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(proc.returncode, 0, f"Sync-EvergreenApps.ps1 failed:\n{proc.stderr}\n{proc.stdout}")
            data = json.loads(out_path.read_text(encoding="utf-8"))
            self.assertEqual(data["schema"], "avd-ops-evergreen-apps/v1")
            self.assertGreaterEqual(len(data["apps"]), 5)
            for app in data["apps"]:
                self.assertEqual(app["installContext"], "system")
                self.assertEqual(app["intent"], "required")
                self.assertEqual(app["targetType"], "deviceGroup")

    def test_sync_evergreen_apps_filters_and_rejects_empty_match(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            out_path = Path(tmp) / "evergreen-apps-resolved.json"
            wrapper = Path(tmp) / "run_sync.ps1"
            wrapper.write_text(
                f"""
$resolver = {{
    param($app)
    switch ($app.evergreenApp) {{
        'MicrosoftEdge' {{
            @(
                [pscustomobject]@{{ Architecture='x86'; Channel='Stable'; Release='Enterprise'; Version='1.0'; URI='https://example.invalid/x86.msi' }},
                [pscustomobject]@{{ Architecture='x64'; Channel='Stable'; Release='Enterprise'; Version='130.0.1'; URI='https://example.invalid/edge-x64.msi'; Sha256='abc123' }}
            )
        }}
        'MicrosoftTeams' {{
            @([pscustomobject]@{{ Architecture='x64'; Type='msi'; Version='24277.0'; URI='https://example.invalid/teams.msi' }})
        }}
        'MicrosoftFSLogixApps' {{
            @([pscustomobject]@{{ Channel='Production'; Version='2.9.8884'; URI='https://example.invalid/fslogix.zip' }})
        }}
        'MicrosoftRdcwebrtcredirdor' {{
            @([pscustomobject]@{{ Architecture='x64'; Version='1.50.0'; URI='https://example.invalid/webrtc.msi' }})
        }}
        'VcRedist' {{
            @([pscustomobject]@{{ Release='2022'; Architecture='x64'; Version='14.40.33810'; URI='https://example.invalid/vcredist.exe' }})
        }}
    }}
}}
& '{SCRIPTS_DIR / "Sync-EvergreenApps.ps1"}' -OutputPath '{out_path}' -AppResolver $resolver
""",
                encoding="utf-8",
            )
            proc = subprocess.run(
                ["pwsh", "-NoProfile", "-File", str(wrapper)],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(proc.returncode, 0, f"Filtered sync failed:\n{proc.stderr}\n{proc.stdout}")
            data = json.loads(out_path.read_text(encoding="utf-8"))
            edge = next(a for a in data["apps"] if a["id"] == "microsoft-edge-enterprise")
            self.assertEqual(edge["version"], "130.0.1")
            self.assertEqual(edge["sha256"], "abc123")

            bad_wrapper = Path(tmp) / "run_bad.ps1"
            bad_wrapper.write_text(
                f"& '{SCRIPTS_DIR / 'Sync-EvergreenApps.ps1'}' -OutputPath '{out_path}' -AppResolver {{ param($app) @() }}",
                encoding="utf-8",
            )
            bad_proc = subprocess.run(
                ["pwsh", "-NoProfile", "-File", str(bad_wrapper)],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertNotEqual(bad_proc.returncode, 0, "Expected non-zero exit when no items match evergreenFilter")

    def test_persistent_host_wau_manifest(self) -> None:
        wau_path = PROFILES_DIR / "apps" / "persistent-host-wau.json"
        self.assertTrue(wau_path.exists(), "persistent-host-wau.json must exist")
        wau = json.loads(wau_path.read_text(encoding="utf-8"))
        self.assertEqual(wau["upstream"]["license"], "MIT")
        self.assertIn("avd-personal", wau["targetFilters"])
        self.assertIn("win365-cloudpc", wau["targetFilters"])
        self.assertNotIn("avd-multisession", wau["targetFilters"])
        self.assertIn("avd-multisession", wau["excludedFilters"])
        self.assertEqual(len(wau["apps"]), 1)
        self.assertEqual(wau["apps"][0]["id"], "winget-autoupdate")
        self.assertEqual(wau["apps"][0]["installContext"], "system")
        self.assertEqual(wau["apps"][0]["intent"], "required")
        self.assertEqual(wau["apps"][0]["targetType"], "deviceGroup")
        self.assertEqual(wau["psadtInterop"]["mode"], "invoke-only")


    def test_live_graph_filter_and_defender_schema_guards(self) -> None:
        deploy_src = (ROOT / "scripts" / "Deploy-AvdIntune.ps1").read_text(encoding="utf-8")
        self.assertNotIn("assignmentFilters?`$filter=", deploy_src)
        self.assertIn("EscapeDataString(\"name eq '$escapedName'\")", deploy_src)
        self.assertIn("$patchPayload = [ordered]@{", deploy_src)

        phys = json.loads((ROOT / "profiles" / "filters" / "physical-desktop.json").read_text(encoding="utf-8"))
        self.assertNotIn("not (device.model", phys["rule"])
        self.assertIn('device.model -notContains "Cloud PC"', phys["rule"])
        self.assertIn('device.deviceName -notContains "avd-"', phys["rule"])

        defender = json.loads(
            (ROOT / "profiles" / "settings-catalog" / "avd-defender-antivirus-baseline.json").read_text(encoding="utf-8")
        )
        by_id = {s["settingId"]: s["value"] for s in defender["settings"]}
        self.assertIsInstance(by_id["device_vendor_msft_policy_config_defender_allowrealtimemonitoring"], str)
        self.assertNotIn("device_vendor_msft_policy_config_defender_randomizescheduledtasktimes", by_id)

    def test_assignment_filter_rejects_invalid_device_property(self) -> None:
        bad = {
            "displayName": "[avd-ops] Bad Filter",
            "description": "Uses invalid osSku property",
            "platform": "windows10AndLater",
            "rule": '(device.osSku -ne "ServerRdsh")',
        }
        errs = validate.validate_assignment_filter(bad, Path("bad.json"))
        self.assertTrue(any("device.osSku" in e for e in errs), f"Expected device.osSku error, got {errs}")

        good = dict(bad, rule='(device.operatingSystemSKU -ne "ServerRdsh")')
        self.assertEqual(validate.validate_assignment_filter(good, Path("good.json")), [])

        isolated = json.loads((PROFILES_DIR / "filters" / "avd-isolated.json").read_text(encoding="utf-8"))
        self.assertIn("device.operatingSystemSKU", isolated["rule"])
        self.assertNotIn("device.osSku", isolated["rule"])

    def test_staff_ai_governance_profiles_opt_in_only(self) -> None:
        self.assertEqual(validate.run_validation(), [])
        expected_files = {
            "avd-staff-ai-edge-lockdown.json",
            "avd-staff-ai-tenant-restrictions-v2.json",
        }
        for fname in sorted(expected_files):
            profile_path = PROFILES_DIR / "settings-catalog" / fname
            self.assertTrue(profile_path.is_file(), f"Missing {fname}")
            raw = profile_path.read_text(encoding="utf-8")
            data = json.loads(raw)
            self.assertIn("avd-multisession", data.get("targetFilters", []))
            self.assertNotIn("physical-desktop", data.get("targetFilters", []))
            self.assertEqual(validate.scan_text_for_leaks(raw, fname), [])

        edge_raw = (PROFILES_DIR / "settings-catalog" / "avd-staff-ai-edge-lockdown.json").read_text(encoding="utf-8")
        self.assertIn(
            "device_vendor_msft_policy_config_microsoft_edgev83diff~policy~microsoft_edge_dnsoverhttpsmode_dnsoverhttpsmode_off",
            edge_raw,
        )
        self.assertNotIn("microsoft_edge~policy~microsoft_edge_dnsoverhttpsmode", edge_raw)

        trv2_raw = (PROFILES_DIR / "settings-catalog" / "avd-staff-ai-tenant-restrictions-v2.json").read_text(encoding="utf-8")
        trv2_settings_raw = json.dumps(json.loads(trv2_raw)["settings"])
        for expected in (
            "payloadcloudid",
            "payloadtenantid",
            "payloadpolicyid",
            "enforcefirewall_0",
            "payloadhostnamesid",
            "payloadsubdomainsupportedhostnamesid",
            "payloadiprangesid",
            "device_vendor_msft_policy_config_admx_terminalserver_ts_client_clipboard_1",
        ):
            self.assertIn(expected, trv2_settings_raw)
        self.assertNotIn("trv2_payload", trv2_settings_raw)
        self.assertNotIn("fenablescreencaptureprotection", trv2_settings_raw.lower())

        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            entra_path = tmp_path / "entra-manifest.json"
            entra_path.write_text(json.dumps(SAMPLE_ENTRA_MANIFEST), encoding="utf-8")

            default_out = tmp_path / "default-intune.json"
            default_run = tmp_path / "default-run.json"
            proc_default = subprocess.run(
                [
                    "pwsh", "-NoProfile", "-File", str(SCRIPTS_DIR / "Deploy-AvdIntune.ps1"),
                    "-EntraManifestPath", str(entra_path),
                    "-OutputPath", str(default_out),
                    "-RunManifestPath", str(default_run),
                    "-DryRun",
                ],
                capture_output=True, text=True, check=False,
            )
            self.assertEqual(proc_default.returncode, 0, proc_default.stderr + proc_default.stdout)
            default_manifest = json.loads(default_out.read_text(encoding="utf-8"))
            self.assertEqual(len(default_manifest["settingsCatalogProfiles"]), 5)
            default_sources = {r["sourceFile"] for r in json.loads(default_run.read_text(encoding="utf-8"))["resources"]}
            self.assertTrue(expected_files.isdisjoint(default_sources))

            optin_out = tmp_path / "optin-intune.json"
            optin_run = tmp_path / "optin-run.json"
            proc_optin = subprocess.run(
                [
                    "pwsh", "-NoProfile", "-File", str(SCRIPTS_DIR / "Deploy-AvdIntune.ps1"),
                    "-EntraManifestPath", str(entra_path),
                    "-OutputPath", str(optin_out),
                    "-RunManifestPath", str(optin_run),
                    "-IncludeStaffAiGovernance",
                    "-DryRun",
                ],
                capture_output=True, text=True, check=False,
            )
            self.assertEqual(proc_optin.returncode, 0, proc_optin.stderr + proc_optin.stdout)
            optin_manifest = json.loads(optin_out.read_text(encoding="utf-8"))
            self.assertEqual(len(optin_manifest["settingsCatalogProfiles"]), 7)
            optin_sources = {r["sourceFile"] for r in json.loads(optin_run.read_text(encoding="utf-8"))["resources"]}
            self.assertTrue(expected_files.issubset(optin_sources))


    def test_win365_profile_rejects_invalid_graph_v1_fields(self) -> None:
        bad_prov = {
            "displayName": "[avd-ops] Bad Win365 Provisioning Policy",
            "enableSingleSignOn": True,
            "domainJoinConfigurations": [{"domainJoinType": "azureAdJoin"}],
            "microsoftManagedDesktop": {"managedType": "notManaged", "profile": ""},
        }
        errs_prov = validate.validate_win365_profile(bad_prov, Path("bad-prov.json"))
        self.assertTrue(any("domainJoinType" in e and "azureAdJoin" in e for e in errs_prov), f"Got {errs_prov}")
        self.assertTrue(any("microsoftManagedDesktop.profile" in e for e in errs_prov), f"Got {errs_prov}")

        bad_us = {
            "displayName": "[avd-ops] Bad Win365 User Setting",
            "localAdminEnabled": False,
            "restorePointSetting": {"frequencyType": "fourHours", "frequencyInHours": 4, "userRestoreEnabled": True},
        }
        errs_us = validate.validate_win365_profile(bad_us, Path("bad-us.json"))
        self.assertTrue(any("frequencyInHours" in e for e in errs_us), f"Got {errs_us}")

        prov = json.loads((PROFILES_DIR / "win365" / "provisioning-policy.json").read_text(encoding="utf-8"))
        self.assertEqual(validate.validate_win365_profile(prov, Path("provisioning-policy.json")), [])
        self.assertEqual(prov["domainJoinConfigurations"][0]["domainJoinType"], "azureADJoin")
        self.assertEqual(prov["imageId"], "microsoftwindowsdesktop_windows-ent-cpc_win11-25h2-ent-cpc-m365")

        us = json.loads((PROFILES_DIR / "win365" / "user-setting.json").read_text(encoding="utf-8"))
        self.assertEqual(validate.validate_win365_profile(us, Path("user-setting.json")), [])
        self.assertEqual(us["restorePointSetting"]["frequencyType"], "fourHours")
        self.assertNotIn("frequencyInHours", us["restorePointSetting"])

    def test_win365_compliance_policy_rejects_cloudpc_incompatible_settings(self) -> None:
        comp_path = PROFILES_DIR / "win365" / "compliance-policy.json"
        comp = json.loads(comp_path.read_text(encoding="utf-8"))
        self.assertEqual(validate.validate_win365_profile(comp, Path("compliance-policy.json")), [])
        self.assertIs(comp["defenderEnabled"], True)
        self.assertIs(comp["antivirusRequired"], True)
        self.assertIs(comp["bitLockerEnabled"], False)
        self.assertIs(comp["storageRequireEncryption"], False)
        self.assertIs(comp["secureBootEnabled"], False)

        for key in ("bitLockerEnabled", "storageRequireEncryption", "secureBootEnabled"):
            bad_comp = dict(comp)
            bad_comp[key] = True
            errs = validate.validate_win365_profile(bad_comp, Path("bad-win365-comp.json"))
            self.assertTrue(any(key in e for e in errs), f"Expected error for {key}, got {errs}")

    def test_tenant_hardening_baseline_and_enrollment_profiles(self) -> None:
        schema_path = ROOT / "contracts" / "intune-hardening-baseline.schema.json"
        baseline_path = ROOT / "baselines" / "tenant-hardening-baseline.json"
        self.assertTrue(schema_path.is_file())
        self.assertTrue(baseline_path.is_file())

        schema = json.loads(schema_path.read_text(encoding="utf-8"))
        self.assertEqual(schema["$schema"], "https://json-schema.org/draft/2020-12/schema")
        self.assertEqual(validate.assert_recursive_no_additional_properties(schema, "schema"), [])

        baseline = json.loads(baseline_path.read_text(encoding="utf-8"))
        self.assertEqual(
            validate.validate_hardening_baseline(baseline, Path("baselines/tenant-hardening-baseline.json"), schema),
            [],
        )
        controls_by_id = {c["controlId"]: c for c in baseline["controls"]}
        self.assertEqual(set(controls_by_id.keys()), {f"INTUNE-0{i}" for i in range(1, 7)})
        self.assertEqual(controls_by_id["INTUNE-01"]["tier"], "TierB")
        self.assertEqual(controls_by_id["INTUNE-02"]["tier"], "TierB")
        self.assertEqual(controls_by_id["INTUNE-03"]["tier"], "TierA")
        self.assertEqual(controls_by_id["INTUNE-04"]["tier"], "DriftAuditOnly")
        self.assertEqual(controls_by_id["INTUNE-05"]["tier"], "TierA")
        self.assertEqual(controls_by_id["INTUNE-06"]["tier"], "TierB")

        # Enrollment templates exist and validate cleanly
        plat = json.loads((PROFILES_DIR / "enrollment" / "platform-restrictions.json").read_text(encoding="utf-8"))
        self.assertEqual(validate.validate_enrollment_profile(plat, Path("platform-restrictions.json")), [])
        self.assertEqual(plat["schema"], "avd-ops-intune-platform-restrictions/v1")
        by_platform = {p["platformType"]: p for p in plat["policies"]}
        self.assertTrue(
            set(by_platform.keys()) >= {"windows", "ios", "android", "androidForWork", "mac"}
        )
        self.assertTrue(by_platform["windows"]["platformRestriction"]["personalDeviceEnrollmentBlocked"])

        limit = json.loads((PROFILES_DIR / "enrollment" / "device-limit-restriction.json").read_text(encoding="utf-8"))
        self.assertEqual(validate.validate_enrollment_profile(limit, Path("device-limit-restriction.json")), [])
        self.assertEqual(limit["limit"], 5)

        # Negative cases: extra property, missing control, broken profileRef, invalid enrollment templates
        bad_extra = dict(baseline, unexpected="nope")
        self.assertTrue(validate.validate_hardening_baseline(bad_extra, Path("bad.json"), schema))

        bad_missing_ctrl = dict(baseline, controls=baseline["controls"][:-1])
        self.assertTrue(validate.validate_hardening_baseline(bad_missing_ctrl, Path("bad.json"), schema))

        bad_ref = json.loads(baseline_path.read_text(encoding="utf-8"))
        bad_ref["controls"][1]["profileRefs"].append("profiles/enrollment/does-not-exist.json")
        self.assertTrue(validate.validate_hardening_baseline(bad_ref, Path("bad-ref.json"), schema))

        bad_plat = json.loads((PROFILES_DIR / "enrollment" / "platform-restrictions.json").read_text(encoding="utf-8"))
        for pol in bad_plat["policies"]:
            if pol["platformType"] == "windows":
                pol["platformRestriction"]["personalDeviceEnrollmentBlocked"] = False
        self.assertTrue(validate.validate_enrollment_profile(bad_plat, Path("bad-plat.json")))

        retired_plat = {
            "@odata.type": "#microsoft.graph.deviceEnrollmentPlatformRestrictionsConfiguration",
            "displayName": "[avd-ops-hardening] Retired Multi-Platform",
        }
        self.assertTrue(validate.validate_enrollment_profile(retired_plat, Path("retired-plat.json")))

        bad_limit = dict(limit, limit=0)
        self.assertTrue(validate.validate_enrollment_profile(bad_limit, Path("bad-limit.json")))


if __name__ == "__main__":
    unittest.main()


