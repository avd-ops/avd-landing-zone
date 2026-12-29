#!/usr/bin/env python3
# Personal project, not for production, as is; not affiliated with the author's employer or Microsoft.
"""Offline unit tests for avd-entra control plane scripts and contract validator."""

from __future__ import annotations

import importlib.util
import json
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
_VALIDATE_SPEC = importlib.util.spec_from_file_location("entra_validate", ROOT / "scripts" / "validate.py")
assert _VALIDATE_SPEC is not None and _VALIDATE_SPEC.loader is not None
validate = importlib.util.module_from_spec(_VALIDATE_SPEC)
_VALIDATE_SPEC.loader.exec_module(validate)


class TestEntraControlPlane(unittest.TestCase):
    def test_repo_validation_passes(self) -> None:
        errors = validate.validate_repo()
        self.assertEqual(errors, [])

    def test_c26_contract_matches_avd_assess(self) -> None:
        c26_path = ROOT / "contracts" / "cloud-environments.json"
        self.assertTrue(c26_path.is_file())
        c26 = json.loads(c26_path.read_text(encoding="utf-8"))
        self.assertEqual(c26["schema"], "avd-cloud-environments/v1")
        self.assertEqual(c26["clouds"]["commercial"]["graphEndpoint"], "https://graph.microsoft.com")
        self.assertEqual(c26["clouds"]["commercial"]["entraEnvironment"], "Global")
        self.assertEqual(c26["clouds"]["usgov"]["graphEndpoint"], "https://graph.microsoft.us")
        self.assertEqual(c26["clouds"]["usgov"]["entraEnvironment"], "USGov")
        self.assertEqual(c26["clouds"]["usgov"]["azCloudName"], "AzureUSGovernment")

    def test_manifest_schema_validation_catches_invalid_payloads(self) -> None:
        errors: list[str] = []
        validate.validate_manifest_data(
            {
                "schema": "wrong/v1",
                "cloud": "mars",
                "complianceProfile": "none",
                "environment": "staging",
                "prefix": "a",
                "groups": {},
                "conditionalAccess": [{"displayName": "x", "state": "invalid", "policyId": ""}],
                "entraKerberosReady": "yes",
                "extraKey": True,
            },
            "bad-manifest.json",
            errors,
        )
        self.assertGreaterEqual(len(errors), 8)

    def test_deploy_and_teardown_offline_pwsh(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            manifest_path = tmp_path / "entra-manifest.json"
            run_manifest_path = tmp_path / "entra-run-manifest.json"

            cmd = [
                "pwsh",
                "-NoProfile",
                "-File",
                str(ROOT / "scripts" / "Deploy-AvdEntra.ps1"),
                "-Prefix",
                "avd",
                "-Environment",
                "dev",
                "-StorageAccountFqdn",
                "stavddev01.file.core.windows.net",
                "-InitializeGraphApp",
                "-SeedLabUsers",
                "-OutputPath",
                str(manifest_path),
                "-RunManifestPath",
                str(run_manifest_path),
                "-DryRun",
            ]
            proc = subprocess.run(cmd, cwd=str(ROOT), capture_output=True, text=True, check=False)
            self.assertEqual(proc.returncode, 0, msg=f"STDOUT: {proc.stdout}\nSTDERR: {proc.stderr}")
            self.assertTrue(manifest_path.is_file())
            self.assertTrue(run_manifest_path.is_file())

            errors = validate.validate_repo(manifest_path)
            self.assertEqual(errors, [])

            manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
            self.assertEqual(manifest["schema"], "avd-ops-entra-manifest/v1")
            self.assertEqual(manifest["cloud"], "commercial")
            self.assertEqual(manifest["complianceProfile"], "standard")
            self.assertTrue(manifest["entraKerberosReady"])
            self.assertEqual(manifest["conditionalAccess"][0]["state"], "enabledForReportingButNotEnforced")

            # Verify teardown without -DiscardLastCopy fails on stateful resources
            rm_fail = subprocess.run(
                [
                    "pwsh",
                    "-NoProfile",
                    "-Command",
                    f"& '{ROOT / 'scripts' / 'Remove-AvdEntra.ps1'}' -RunManifestPath '{run_manifest_path}' -DryRun -Confirm:$false",
                ],
                cwd=str(ROOT),
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertNotEqual(rm_fail.returncode, 0)
            self.assertIn("DiscardLastCopy", rm_fail.stderr + rm_fail.stdout)

            # Verify teardown with -DiscardLastCopy succeeds
            rm_ok = subprocess.run(
                [
                    "pwsh",
                    "-NoProfile",
                    "-Command",
                    f"& '{ROOT / 'scripts' / 'Remove-AvdEntra.ps1'}' -RunManifestPath '{run_manifest_path}' -DiscardLastCopy -DryRun -Confirm:$false",
                ],
                cwd=str(ROOT),
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(rm_ok.returncode, 0, msg=f"STDOUT: {rm_ok.stdout}\nSTDERR: {rm_ok.stderr}")

    def test_usgov_deploy_and_itar_cui_offline_pwsh(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            manifest_path = tmp_path / "entra-manifest.json"
            run_manifest_path = tmp_path / "entra-run-manifest.json"

            cmd = [
                "bash",
                str(ROOT / "scripts" / "deploy-entra.sh"),
                "--cloud",
                "usgov",
                "--dry-run",
                "avdgov",
                "prod",
                str(manifest_path),
                str(run_manifest_path),
            ]
            proc = subprocess.run(cmd, cwd=str(ROOT), capture_output=True, text=True, check=False)
            self.assertEqual(proc.returncode, 0, msg=f"STDOUT: {proc.stdout}\nSTDERR: {proc.stderr}")

            errors = validate.validate_repo(manifest_path)
            self.assertEqual(errors, [])

            manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
            self.assertEqual(manifest["cloud"], "usgov")
            self.assertEqual(manifest["complianceProfile"], "itar-cui")
            ca = manifest["conditionalAccess"][0]
            self.assertEqual(ca["complianceProfile"], "itar-cui")
            self.assertEqual(
                ca["authenticationStrength"],
                ["windowsHelloForBusiness", "fido2", "x509CertificateMultiFactor"],
            )

            run_manifest = json.loads(run_manifest_path.read_text(encoding="utf-8"))
            self.assertEqual(run_manifest["cloud"], "usgov")
            self.assertEqual(run_manifest["complianceProfile"], "itar-cui")

    def test_operator_planes_contract_and_docs(self) -> None:
        clouds = json.loads((ROOT / "contracts" / "cloud-environments.json").read_text(encoding="utf-8"))
        by_id = {e["id"]: e for e in clouds["environments"]}
        self.assertEqual(by_id["commercial"]["oidcAudience"], "api://AzureADTokenExchange")
        self.assertEqual(by_id["usgov"]["oidcAudience"], "api://AzureADTokenExchangeUSGov")
        self.assertTrue(by_id["usgov"]["loginEndpoint"].endswith(".us"))

        planes_cfg = json.loads((ROOT / "contracts" / "operator-planes.json").read_text(encoding="utf-8"))
        self.assertEqual(planes_cfg["schema"], "avd-ops-operator-planes/v1")
        denied_vals = set(planes_cfg["denyList"]["values"])
        denied_ids = {i.lower() for i in planes_cfg["denyList"]["ids"]}
        for plane_name, plane in planes_cfg["planes"].items():
            self.assertGreater(len(plane["usedBy"]), 0, msg=f"{plane_name} must list usedBy")
            roles = list(plane["appRoles"])
            for opt_group in plane.get("optionalAppRoles", {}).values():
                roles.extend(opt_group)
            for r in roles:
                self.assertNotIn(r["value"], denied_vals)
                self.assertNotIn(r["id"].lower(), denied_ids)
                self.assertTrue(r.get("purpose"))
                self.assertTrue(r.get("usedBy"))

        doc = (ROOT / "docs" / "operator-app.md").read_text(encoding="utf-8").lower()
        self.assertIn("reviewer approval", doc)
        self.assertIn("lab and ci", doc)
        self.assertIn("untested", doc)
        self.assertIn("scope tags", doc)

    def test_entra_hardening_baseline_and_ca_templates(self) -> None:
        import jsonschema

        schema_path = ROOT / "contracts" / "entra-hardening-baseline.schema.json"
        baseline_path = ROOT / "baselines" / "tenant-hardening-baseline.json"
        self.assertTrue(schema_path.is_file())
        self.assertTrue(baseline_path.is_file())

        schema = json.loads(schema_path.read_text(encoding="utf-8"))
        baseline = json.loads(baseline_path.read_text(encoding="utf-8"))
        self.assertEqual(schema["$schema"], "https://json-schema.org/draft/2020-12/schema")
        jsonschema.Draft202012Validator.check_schema(schema)
        jsonschema.validate(instance=baseline, schema=schema)

        control_ids = [c["controlId"] for c in baseline["controls"]]
        self.assertEqual(control_ids, [f"ENTRA-{i:02d}" for i in range(1, 17)])

        ca_dir = ROOT / "baselines" / "conditional-access"
        deploy_ca_dir = ROOT / "policies" / "conditional-access"
        self.assertEqual(list(deploy_ca_dir.glob("tenant-*.json")), [])

        ca_files = sorted(ca_dir.glob("tenant-*.json"))
        self.assertEqual(len(ca_files), 5)
        for cf in ca_files:
            data = json.loads(cf.read_text(encoding="utf-8"))
            self.assertTrue(data["displayName"].startswith("[avd-ops-hardening]"))
            self.assertEqual(data["state"], "enabledForReportingButNotEnforced")
            ca_errs: list[str] = []
            validate.validate_hardening_ca_template(data, cf.relative_to(ROOT), ca_errs)
            self.assertEqual(ca_errs, [])

    def test_hardening_validators_reject_invalid_inputs(self) -> None:
        import jsonschema

        schema = json.loads(
            (ROOT / "contracts" / "entra-hardening-baseline.schema.json").read_text(encoding="utf-8")
        )
        baseline = json.loads(
            (ROOT / "baselines" / "tenant-hardening-baseline.json").read_text(encoding="utf-8")
        )
        baseline["unexpectedField"] = True
        with self.assertRaises(jsonschema.ValidationError):
            jsonschema.validate(instance=baseline, schema=schema)

        ca_errs: list[str] = []
        validate.validate_hardening_ca_template(
            {
                "displayName": "[avd-ops-hardening] Invalid Enabled Policy",
                "state": "enabled",
                "conditions": {"applications": {}, "users": {}},
                "grantControls": {"operator": "OR", "builtInControls": ["block"]},
            },
            Path("baselines/conditional-access/tenant-block-legacy-auth.json"),
            ca_errs,
        )
        self.assertTrue(any("enabledForReportingButNotEnforced" in e for e in ca_errs))


if __name__ == "__main__":
    unittest.main()
