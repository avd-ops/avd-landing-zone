"""Unit tests for scripts/ci/check_secure_defaults_gate.py (ADR 0079 Wave 1B)."""

from __future__ import annotations

import ast
import importlib.util
import json
import shutil
import sys
import tempfile
import unittest
from datetime import UTC, datetime
from pathlib import Path

from jsonschema import Draft202012Validator, ValidationError

REPO_ROOT = Path(__file__).resolve().parents[3]
SCRIPT_PATH = REPO_ROOT / "scripts" / "ci" / "check_secure_defaults_gate.py"

SPEC = importlib.util.spec_from_file_location("check_secure_defaults_gate", SCRIPT_PATH)
assert SPEC is not None and SPEC.loader is not None
MOD = importlib.util.module_from_spec(SPEC)
sys.modules[SPEC.name] = MOD
SPEC.loader.exec_module(MOD)


class SecureDefaultsGateTests(unittest.TestCase):
    def _copy_minimal_repo(self) -> Path:
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        root = Path(tmp.name)

        rel_dirs = [
            "contracts/deploy",
            "planes/security/bicep",
            "planes/security/parameters",
            "planes/intune/profiles",
            "planes/entra/policies",
            "planes/entra/baselines",
            "tests/deploy/fixtures",
        ]
        for rel in rel_dirs:
            src = REPO_ROOT / rel
            if src.exists():
                shutil.copytree(src, root / rel, dirs_exist_ok=True)

        shutil.copy2(
            REPO_ROOT / "contracts/threat-register.json",
            root / "contracts/threat-register.json",
        )
        return root

    def test_script_uses_stdlib_only_no_jsonschema(self) -> None:
        tree = ast.parse(SCRIPT_PATH.read_text(encoding="utf-8"))
        imported: set[str] = set()
        for node in ast.walk(tree):
            if isinstance(node, ast.Import):
                for alias in node.names:
                    imported.add(alias.name.split(".")[0])
            elif isinstance(node, ast.ImportFrom) and node.module:
                imported.add(node.module.split(".")[0])
        self.assertNotIn("jsonschema", imported)
        self.assertTrue(imported.issubset(sys.stdlib_module_names), imported - sys.stdlib_module_names)

    def test_real_repo_passes(self) -> None:
        self.assertEqual(MOD.check_root(REPO_ROOT), [])

    def test_conformance_cases_align_with_draft_2020_12_schema(self) -> None:
        cfg_schema = json.loads(
            (REPO_ROOT / "contracts/deploy/deploy-config.schema.json").read_text(
                encoding="utf-8"
            )
        )
        Draft202012Validator.check_schema(cfg_schema)
        validator = Draft202012Validator(cfg_schema)

        fixture = json.loads(
            (REPO_ROOT / "tests/deploy/fixtures/security-waivers-conformance.json").read_text(
                encoding="utf-8"
            )
        )
        base_config = fixture["baseConfig"]
        for case in fixture["cases"]:
            cfg = dict(base_config)
            cfg["securityWaivers"] = MOD.expand_conformance_waivers(case)
            if case["expectValid"]:
                validator.validate(cfg)
            elif case.get("expectErrorTag") == "schema":
                with self.assertRaises(ValidationError, msg=case["id"]):
                    validator.validate(cfg)

    def test_rejects_weakened_deny_session_host_east_west_and_armed_containment(self) -> None:
        root = self._copy_minimal_repo()
        bicep_path = root / "planes/security/bicep/main.bicep"
        text = bicep_path.read_text(encoding="utf-8")
        bicep_path.write_text(
            text.replace(
                "param denySessionHostEastWest bool = true",
                "param denySessionHostEastWest bool = false",
            ).replace(
                "param containmentEnabled bool = false",
                "param containmentEnabled bool = true",
            ),
            encoding="utf-8",
        )
        findings = MOD.check_root(root)
        self.assertTrue(any("denySessionHostEastWest" in f for f in findings), findings)
        self.assertTrue(any("containmentEnabled" in f for f in findings), findings)

    def test_rejects_commented_out_bicep_defaults_and_preserves_strings(self) -> None:
        root = self._copy_minimal_repo()
        bicep_path = root / "planes/security/bicep/main.bicep"
        orig = bicep_path.read_text(encoding="utf-8")

        # Line comment bypass attempt
        bicep_path.write_text(
            orig.replace(
                "param denySessionHostEastWest bool = true",
                "// param denySessionHostEastWest bool = true\nparam denySessionHostEastWest bool = false",
            ),
            encoding="utf-8",
        )
        findings = MOD.check_root(root)
        self.assertTrue(any("denySessionHostEastWest" in f for f in findings), findings)

        # Block comment bypass attempt on all three security invariants
        bicep_path.write_text(
            orig.replace(
                "param denySessionHostEastWest bool = true",
                "/* param denySessionHostEastWest bool = true */\nparam denySessionHostEastWest bool = false",
            )
            .replace(
                "param containmentEnabled bool = false",
                "/*\nparam containmentEnabled bool = false\n*/\nparam containmentEnabled bool = true",
            )
            .replace(
                "output eastWestIsolationEnabled bool = denySessionHostEastWest",
                "// output eastWestIsolationEnabled bool = denySessionHostEastWest\noutput eastWestIsolationEnabled bool = false",
            ),
            encoding="utf-8",
        )
        findings_block = MOD.check_root(root)
        self.assertTrue(any("denySessionHostEastWest" in f for f in findings_block), findings_block)
        self.assertTrue(any("containmentEnabled" in f for f in findings_block), findings_block)
        self.assertTrue(any("eastWestIsolationEnabled" in f for f in findings_block), findings_block)

        # String literals with // or /* */ are preserved, while comments inside ${...} are stripped
        sample = (
            "var url = 'https://contoso.com/*keep*/'\n"
            "var interp = 'prefix-${ /* drop */ name }-suffix' // drop\n"
            "var multi = '''\n// keep inside multiline\n'''\n"
        )
        stripped = MOD.strip_bicep_comments(sample)
        self.assertIn("'https://contoso.com/*keep*/'", stripped)
        self.assertIn("'prefix-${   name }-suffix'", stripped)
        self.assertIn("// keep inside multiline", stripped)
        self.assertNotIn("// drop", stripped)
        self.assertNotIn("/* drop */", stripped)

    def test_rejects_bicepparam_overriding_east_west_or_containment(self) -> None:
        root = self._copy_minimal_repo()
        lab_param = root / "planes/security/parameters/lab.bicepparam"
        lab_param.write_text(
            lab_param.read_text(encoding="utf-8")
            + "\nparam denySessionHostEastWest = false\nparam containmentEnabled = true\n",
            encoding="utf-8",
        )
        findings = MOD.check_root(root)
        self.assertTrue(any("denySessionHostEastWest" in f for f in findings), findings)
        self.assertTrue(any("containmentEnabled" in f for f in findings), findings)

        # A comment alone in .bicepparam should not trigger, while an inline block comment bypass must trigger
        lab_param.write_text(
            "// param denySessionHostEastWest = false\nparam /* inline */ containmentEnabled = true\n",
            encoding="utf-8",
        )
        findings_comment = MOD.check_root(root)
        self.assertFalse(any("denySessionHostEastWest" in f for f in findings_comment), findings_comment)
        self.assertTrue(any("containmentEnabled" in f for f in findings_comment), findings_comment)

    def test_rejects_enforced_ca_policy_or_missing_break_glass(self) -> None:
        root = self._copy_minimal_repo()
        ca_path = root / "planes/entra/policies/conditional-access/avd-require-mfa.json"
        doc = json.loads(ca_path.read_text(encoding="utf-8"))
        doc["state"] = "enabled"
        doc["conditions"]["users"].pop("excludeGroups", None)
        ca_path.write_bytes((json.dumps(doc, indent=2) + "\n").encode("utf-8"))

        findings = MOD.check_root(root)
        self.assertTrue(any("enabledForReportingButNotEnforced" in f for f in findings), findings)
        self.assertTrue(any("break-glass" in f for f in findings), findings)

    def test_rejects_intune_local_admin_or_broad_exclusions(self) -> None:
        root = self._copy_minimal_repo()
        w365_path = root / "planes/intune/profiles/win365/user-setting.json"
        w365 = json.loads(w365_path.read_text(encoding="utf-8"))
        w365["localAdminEnabled"] = True
        w365_path.write_bytes((json.dumps(w365, indent=2) + "\n").encode("utf-8"))

        excl_path = root / "planes/intune/profiles/settings-catalog/avd-defender-fslogix-exclusions.json"
        excl = json.loads(excl_path.read_text(encoding="utf-8"))
        excl["settings"][0]["settingInstance"]["simpleSettingCollectionValue"].append(
            {
                "@odata.type": "#microsoft.graph.deviceManagementConfigurationStringSettingValue",
                "value": ".exe",
            }
        )
        excl_path.write_bytes((json.dumps(excl, indent=2) + "\n").encode("utf-8"))

        findings = MOD.check_root(root)
        self.assertTrue(any("localAdminEnabled" in f for f in findings), findings)
        self.assertTrue(any("excluded extensions" in f for f in findings), findings)

    def test_rejects_prepopulated_security_waivers_in_presets_and_bicepparam(self) -> None:
        root = self._copy_minimal_repo()
        cfg_path = root / "tests/deploy/fixtures/deploy-config.valid.json"
        cfg = json.loads(cfg_path.read_text(encoding="utf-8"))
        cfg["securityWaivers"] = [
            {
                "controlId": "t05-avd-private-link-hub-peered",
                "threatId": "AVD-T05",
                "reason": "Pre-populated waiver must be rejected in committed fixtures.",
                "issuedUtc": "2026-12-20T00:00:00Z",
                "expiresUtc": "2027-01-15T00:00:00Z",
                "approvedBy": "security-lead",
            }
        ]
        cfg_path.write_bytes((json.dumps(cfg, indent=2) + "\n").encode("utf-8"))

        param_path = root / "planes/security/parameters/lab.bicepparam"
        param_path.write_text(
            param_path.read_text(encoding="utf-8") + "\nparam securityWaivers = []\n",
            encoding="utf-8",
        )

        findings = MOD.check_root(root)
        self.assertTrue(any("deploy-config.valid.json" in f and "securityWaivers" in f for f in findings), findings)
        self.assertTrue(any("lab.bicepparam" in f and "securityWaivers" in f for f in findings), findings)

    def test_rejects_checkpoint_schema_drift_and_non_waivable_waiver_or_block(self) -> None:
        root = self._copy_minimal_repo()
        ckpt_path = root / "contracts/deploy/deploy-checkpoint.schema.json"
        ckpt = json.loads(ckpt_path.read_text(encoding="utf-8"))
        ckpt["$defs"]["deployConfig"]["properties"].pop("securityWaivers", None)
        ckpt_path.write_bytes((json.dumps(ckpt, indent=2) + "\n").encode("utf-8"))

        tr_path = root / "contracts/threat-register.json"
        tr = json.loads(tr_path.read_text(encoding="utf-8"))
        for threat in tr["threats"]:
            for ctrl in threat["controls"]:
                if ctrl.get("waivable") is False:
                    ctrl["enforcementPath"] = "waiver-or-block"
                    break
        tr_path.write_bytes((json.dumps(tr, indent=2) + "\n").encode("utf-8"))

        findings = MOD.check_root(root)
        self.assertTrue(any("$defs.deployConfig.properties" in f for f in findings), findings)
        self.assertTrue(any("non-waivable cannot use waiver-or-block" in f for f in findings), findings)

    def test_validate_waivers_rejects_180d_plus_1s_and_astral_variation_selector(self) -> None:
        tr = json.loads(
            (REPO_ROOT / "contracts/threat-register.json").read_text(encoding="utf-8")
        )
        c38_index = MOD.build_c38_control_index(tr)
        now_dt, _ = MOD.parse_strict_iso_utc("2026-12-29T18:00:00Z")
        assert now_dt is not None

        too_long = [
            {
                "controlId": "t05-avd-private-link-hub-peered",
                "threatId": "AVD-T05",
                "reason": "Window exceeds 180 days by exactly one second.",
                "issuedUtc": "2026-12-29T18:00:00Z",
                "expiresUtc": "2027-06-27T18:00:01Z",
                "approvedBy": "security-lead",
            }
        ]
        errs_long = MOD.validate_waivers(too_long, now_utc=now_dt, c38_index=c38_index)
        self.assertEqual([t for t, _ in errs_long], ["window_exceeds_180_days"])

        astral = [
            {
                "controlId": "t05-avd-private-link-hub-peered",
                "threatId": "AVD-T05",
                "reason": f"Astral variation selector {chr(0xE0100)} smuggling attempt.",
                "issuedUtc": "2026-12-20T00:00:00Z",
                "expiresUtc": "2027-01-15T00:00:00Z",
                "approvedBy": "security-lead",
            }
        ]
        errs_astral = MOD.validate_waivers(astral, now_utc=now_dt, c38_index=c38_index)
        self.assertEqual([t for t, _ in errs_astral], ["reason_smuggling"])

    def test_validate_waivers_preserves_100ns_precision_for_7_digit_fractions(self) -> None:
        tr = json.loads(
            (REPO_ROOT / "contracts/threat-register.json").read_text(encoding="utf-8")
        )
        c38_index = MOD.build_c38_control_index(tr)
        now_ts, now_err = MOD.parse_strict_iso_utc("2026-12-29T18:00:00Z")
        self.assertIsNone(now_err)
        assert now_ts is not None

        # 2026-12-20T00:00:00Z + 180d = 2027-06-18T00:00:00Z; +100ns (.0000001Z) must fail
        over_by_100ns = [
            {
                "controlId": "t05-avd-private-link-hub-peered",
                "threatId": "AVD-T05",
                "reason": "Window exceeds 180 days by 100 nanoseconds (1 tick).",
                "issuedUtc": "2026-12-20T00:00:00Z",
                "expiresUtc": "2027-06-18T00:00:00.0000001Z",
                "approvedBy": "security-lead",
            }
        ]
        errs_100ns = MOD.validate_waivers(over_by_100ns, now_utc=now_ts, c38_index=c38_index)
        self.assertEqual([t for t, _ in errs_100ns], ["window_exceeds_180_days"])

        # Exact 180d with matching 100ns offset on both endpoints is valid
        exact_180d = [
            {
                "controlId": "t05-avd-private-link-hub-peered",
                "threatId": "AVD-T05",
                "reason": "Window is exactly 180 days with matching 100ns ticks.",
                "issuedUtc": "2026-12-20T00:00:00.0000001Z",
                "expiresUtc": "2027-06-18T00:00:00.0000001Z",
                "approvedBy": "security-lead",
            }
        ]
        self.assertEqual(
            MOD.validate_waivers(
                exact_180d,
                now_utc=datetime(2026, 12, 29, 18, 0, 0, tzinfo=UTC),
                c38_index=c38_index,
            ),
            [],
        )

        # Sub-microsecond inverted window (200ns vs 100ns)
        inverted_100ns = [
            {
                "controlId": "t05-avd-private-link-hub-peered",
                "threatId": "AVD-T05",
                "reason": "Expiry precedes issued by 100 nanoseconds (1 tick).",
                "issuedUtc": "2026-12-20T00:00:00.0000002Z",
                "expiresUtc": "2026-12-20T00:00:00.0000001Z",
                "approvedBy": "security-lead",
            }
        ]
        errs_inv = MOD.validate_waivers(inverted_100ns, now_utc=now_ts, c38_index=c38_index)
        self.assertEqual([t for t, _ in errs_inv], ["inverted_window"])


if __name__ == "__main__":
    unittest.main()
