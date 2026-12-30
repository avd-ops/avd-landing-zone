#!/usr/bin/env python3
"""Offline unit and integration tests for avd-m365 scripts and contracts."""

from __future__ import annotations

import copy
import importlib.util
import json
import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


def _load_m365_validate():
    spec = importlib.util.spec_from_file_location("avd_m365_validate", ROOT / "scripts" / "validate.py")
    assert spec is not None and spec.loader is not None
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


validate = _load_m365_validate()


def find_pwsh() -> str:
    """Resolve PowerShell 7 executable."""
    for candidate in ("pwsh", "pwsh.exe", "/home/antigravity/.local/bin/pwsh"):
        path = shutil.which(candidate) or (candidate if Path(candidate).is_file() else None)
        if path:
            return path
    raise RuntimeError("pwsh not found on PATH")


def find_bash() -> str | None:
    """Resolve Git Bash on Windows or bash on Linux/macOS."""
    win_git_bash = Path(r"C:\Program Files\Git\bin\bash.exe")
    if win_git_bash.is_file():
        return str(win_git_bash)
    return shutil.which("bash")


class TestM365ControlPlane(unittest.TestCase):
    """Test suite for avd-m365 validation, idempotent CRUD, SKU checks, USGov/GCC High, and teardown."""

    def setUp(self) -> None:
        self.pwsh = find_pwsh()
        self.temp_dir = Path(tempfile.mkdtemp(prefix="avd-m365-test-"))
        self.entra_manifest_path = self.temp_dir / "entra-manifest.json"
        self.m365_manifest_path = self.temp_dir / "m365-manifest.json"
        self.run_manifest_path = self.temp_dir / "m365-run-manifest.json"
        self.mock_graph_path = self.temp_dir / "mock-graph.json"

        entra_payload = {
            "schema": "avd-ops-entra-manifest/v1",
            "environment": "dev",
            "cloud": "commercial",
            "prefix": "avd",
            "groups": {
                "avdUsersGroupId": "00000000-0000-0000-0000-000000000011",
                "avdAdminsGroupId": "00000000-0000-0000-0000-000000000012",
                "sessionHostsDynamicGroupId": "00000000-0000-0000-0000-000000000013",
                "breakGlassExcludeGroupId": "00000000-0000-0000-0000-000000000014",
            },
            "conditionalAccess": [],
            "entraKerberosReady": True,
        }
        self.entra_manifest_path.write_text(json.dumps(entra_payload, indent=2), encoding="utf-8")

    def tearDown(self) -> None:
        shutil.rmtree(self.temp_dir, ignore_errors=True)

    def test_repo_and_schema_validation(self) -> None:
        """Verify repository JSON files, C26 contract, baseline rules, and contract validator."""
        errors = validate.run_validation()
        self.assertEqual(errors, [])

        c26_path = ROOT / "contracts" / "cloud-environments.json"
        self.assertTrue(c26_path.is_file())
        c26_data = json.loads(c26_path.read_text(encoding="utf-8"))
        self.assertEqual(c26_data["schema"], "avd-cloud-environments/v1")
        self.assertEqual(c26_data["clouds"]["usgov"]["graphEndpoint"], "https://graph.microsoft.us")

        bad_manifest = self.temp_dir / "bad-manifest.json"
        bad_manifest.write_text(
            json.dumps(
                {
                    "schema": "wrong-schema",
                    "environment": "staging",
                    "oneDriveKfmEnabled": "yes",
                    "extraField": True,
                }
            ),
            encoding="utf-8",
        )
        schema = json.loads((ROOT / "contracts" / "m365-manifest.schema.json").read_text(encoding="utf-8"))
        manifest_errors: list[str] = []
        validate.validate_m365_manifest(bad_manifest, schema, manifest_errors)
        self.assertTrue(any("missing required property" in e for e in manifest_errors))
        self.assertTrue(any("additional property 'extraField'" in e for e in manifest_errors))
        self.assertTrue(any("must equal 'avd-ops-m365-manifest/v1'" in e for e in manifest_errors))

        bad_baseline = json.loads((ROOT / "baselines" / "vdi-workplace-baseline.json").read_text(encoding="utf-8"))
        bad_baseline["sharePoint"]["sharingCapability"] = "invalidMode"
        bad_baseline["sharePoint"]["idleSessionSignOut"]["signOutAfterInSeconds"] = 60
        bad_baseline["sharePoint"]["idleSessionSignOut"]["warnAfterInSeconds"] = 120
        bad_baseline["sharePoint"]["excludedFileExtensionsForSyncApp"] = [".pst", ".ost"]
        baseline_errors: list[str] = []
        validate.validate_baseline_data(bad_baseline, "bad-baseline.json", baseline_errors)
        self.assertTrue(any("sharePoint.sharingCapability" in e for e in baseline_errors))
        self.assertTrue(any("signOutAfterInSeconds" in e for e in baseline_errors))
        self.assertTrue(any("dotless file extensions" in e for e in baseline_errors))

        good_baseline = json.loads((ROOT / "baselines" / "vdi-workplace-baseline.json").read_text(encoding="utf-8"))
        self.assertEqual(good_baseline["sharePoint"]["excludedFileExtensionsForSyncApp"], ["pst", "ost"])

    def test_preflight_sku_check_rejects_missing_service_plans(self) -> None:
        """Verify Deploy-AvdM365.ps1 fails in preflight when required M365 SKUs are absent."""
        mock_state = {
            "subscribedSkus": [
                {
                    "skuPartNumber": "FLOW_FREE",
                    "capabilityStatus": "Enabled",
                    "servicePlans": [
                        {"servicePlanName": "FLOW_P2_VIRAL", "provisioningStatus": "Success"}
                    ],
                }
            ],
            "organization": [{"id": "00000000-0000-0000-0000-000000000099", "displayName": "Contoso"}],
            "configurationPolicies": [],
        }
        self.mock_graph_path.write_text(json.dumps(mock_state, indent=2), encoding="utf-8")

        env = os.environ.copy()
        env["AVD_OPS_MOCK_GRAPH_PATH"] = str(self.mock_graph_path)

        proc = subprocess.run(
            [
                self.pwsh,
                "-NoProfile",
                "-File",
                str(ROOT / "scripts" / "Deploy-AvdM365.ps1"),
                "-EntraManifestPath",
                str(self.entra_manifest_path),
                "-OutputPath",
                str(self.m365_manifest_path),
                "-RunManifestPath",
                str(self.run_manifest_path),
                "-Confirm:$false",
            ],
            env=env,
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("Preflight SKU check failed", proc.stderr + proc.stdout)
        self.assertFalse(self.m365_manifest_path.exists())

    def test_idempotent_create_and_update_workflow(self) -> None:
        """Verify first run creates stamped policies and second run updates them idempotently."""
        tenant_id = "00000000-0000-0000-0000-000000000099"
        mock_state = {
            "subscribedSkus": [
                {
                    "skuPartNumber": "SPE_E5",
                    "capabilityStatus": "Enabled",
                    "servicePlans": [
                        {"servicePlanName": "SHAREPOINTENTERPRISE", "provisioningStatus": "Success"},
                        {"servicePlanName": "TEAMS1", "provisioningStatus": "Success"},
                        {"servicePlanName": "OFFICESUBSCRIPTION", "provisioningStatus": "Success"},
                    ],
                }
            ],
            "organization": [{"id": tenant_id, "displayName": "Contoso Sandbox"}],
            "configurationPolicies": [],
        }
        self.mock_graph_path.write_text(json.dumps(mock_state, indent=2), encoding="utf-8")

        env = os.environ.copy()
        env["AVD_OPS_MOCK_GRAPH_PATH"] = str(self.mock_graph_path)

        cmd = [
            self.pwsh,
            "-NoProfile",
            "-File",
            str(ROOT / "scripts" / "Deploy-AvdM365.ps1"),
            "-EntraManifestPath",
            str(self.entra_manifest_path),
            "-OutputPath",
            str(self.m365_manifest_path),
            "-RunManifestPath",
            str(self.run_manifest_path),
            "-Confirm:$false",
        ]

        first = subprocess.run(cmd, env=env, capture_output=True, text=True, check=False)
        self.assertEqual(first.returncode, 0, msg=first.stderr + first.stdout)

        run_manifest_1 = json.loads(self.run_manifest_path.read_text(encoding="utf-8"))
        self.assertEqual(run_manifest_1["stamp"], "[avd-ops-avd-dev]")
        self.assertEqual(run_manifest_1["cloud"], "commercial")
        self.assertEqual(run_manifest_1["tenantId"], tenant_id)
        self.assertEqual(len(run_manifest_1["resources"]), 4)
        for res in run_manifest_1["resources"]:
            self.assertTrue(res["displayName"].startswith("[avd-ops-avd-dev]"))
            if res["resourceType"] == "sharepointTenantSettings":
                self.assertFalse(res["created"])
                self.assertEqual(res["operation"], "updated")
            else:
                self.assertTrue(res["created"])
                self.assertEqual(res["operation"], "created")

        m365_manifest = json.loads(self.m365_manifest_path.read_text(encoding="utf-8"))
        self.assertEqual(
            m365_manifest,
            {
                "schema": "avd-ops-m365-manifest/v1",
                "environment": "dev",
                "cloud": "commercial",
                "sharePointSuffix": ".sharepoint.com",
                "teamsVdiMode": "SlimCoreAndWebRtc",
                "oneDriveKfmEnabled": True,
                "teamsVdiOptimizationEnabled": True,
                "sharedComputerActivationEnabled": True,
                "sharePointBaselineApplied": True,
            },
        )
        self.assertEqual(validate.run_validation(manifest_paths=[self.m365_manifest_path]), [])

        # Verify verified Settings Catalog IDs, dynamic tenant ID, and Teams VDI SlimCore OMA-URI
        state_after_first = json.loads(self.mock_graph_path.read_text(encoding="utf-8"))
        self.assertEqual(len(state_after_first["configurationPolicies"]), 2)
        self.assertEqual(len(state_after_first["deviceConfigurations"]), 1)
        self.assertEqual(
            state_after_first["sharepointSettings"]["sharingCapability"],
            "existingExternalUserSharingOnly",
        )
        self.assertEqual(
            state_after_first["sharepointSettings"]["excludedFileExtensionsForSyncApp"],
            ["pst", "ost"],
        )
        onedrive_pol = next(
            p for p in state_after_first["configurationPolicies"] if "OneDrive" in p["name"]
        )
        onedrive_json = json.dumps(onedrive_pol["settings"])
        self.assertIn(tenant_id, onedrive_json)
        self.assertIn("device_vendor_msft_policy_config_onedrivengscv2~policy~onedrivengsc_silentaccountconfig", onedrive_json)
        self.assertIn("device_vendor_msft_policy_config_onedrivengscv2.updates~policy~onedrivengsc_kfmoptinnowizard", onedrive_json)
        self.assertIn("device_vendor_msft_policy_config_onedrivengscv2~policy~onedrivengsc_filesondemandenabled", onedrive_json)
        self.assertNotIn("device_vendor_msft_policy_config_silentaccountconfig", onedrive_json)
        self.assertEqual(
            onedrive_pol["settings"][0]["settingInstance"]["choiceSettingValue"]["@odata.type"],
            "#microsoft.graph.deviceManagementConfigurationChoiceSettingValue",
        )

        apps_pol = next(
            p for p in state_after_first["configurationPolicies"] if "M365 Apps" in p["name"]
        )
        apps_json = json.dumps(apps_pol["settings"])
        self.assertIn("device_vendor_msft_policy_config_office16v2~policy~l_microsoftofficemachine~l_licensingsettings_l_sharedcomputerlicensing", apps_json)
        self.assertIn("pdates~policy~l_microsoftofficemachine~l_updates_l_updatebranch_l_updatebranchid_monthlyenterprise", apps_json)
        self.assertIn("user_vendor_msft_policy_config_outlk16v2~policy~l_microsoftofficeoutlook~l_toolsaccounts~l_exchangesettings~l_cachedexchangemode_l_configurecachedexchangemode", apps_json)
        self.assertEqual(
            apps_pol["settings"][0]["settingInstance"]["choiceSettingValue"]["@odata.type"],
            "#microsoft.graph.deviceManagementConfigurationChoiceSettingValue",
        )

        teams_cfg = state_after_first["deviceConfigurations"][0]
        self.assertEqual(teams_cfg["@odata.type"], "#microsoft.graph.windows10CustomConfiguration")
        self.assertIn("AllowedNonAdminPackageFamilyNameRules", json.dumps(teams_cfg["omaSettings"]))
        self.assertIn("Microsoft.Teams.SlimCoreVdi*.*_8wekyb3d8bbwe", json.dumps(teams_cfg["omaSettings"]))
        self.assertNotIn("vdimediaoptimization", json.dumps(state_after_first["configurationPolicies"]).lower())

        # Second run against existing Graph policies should PATCH (update) and mark created=False
        second = subprocess.run(cmd, env=env, capture_output=True, text=True, check=False)
        self.assertEqual(second.returncode, 0, msg=second.stderr + second.stdout)

        run_manifest_2 = json.loads(self.run_manifest_path.read_text(encoding="utf-8"))
        self.assertEqual(len(run_manifest_2["resources"]), 4)
        for res in run_manifest_2["resources"]:
            self.assertFalse(res["created"])
            self.assertEqual(res["operation"], "updated")

        state_after_second = json.loads(self.mock_graph_path.read_text(encoding="utf-8"))
        self.assertEqual(len(state_after_second["configurationPolicies"]), 2)
        self.assertEqual(len(state_after_second["deviceConfigurations"]), 1)
        patch_calls = [
            r for r in state_after_second["requests"] if r["method"] == "PATCH"
        ]
        # 1 SharePoint PATCH on run 1 + 4 PATCHes (OneDrive, M365 Apps, Teams OMA-URI, SharePoint) on run 2
        self.assertEqual(len(patch_calls), 5)
        config_policy_patches = [
            r for r in patch_calls if "/beta/deviceManagement/configurationPolicies/" in r["uri"]
        ]
        self.assertEqual(len(config_policy_patches), 2)
        for req in config_policy_patches:
            self.assertIn("name", req["body"])
            self.assertIn("description", req["body"])
            self.assertNotIn("settings", req["body"])
        for pol in state_after_second["configurationPolicies"]:
            self.assertTrue(pol.get("settings"), msg=f"Policy '{pol['name']}' lost settings on metadata-only PATCH")

    def test_preflight_sku_check_accepts_business_premium_and_gcchigh_service_plans(self) -> None:
        """Verify preflight accepts real SPB (OFFICE_BUSINESS/SHAREPOINTSTANDARD) and GCC High (TEAMS_AR_GCCHIGH) plans."""
        tenant_id = "00000000-0000-0000-0000-000000000077"
        spb_mock_state = {
            "subscribedSkus": [
                {
                    "skuPartNumber": "SPB",
                    "capabilityStatus": "Enabled",
                    "servicePlans": [
                        {"servicePlanName": "SHAREPOINTSTANDARD", "provisioningStatus": "Success"},
                        {"servicePlanName": "TEAMS1", "provisioningStatus": "Success"},
                        {"servicePlanName": "OFFICE_BUSINESS", "provisioningStatus": "Success"},
                    ],
                }
            ],
            "organization": [{"id": tenant_id, "displayName": "Contoso SMB"}],
            "configurationPolicies": [],
        }
        self.mock_graph_path.write_text(json.dumps(spb_mock_state, indent=2), encoding="utf-8")

        env = os.environ.copy()
        env["AVD_OPS_MOCK_GRAPH_PATH"] = str(self.mock_graph_path)
        spb_proc = subprocess.run(
            [
                self.pwsh,
                "-NoProfile",
                "-File",
                str(ROOT / "scripts" / "Deploy-AvdM365.ps1"),
                "-EntraManifestPath",
                str(self.entra_manifest_path),
                "-OutputPath",
                str(self.m365_manifest_path),
                "-RunManifestPath",
                str(self.run_manifest_path),
                "-Confirm:$false",
            ],
            env=env,
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(spb_proc.returncode, 0, msg=spb_proc.stderr + spb_proc.stdout)

        # GCC High SPE_E3_USGOV_GCCHIGH uses TEAMS_AR_GCCHIGH
        entra_usgov = json.loads(self.entra_manifest_path.read_text(encoding="utf-8"))
        entra_usgov["cloud"] = "usgov"
        self.entra_manifest_path.write_text(json.dumps(entra_usgov, indent=2), encoding="utf-8")

        gcchigh_mock_state = {
            "azEnvironment": "AzureUSGovernment",
            "mgEnvironment": "USGov",
            "subscribedSkus": [
                {
                    "skuPartNumber": "SPE_E3_USGOV_GCCHIGH",
                    "capabilityStatus": "Enabled",
                    "servicePlans": [
                        {"servicePlanName": "SHAREPOINTENTERPRISE", "provisioningStatus": "Success"},
                        {"servicePlanName": "TEAMS_AR_GCCHIGH", "provisioningStatus": "Success"},
                        {"servicePlanName": "OFFICESUBSCRIPTION", "provisioningStatus": "Success"},
                    ],
                }
            ],
            "organization": [
                {
                    "id": tenant_id,
                    "displayName": "Contoso GCC High",
                    "verifiedDomains": [{"name": "contoso.onmicrosoft.us", "isInitial": True}],
                }
            ],
            "siteRoot": {
                "id": f"contoso,{tenant_id},00000000-0000-0000-0000-000000000002",
                "webUrl": "https://contoso.sharepoint.us",
            },
            "configurationPolicies": [],
        }
        self.mock_graph_path.write_text(json.dumps(gcchigh_mock_state, indent=2), encoding="utf-8")
        gcchigh_proc = subprocess.run(
            [
                self.pwsh,
                "-NoProfile",
                "-File",
                str(ROOT / "scripts" / "Deploy-AvdM365.ps1"),
                "-EntraManifestPath",
                str(self.entra_manifest_path),
                "-OutputPath",
                str(self.m365_manifest_path),
                "-RunManifestPath",
                str(self.run_manifest_path),
                "-Cloud",
                "usgov",
                "-Confirm:$false",
            ],
            env=env,
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(gcchigh_proc.returncode, 0, msg=gcchigh_proc.stderr + gcchigh_proc.stdout)

    def test_usgov_gcc_high_routing_sharepoint_us_and_webrtc_mode(self) -> None:
        """Verify usgov profile routes to graph.microsoft.us, validates .sharepoint.us, and sets WebRtc Teams mode."""
        tenant_id = "00000000-0000-0000-0000-000000000088"
        entra_usgov = json.loads(self.entra_manifest_path.read_text(encoding="utf-8"))
        entra_usgov["cloud"] = "usgov"
        self.entra_manifest_path.write_text(json.dumps(entra_usgov, indent=2), encoding="utf-8")

        mock_state = {
            "azEnvironment": "AzureUSGovernment",
            "mgEnvironment": "USGov",
            "subscribedSkus": [
                {
                    "skuPartNumber": "SPE_E5_USGOV_GCCHIGH",
                    "capabilityStatus": "Enabled",
                    "servicePlans": [
                        {"servicePlanName": "SHAREPOINTENTERPRISE", "provisioningStatus": "Success"},
                        {"servicePlanName": "TEAMS1", "provisioningStatus": "Success"},
                        {"servicePlanName": "OFFICESUBSCRIPTION", "provisioningStatus": "Success"},
                    ],
                }
            ],
            "organization": [
                {
                    "id": tenant_id,
                    "displayName": "Contoso USGov Sandbox",
                    "verifiedDomains": [{"name": "contoso.onmicrosoft.us", "isInitial": True}],
                }
            ],
            "siteRoot": {
                "id": f"contoso,{tenant_id},00000000-0000-0000-0000-000000000001",
                "webUrl": "https://contoso.sharepoint.us",
            },
            "configurationPolicies": [],
        }
        self.mock_graph_path.write_text(json.dumps(mock_state, indent=2), encoding="utf-8")

        env = os.environ.copy()
        env["AVD_OPS_MOCK_GRAPH_PATH"] = str(self.mock_graph_path)

        proc = subprocess.run(
            [
                self.pwsh,
                "-NoProfile",
                "-File",
                str(ROOT / "scripts" / "Deploy-AvdM365.ps1"),
                "-EntraManifestPath",
                str(self.entra_manifest_path),
                "-OutputPath",
                str(self.m365_manifest_path),
                "-RunManifestPath",
                str(self.run_manifest_path),
                "-Cloud",
                "usgov",
                "-Confirm:$false",
            ],
            env=env,
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(proc.returncode, 0, msg=proc.stderr + proc.stdout)

        m365_manifest = json.loads(self.m365_manifest_path.read_text(encoding="utf-8"))
        self.assertEqual(
            m365_manifest,
            {
                "schema": "avd-ops-m365-manifest/v1",
                "environment": "dev",
                "cloud": "usgov",
                "sharePointSuffix": ".sharepoint.us",
                "teamsVdiMode": "WebRtc",
                "oneDriveKfmEnabled": True,
                "teamsVdiOptimizationEnabled": True,
                "sharedComputerActivationEnabled": True,
                "sharePointBaselineApplied": True,
            },
        )
        self.assertEqual(validate.run_validation(manifest_paths=[self.m365_manifest_path]), [])

        state_after = json.loads(self.mock_graph_path.read_text(encoding="utf-8"))
        self.assertGreater(len(state_after["requests"]), 0)
        for req in state_after["requests"]:
            self.assertTrue(req["uri"].startswith("https://graph.microsoft.us/"), msg=req["uri"])
            self.assertNotIn("graph.microsoft.com", req["uri"])

        onedrive_pol = next(
            p for p in state_after["configurationPolicies"] if "OneDrive" in p["name"]
        )
        self.assertIn("device_vendor_msft_policy_config_onedrivengscv2.updates~policy~onedrivengsc_kfmoptinnowizard", json.dumps(onedrive_pol["settings"]))
        self.assertIn(tenant_id, json.dumps(onedrive_pol["settings"]))
        self.assertEqual(len(state_after.get("deviceConfigurations", [])), 0)

        run_manifest = json.loads(self.run_manifest_path.read_text(encoding="utf-8"))
        teams_res = next(r for r in run_manifest["resources"] if r["pillar"] == "teamsVdi")
        self.assertEqual(teams_res["resourceType"], "teamsVdiPrerequisites")
        self.assertFalse(teams_res["created"])
        self.assertEqual(teams_res["operation"], "attested")
        self.assertEqual(run_manifest["teamsVdiPrerequisites"]["mode"], "WebRtc")
        self.assertTrue(
            any(
                r["method"] == "PATCH" and r["uri"] == "https://graph.microsoft.us/v1.0/admin/sharepoint/settings"
                for r in state_after["requests"]
            )
        )

    def test_cross_cloud_mismatch_fails_closed(self) -> None:
        """Verify Deploy-AvdM365.ps1 aborts before issuing any Graph calls on cloud mismatch."""
        mock_state = {
            "subscribedSkus": [],
            "requests": [],
        }
        self.mock_graph_path.write_text(json.dumps(mock_state, indent=2), encoding="utf-8")

        env = os.environ.copy()
        env["AVD_OPS_MOCK_GRAPH_PATH"] = str(self.mock_graph_path)

        # entra-manifest.json has cloud='commercial', but -Cloud 'usgov' is passed
        proc = subprocess.run(
            [
                self.pwsh,
                "-NoProfile",
                "-File",
                str(ROOT / "scripts" / "Deploy-AvdM365.ps1"),
                "-EntraManifestPath",
                str(self.entra_manifest_path),
                "-OutputPath",
                str(self.m365_manifest_path),
                "-RunManifestPath",
                str(self.run_manifest_path),
                "-Cloud",
                "usgov",
                "-Confirm:$false",
            ],
            env=env,
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("Cloud boundary mismatch", proc.stderr + proc.stdout)
        state_after = json.loads(self.mock_graph_path.read_text(encoding="utf-8"))
        self.assertEqual(state_after.get("requests", []), [])

    def test_remove_enforces_discard_last_copy_and_selective_deletion(self) -> None:
        """Verify Remove-AvdM365.ps1 requires -DiscardLastCopy and only deletes created stamped policies."""
        mock_state = {
            "configurationPolicies": [
                {"id": "00000000-0000-0000-0000-000000000001", "name": "[avd-ops-avd-dev] M365 OneDrive VDI & KFM Baseline"},
                {"id": "00000000-0000-0000-0000-000000000002", "name": "[avd-ops-avd-dev] M365 Teams VDI Media Optimization"},
                {"id": "00000000-0000-0000-0000-000000000003", "name": "[preexisting] Corporate Policy"},
            ],
            "requests": [],
        }
        self.mock_graph_path.write_text(json.dumps(mock_state, indent=2), encoding="utf-8")

        run_manifest = {
            "schema": "avd-ops-m365-run-manifest/v1",
            "environment": "dev",
            "cloud": "commercial",
            "prefix": "avd",
            "stamp": "[avd-ops-avd-dev]",
            "resources": [
                {
                    "id": "00000000-0000-0000-0000-000000000001",
                    "displayName": "[avd-ops-avd-dev] M365 OneDrive VDI & KFM Baseline",
                    "resourceType": "deviceManagementConfigurationPolicy",
                    "uri": "https://graph.microsoft.com/beta/deviceManagement/configurationPolicies/00000000-0000-0000-0000-000000000001",
                    "created": True,
                },
                {
                    "id": "00000000-0000-0000-0000-000000000002",
                    "displayName": "[avd-ops-avd-dev] M365 Teams VDI Media Optimization",
                    "resourceType": "deviceManagementConfigurationPolicy",
                    "uri": "https://graph.microsoft.com/beta/deviceManagement/configurationPolicies/00000000-0000-0000-0000-000000000002",
                    "created": False,
                },
                {
                    "id": "00000000-0000-0000-0000-000000000003",
                    "displayName": "[preexisting] Corporate Policy",
                    "resourceType": "deviceManagementConfigurationPolicy",
                    "uri": "https://graph.microsoft.com/beta/deviceManagement/configurationPolicies/00000000-0000-0000-0000-000000000003",
                    "created": True,
                },
                {
                    "id": "sharepoint-tenant-settings",
                    "displayName": "[avd-ops-avd-dev] M365 SharePoint Tenant Settings Baseline",
                    "resourceType": "sharepointTenantSettings",
                    "uri": "https://graph.microsoft.com/v1.0/admin/sharepoint/settings",
                    "created": False,
                },
            ],
        }
        self.run_manifest_path.write_text(json.dumps(run_manifest, indent=2), encoding="utf-8")

        env = os.environ.copy()
        env["AVD_OPS_MOCK_GRAPH_PATH"] = str(self.mock_graph_path)

        # Without -DiscardLastCopy -> must fail and preserve run manifest
        without_flag = subprocess.run(
            [
                self.pwsh,
                "-NoProfile",
                "-File",
                str(ROOT / "scripts" / "Remove-AvdM365.ps1"),
                "-RunManifestPath",
                str(self.run_manifest_path),
                "-Confirm:$false",
            ],
            env=env,
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertNotEqual(without_flag.returncode, 0)
        self.assertIn("-DiscardLastCopy", without_flag.stderr + without_flag.stdout)
        self.assertTrue(self.run_manifest_path.exists())

        # With -DiscardLastCopy -> must delete only resource 1 and remove run manifest
        with_flag = subprocess.run(
            [
                self.pwsh,
                "-NoProfile",
                "-File",
                str(ROOT / "scripts" / "Remove-AvdM365.ps1"),
                "-RunManifestPath",
                str(self.run_manifest_path),
                "-DiscardLastCopy",
                "-Confirm:$false",
            ],
            env=env,
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(with_flag.returncode, 0, msg=with_flag.stderr + with_flag.stdout)
        self.assertFalse(self.run_manifest_path.exists())

        final_state = json.loads(self.mock_graph_path.read_text(encoding="utf-8"))
        remaining_ids = [p["id"] for p in final_state["configurationPolicies"]]
        self.assertEqual(
            remaining_ids,
            [
                "00000000-0000-0000-0000-000000000002",
                "00000000-0000-0000-0000-000000000003",
            ],
        )
        delete_calls = [r for r in final_state["requests"] if r["method"] == "DELETE"]
        self.assertEqual(len(delete_calls), 1)
        self.assertTrue(delete_calls[0]["uri"].endswith("00000000-0000-0000-0000-000000000001"))

    def test_bash_wrapper_dry_run(self) -> None:
        """Verify deploy-m365.sh executes Deploy-AvdM365.ps1 in dry-run mode (commercial and usgov) and validates output."""
        bash_exe = find_bash()
        if not bash_exe:
            self.skipTest("bash not available")

        env = os.environ.copy()
        env["AVD_OPS_DRY_RUN"] = "1"
        env["PATH"] = f"{Path(self.pwsh).parent}{os.pathsep}{env.get('PATH', '')}"

        proc = subprocess.run(
            [
                bash_exe,
                str(ROOT / "scripts" / "deploy-m365.sh"),
                str(self.entra_manifest_path),
                str(self.m365_manifest_path),
                str(ROOT / "baselines" / "vdi-workplace-baseline.json"),
                str(self.run_manifest_path),
            ],
            env=env,
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(proc.returncode, 0, msg=proc.stderr + proc.stdout)
        self.assertTrue(self.m365_manifest_path.is_file())
        self.assertTrue(self.run_manifest_path.is_file())

        # Also test --cloud usgov via deploy-m365.sh
        entra_usgov = json.loads(self.entra_manifest_path.read_text(encoding="utf-8"))
        entra_usgov["cloud"] = "usgov"
        self.entra_manifest_path.write_text(json.dumps(entra_usgov, indent=2), encoding="utf-8")

        proc_gov = subprocess.run(
            [
                bash_exe,
                str(ROOT / "scripts" / "deploy-m365.sh"),
                "--cloud",
                "usgov",
                str(self.entra_manifest_path),
                str(self.m365_manifest_path),
                str(ROOT / "baselines" / "vdi-workplace-baseline.json"),
                str(self.run_manifest_path),
            ],
            env=env,
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(proc_gov.returncode, 0, msg=proc_gov.stderr + proc_gov.stdout)
        gov_manifest = json.loads(self.m365_manifest_path.read_text(encoding="utf-8"))
        self.assertEqual(gov_manifest["cloud"], "usgov")
        self.assertEqual(gov_manifest["sharePointSuffix"], ".sharepoint.us")
        self.assertEqual(gov_manifest["teamsVdiMode"], "WebRtc")

    def test_usgov_pester_suite(self) -> None:
        """Execute tests/UsGovCloud.Tests.ps1 in PowerShell 7."""
        proc = subprocess.run(
            [
                self.pwsh,
                "-NoProfile",
                "-File",
                str(ROOT / "tests" / "UsGovCloud.Tests.ps1"),
            ],
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(proc.returncode, 0, msg=proc.stderr + proc.stdout)

    def test_tenant_hardening_baseline_and_schema(self) -> None:
        """Verify tenant-hardening-baseline.json against m365-hardening-baseline.schema.json."""
        schema_path = ROOT / "contracts" / "m365-hardening-baseline.schema.json"
        baseline_path = ROOT / "baselines" / "tenant-hardening-baseline.json"
        self.assertTrue(schema_path.is_file())
        self.assertTrue(baseline_path.is_file())

        schema = json.loads(schema_path.read_text(encoding="utf-8"))
        self.assertEqual(schema["$schema"], "https://json-schema.org/draft/2020-12/schema")
        self.assertEqual(validate.assert_recursive_no_additional_properties(schema, "schema"), [])

        baseline = json.loads(baseline_path.read_text(encoding="utf-8"))
        errs: list[str] = []
        validate.validate_hardening_baseline(baseline, "baselines/tenant-hardening-baseline.json", schema, errs)
        self.assertEqual(errs, [])

        self.assertEqual(baseline["extendsBaseline"], "baselines/vdi-workplace-baseline.json")
        self.assertEqual(baseline["sharePointNormalized"]["excludedFileExtensionsForSyncApp"], ["pst", "ost"])
        self.assertEqual(baseline["cloudParity"]["commercial"]["exchangeEnvironmentName"], "O365Default")
        self.assertIsNone(baseline["cloudParity"]["commercial"]["teamsAdminEnvironment"])
        self.assertEqual(baseline["cloudParity"]["commercial"]["spfInclude"], "spf.protection.outlook.com")
        self.assertEqual(baseline["cloudParity"]["usgov"]["exchangeEnvironmentName"], "O365USGovGCCHigh")
        self.assertEqual(baseline["cloudParity"]["usgov"]["teamsAdminEnvironment"], "TeamsGCCH")
        self.assertEqual(baseline["cloudParity"]["usgov"]["spfInclude"], "spf.protection.office365.us")

        controls_by_id = {c["controlId"]: c for c in baseline["controls"]}
        self.assertEqual(set(controls_by_id.keys()), {f"M365-0{i}" for i in range(1, 8)})
        self.assertEqual(controls_by_id["M365-03"]["tier"], "DriftAuditOnly")

        # Negative cases: extra property, leading dots on excluded extensions, missing control, wrong usgov Teams env
        bad_extra = dict(baseline, extraProp="disallowed")
        errs_extra: list[str] = []
        validate.validate_hardening_baseline(bad_extra, "bad-extra", schema, errs_extra)
        self.assertTrue(errs_extra)

        bad_dots = json.loads(baseline_path.read_text(encoding="utf-8"))
        bad_dots["sharePointNormalized"]["excludedFileExtensionsForSyncApp"] = [".pst", ".ost"]
        errs_dots: list[str] = []
        validate.validate_hardening_baseline(bad_dots, "bad-dots", schema, errs_dots)
        self.assertTrue(errs_dots)

        bad_missing = dict(baseline, controls=baseline["controls"][:-1])
        errs_missing: list[str] = []
        validate.validate_hardening_baseline(bad_missing, "bad-missing", schema, errs_missing)
        self.assertTrue(errs_missing)

        bad_gov = json.loads(baseline_path.read_text(encoding="utf-8"))
        bad_gov["cloudParity"]["usgov"]["teamsAdminEnvironment"] = None
        errs_gov: list[str] = []
        validate.validate_hardening_baseline(bad_gov, "bad-gov", schema, errs_gov)
        self.assertTrue(errs_gov)

    def test_assignment_filter_targeting_and_missing_filter_fail_closed(self) -> None:
        """Verify Intune assignment filter targeting (single include, multi exclude physical-desktop, missing fail-closed)."""
        mock_state = {
            "subscribedSkus": [
                {
                    "skuPartNumber": "SPE_E5",
                    "capabilityStatus": "Enabled",
                    "servicePlans": [
                        {"servicePlanName": "SHAREPOINTENTERPRISE", "provisioningStatus": "Success"},
                        {"servicePlanName": "TEAMS1", "provisioningStatus": "Success"},
                        {"servicePlanName": "OFFICESUBSCRIPTION", "provisioningStatus": "Success"},
                    ],
                }
            ],
            "organization": [{"id": "00000000-0000-0000-0000-000000000099", "displayName": "Contoso"}],
            "assignmentFilters": [
                {"id": "00000000-0000-0000-0000-00000000f001", "displayName": "[avd-ops-avd-dev] AVD Multi-Session Hosts", "rule": '(device.operatingSystemSKU -eq "ServerRdsh")'},
                {"id": "00000000-0000-0000-0000-00000000f002", "displayName": "[avd-ops-avd-dev] AVD Personal Hosts", "rule": '(device.operatingSystemSKU -in ["Enterprise"]) and (device.deviceName -startsWith "avd-")'},
                {"id": "00000000-0000-0000-0000-00000000f003", "displayName": "[avd-ops-avd-dev] Windows 365 Cloud PCs", "rule": '(device.model -startsWith "Cloud PC")'},
                {"id": "00000000-0000-0000-0000-00000000f004", "displayName": "[avd-ops-avd-dev] Physical Desktops", "rule": '(device.operatingSystemSKU -ne "ServerRdsh") and (device.model -notContains "Cloud PC") and (device.deviceName -notContains "avd-")'},
            ],
            "configurationPolicies": [],
            "deviceConfigurations": [],
        }
        self.mock_graph_path.write_text(json.dumps(mock_state, indent=2), encoding="utf-8")

        env = os.environ.copy()
        env["AVD_OPS_MOCK_GRAPH_PATH"] = str(self.mock_graph_path)

        # Single filter include
        single_proc = subprocess.run(
            [
                self.pwsh, "-NoProfile", "-File", str(ROOT / "scripts" / "Deploy-AvdM365.ps1"),
                "-EntraManifestPath", str(self.entra_manifest_path),
                "-OutputPath", str(self.m365_manifest_path),
                "-RunManifestPath", str(self.run_manifest_path),
                "-UseAssignmentFilters",
                "-Confirm:$false",
            ],
            env=env, capture_output=True, text=True, check=False,
        )
        self.assertEqual(single_proc.returncode, 0, msg=single_proc.stderr + single_proc.stdout)
        state_single = json.loads(self.mock_graph_path.read_text(encoding="utf-8"))
        assign_calls_single = [r for r in state_single["requests"] if r["uri"].endswith("/assign")]
        self.assertTrue(len(assign_calls_single) >= 3)
        first_target = assign_calls_single[0]["body"]["assignments"][0]["target"]
        self.assertEqual(first_target["deviceAndAppManagementAssignmentFilterId"], "00000000-0000-0000-0000-00000000f001")
        self.assertEqual(first_target["deviceAndAppManagementAssignmentFilterType"], "include")

        # Multi-filter (-IncludeWin365) excludes physical-desktop
        mock_state["requests"] = []
        self.mock_graph_path.write_text(json.dumps(mock_state, indent=2), encoding="utf-8")
        multi_proc = subprocess.run(
            [
                self.pwsh, "-NoProfile", "-File", str(ROOT / "scripts" / "Deploy-AvdM365.ps1"),
                "-EntraManifestPath", str(self.entra_manifest_path),
                "-OutputPath", str(self.m365_manifest_path),
                "-RunManifestPath", str(self.run_manifest_path),
                "-IncludeWin365",
                "-Confirm:$false",
            ],
            env=env, capture_output=True, text=True, check=False,
        )
        self.assertEqual(multi_proc.returncode, 0, msg=multi_proc.stderr + multi_proc.stdout)
        state_multi = json.loads(self.mock_graph_path.read_text(encoding="utf-8"))
        assign_calls_multi = [r for r in state_multi["requests"] if r["uri"].endswith("/assign")]
        multi_target = assign_calls_multi[0]["body"]["assignments"][0]["target"]
        self.assertEqual(multi_target["deviceAndAppManagementAssignmentFilterId"], "00000000-0000-0000-0000-00000000f004")
        self.assertEqual(multi_target["deviceAndAppManagementAssignmentFilterType"], "exclude")

        # Missing required filter fails closed
        mock_state["assignmentFilters"] = []
        mock_state["requests"] = []
        self.mock_graph_path.write_text(json.dumps(mock_state, indent=2), encoding="utf-8")
        miss_proc = subprocess.run(
            [
                self.pwsh, "-NoProfile", "-File", str(ROOT / "scripts" / "Deploy-AvdM365.ps1"),
                "-EntraManifestPath", str(self.entra_manifest_path),
                "-OutputPath", str(self.m365_manifest_path),
                "-RunManifestPath", str(self.run_manifest_path),
                "-AssignmentFilterNames", "win365-cloudpc",
                "-Confirm:$false",
            ],
            env=env, capture_output=True, text=True, check=False,
        )
        self.assertNotEqual(miss_proc.returncode, 0)
        self.assertIn("assignment filter", (miss_proc.stderr + miss_proc.stdout).lower())

    def test_greenfield_handoff_semantic_rules_and_cli(self) -> None:
        """Verify validate_greenfield_handoff rules (a)-(d), reparse/gitignore checks, and --handoff CLI wiring."""
        repo_root = ROOT.parent.parent
        schema_path = repo_root / "contracts" / "schemas" / "m365-greenfield-handoff.schema.json"
        commercial_path = repo_root / "contracts" / "examples" / "m365-greenfield-handoff.commercial.example.json"
        self.assertTrue(schema_path.is_file())
        self.assertTrue(commercial_path.is_file())

        schema = json.loads(schema_path.read_text(encoding="utf-8"))
        base_payload = json.loads(commercial_path.read_text(encoding="utf-8"))

        # Positive CLI --handoff with commercial example
        self.assertEqual(validate.main(["--handoff", str(commercial_path)]), 0)

        # Rule (a): capabilityTier == beta-monitor requires utcm.apiVersion == beta
        bad_beta_tier = copy.deepcopy(base_payload)
        bad_beta_tier["utcm"]["monitor"]["baseline"]["baselineResources"][0]["capabilityTier"] = "beta-monitor"
        errs_a: list[str] = []
        validate.validate_greenfield_handoff(bad_beta_tier, "rule-a-fail", schema, errs_a)
        self.assertTrue(any("beta-monitor" in e and "apiVersion" in e for e in errs_a), msg=errs_a)

        good_beta_tier = copy.deepcopy(bad_beta_tier)
        good_beta_tier["utcm"]["apiVersion"] = "beta"
        errs_a_ok: list[str] = []
        validate.validate_greenfield_handoff(good_beta_tier, "rule-a-ok", schema, errs_a_ok)
        self.assertEqual(errs_a_ok, [])

        # Rule (b): monitorOnly with inline baseline requires dailyResourceCount >= 4 * len(baselineResources) and <= 800
        bad_daily = copy.deepcopy(base_payload)
        bad_daily["utcm"]["monitor"]["dailyResourceCount"] = 3
        errs_b: list[str] = []
        validate.validate_greenfield_handoff(bad_daily, "rule-b-fail", schema, errs_b)
        self.assertTrue(any("dailyResourceCount" in e for e in errs_b), msg=errs_b)

        # Rule (d): every baseline.parameters[].displayName must be referenced by baselineResources[].properties[]
        bad_unused_param = copy.deepcopy(base_payload)
        bad_unused_param["utcm"]["monitor"]["baseline"]["parameters"] = [
            {
                "displayName": "unusedParam",
                "description": "Not referenced anywhere",
                "parameterType": "string",
                "defaultValue": "val",
            }
        ]
        errs_d: list[str] = []
        validate.validate_greenfield_handoff(bad_unused_param, "rule-d-fail", schema, errs_d)
        self.assertTrue(any("unusedParam" in e for e in errs_d), msg=errs_d)

        good_used_param = copy.deepcopy(bad_unused_param)
        good_used_param["utcm"]["monitor"]["baseline"]["parameters"][0]["displayName"] = "allowAppsFlag"
        good_used_param["utcm"]["monitor"]["baseline"]["baselineResources"][0]["properties"][0]["value"][0]["value"] = (
            "${allowAppsFlag}"
        )
        errs_d_ok: list[str] = []
        validate.validate_greenfield_handoff(good_used_param, "rule-d-ok", schema, errs_d_ok)
        self.assertEqual(errs_d_ok, [])

        # Rule (c): local-attach tenant binding, non-zero GUID, outside-repo pass, inside-repo gitignore guard
        local_attach = copy.deepcopy(base_payload)
        local_attach["exportMode"] = "local-attach"
        local_attach["redactionStatus"] = "local-unredacted"
        local_attach["upstreamContracts"]["tenantId"] = "11111111-1111-1111-1111-111111111111"
        local_attach["verificationBridge"]["tenantId"] = "22222222-2222-2222-2222-222222222222"
        errs_c_mismatch: list[str] = []
        validate.validate_greenfield_handoff(local_attach, "rule-c-mismatch", schema, errs_c_mismatch)
        self.assertTrue(any("must match verificationBridge.tenantId" in e for e in errs_c_mismatch), msg=errs_c_mismatch)

        zero_guid = copy.deepcopy(local_attach)
        zero_guid["upstreamContracts"]["tenantId"] = "00000000-0000-0000-0000-000000000000"
        zero_guid["verificationBridge"]["tenantId"] = "00000000-0000-0000-0000-000000000000"
        errs_c_zero: list[str] = []
        validate.validate_greenfield_handoff(zero_guid, "rule-c-zero", schema, errs_c_zero)
        self.assertTrue(any("must not be all-zero" in e for e in errs_c_zero), msg=errs_c_zero)

        valid_local = copy.deepcopy(local_attach)
        valid_local["verificationBridge"]["tenantId"] = "11111111-1111-1111-1111-111111111111"
        ext_file = self.temp_dir / "external-handoff.json"
        ext_file.write_text(json.dumps(valid_local), encoding="utf-8")
        # External path outside repo must pass without failing git check-ignore
        self.assertEqual(validate.main(["--handoff", str(ext_file)]), 0)

        # Inside a temporary git repo: unignored fails, gitignored passes
        mock_repo = self.temp_dir / "mock-repo"
        mock_repo.mkdir()
        subprocess.run(["git", "init", str(mock_repo)], check=True, capture_output=True, text=True)
        (mock_repo / ".gitignore").write_text("*local-attach*.json\n", encoding="utf-8")
        unignored_file = mock_repo / "unignored.json"
        unignored_file.write_text(json.dumps(valid_local), encoding="utf-8")
        errs_unignored: list[str] = []
        validate.validate_greenfield_handoff(
            valid_local,
            "rule-c-unignored",
            schema,
            errs_unignored,
            handoff_path=unignored_file,
            repo_root=mock_repo,
        )
        self.assertTrue(any("must be gitignored" in e for e in errs_unignored), msg=errs_unignored)

        ignored_file = mock_repo / "tenant.local-attach.json"
        ignored_file.write_text(json.dumps(valid_local), encoding="utf-8")
        errs_ignored: list[str] = []
        validate.validate_greenfield_handoff(
            valid_local,
            "rule-c-ignored",
            schema,
            errs_ignored,
            handoff_path=ignored_file,
            repo_root=mock_repo,
        )
        self.assertEqual(errs_ignored, [])

        # CLI --handoff returns non-zero on invalid handoff
        bad_cli_file = self.temp_dir / "bad-handoff.json"
        bad_cli_file.write_text(json.dumps(bad_beta_tier), encoding="utf-8")
        self.assertEqual(validate.main(["--handoff", str(bad_cli_file)]), 1)

        # Reparse-point / symlink guard
        real_dir = self.temp_dir / "real-dir"
        real_dir.mkdir()
        (real_dir / "handoff.json").write_text(json.dumps(valid_local), encoding="utf-8")
        link_dir = self.temp_dir / "link-dir"
        link_created = False
        if os.name == "nt":
            mk = subprocess.run(
                ["cmd", "/c", "mklink", "/J", str(link_dir), str(real_dir)],
                capture_output=True,
                text=True,
                check=False,
            )
            link_created = mk.returncode == 0
        else:
            try:
                link_dir.symlink_to(real_dir, target_is_directory=True)
                link_created = True
            except OSError:
                link_created = False
        if link_created:
            self.assertEqual(validate.main(["--handoff", str(link_dir / "handoff.json")]), 1)


if __name__ == "__main__":
    unittest.main()
