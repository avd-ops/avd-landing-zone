"""Unit tests for scripts/ci/check_deploy_contracts.py (ADR 0078 Wave 2B)."""

from __future__ import annotations

import hashlib
import importlib.util
import json
import os
import shutil
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

REPO_ROOT = Path(__file__).resolve().parents[3]
SCRIPT_PATH = REPO_ROOT / "scripts" / "ci" / "check_deploy_contracts.py"

SPEC = importlib.util.spec_from_file_location("check_deploy_contracts", SCRIPT_PATH)
assert SPEC is not None and SPEC.loader is not None
MOD = importlib.util.module_from_spec(SPEC)
sys.modules[SPEC.name] = MOD
SPEC.loader.exec_module(MOD)


class DeployContractsTests(unittest.TestCase):
    def _copy_repo_bundle(self) -> Path:
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        root = Path(tmp.name)

        src_contracts = REPO_ROOT / "contracts" / "deploy"
        dst_contracts = root / "contracts" / "deploy"
        dst_contracts.mkdir(parents=True, exist_ok=True)
        for item in src_contracts.iterdir():
            if item.is_file():
                shutil.copy2(item, dst_contracts / item.name)

        dst_scripts = root / "scripts" / "deploy"
        dst_scripts.mkdir(parents=True, exist_ok=True)
        baseline = json.loads(
            (dst_contracts / "baseline.lock.json").read_text(encoding="utf-8")
        )
        for rel_path in baseline["harnesses"]:
            src_file = REPO_ROOT / rel_path
            dst_file = root / rel_path
            dst_file.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(src_file, dst_file)

        return root

    def test_real_repo_passes(self) -> None:
        self.assertEqual(MOD.check_root(REPO_ROOT), [])

    def test_tampered_contract_bytes_fail(self) -> None:
        root = self._copy_repo_bundle()
        target = root / "contracts" / "deploy" / "deploy-contract.json"
        target.write_bytes(target.read_bytes() + b" ")
        findings = MOD.check_root(root)
        self.assertTrue(
            any("deploy-contract.json" in f and "mismatch" in f for f in findings),
            findings,
        )

    def test_tampered_baseline_lock_fails(self) -> None:
        root = self._copy_repo_bundle()
        baseline_path = root / "contracts" / "deploy" / "baseline.lock.json"
        baseline = json.loads(baseline_path.read_text(encoding="utf-8"))
        baseline["contracts"]["deploy-contract.json"]["sha256"] = "0" * 64
        baseline_path.write_bytes(
            (json.dumps(baseline, indent=2) + "\n").encode("utf-8")
        )
        findings = MOD.check_root(root)
        self.assertTrue(
            any(
                "deploy-contract.json" in f and "sha256 mismatch" in f for f in findings
            ),
            findings,
        )

    def test_tampered_paired_pricing_lock_json_fails(self) -> None:
        root = self._copy_repo_bundle()
        lock_path = root / "contracts" / "deploy" / "retail-prices.lock.json"
        lock_doc = json.loads(lock_path.read_text(encoding="utf-8"))
        lock_doc["rawLfSha256"] = "sha256:" + ("f" * 64)
        new_bytes = (json.dumps(lock_doc, indent=2) + "\n").encode("utf-8")
        lock_path.write_bytes(new_bytes)

        baseline_path = root / "contracts" / "deploy" / "baseline.lock.json"
        baseline = json.loads(baseline_path.read_text(encoding="utf-8"))
        baseline["contracts"]["retail-prices.lock.json"]["sha256"] = hashlib.sha256(
            new_bytes
        ).hexdigest()
        baseline["contracts"]["retail-prices.lock.json"]["bytes"] = len(new_bytes)
        baseline_path.write_bytes(
            (json.dumps(baseline, indent=2) + "\n").encode("utf-8")
        )

        findings = MOD.check_root(root)
        self.assertTrue(
            any("retail-prices.lock.json: rawLfSha256 mismatch" in f for f in findings),
            findings,
        )

    def test_tampered_paired_schema_lock_json_fails(self) -> None:
        root = self._copy_repo_bundle()
        lock_path = root / "contracts" / "deploy" / "caf-binding.lock.json"
        lock_doc = json.loads(lock_path.read_text(encoding="utf-8"))
        lock_doc["sha256"] = "f" * 64
        new_bytes = (json.dumps(lock_doc, indent=2) + "\n").encode("utf-8")
        lock_path.write_bytes(new_bytes)

        baseline_path = root / "contracts" / "deploy" / "baseline.lock.json"
        baseline = json.loads(baseline_path.read_text(encoding="utf-8"))
        baseline["contracts"]["caf-binding.lock.json"]["sha256"] = hashlib.sha256(
            new_bytes
        ).hexdigest()
        baseline["contracts"]["caf-binding.lock.json"]["bytes"] = len(new_bytes)
        baseline_path.write_bytes(
            (json.dumps(baseline, indent=2) + "\n").encode("utf-8")
        )

        findings = MOD.check_root(root)
        self.assertTrue(
            any("caf-binding.lock.json: sha256 mismatch" in f for f in findings),
            findings,
        )

    def test_cr_byte_injection_fails(self) -> None:
        root = self._copy_repo_bundle()
        target = root / "contracts" / "deploy" / "probe-contract.json"
        cr_bytes = target.read_bytes().replace(b"\n", b"\r\n")
        target.write_bytes(cr_bytes)

        baseline_path = root / "contracts" / "deploy" / "baseline.lock.json"
        baseline = json.loads(baseline_path.read_text(encoding="utf-8"))
        baseline["contracts"]["probe-contract.json"]["sha256"] = hashlib.sha256(
            cr_bytes
        ).hexdigest()
        baseline["contracts"]["probe-contract.json"]["bytes"] = len(cr_bytes)
        baseline_path.write_bytes(
            (json.dumps(baseline, indent=2) + "\n").encode("utf-8")
        )

        findings = MOD.check_root(root)
        self.assertTrue(
            any("probe-contract.json" in f and "CR (0x0D)" in f for f in findings),
            findings,
        )

    def test_byte_identical_mismatch_fails(self) -> None:
        root = self._copy_repo_bundle()
        harness = root / "scripts" / "deploy" / "Invoke-MissionLzDeploy.ps1"
        new_bytes = harness.read_bytes() + b"\n"
        harness.write_bytes(new_bytes)

        # Even if baseline migratedSha256 is updated, byte-identical requires sourceSha256 == migratedSha256.
        baseline_path = root / "contracts" / "deploy" / "baseline.lock.json"
        baseline = json.loads(baseline_path.read_text(encoding="utf-8"))
        baseline["harnesses"]["scripts/deploy/Invoke-MissionLzDeploy.ps1"][
            "migratedSha256"
        ] = hashlib.sha256(new_bytes).hexdigest()
        baseline_path.write_bytes(
            (json.dumps(baseline, indent=2) + "\n").encode("utf-8")
        )

        findings = MOD.check_root(root)
        self.assertTrue(
            any(
                "Invoke-MissionLzDeploy.ps1" in f
                and "sourceSha256 != migratedSha256" in f
                for f in findings
            ),
            findings,
        )

    def test_unexpected_extra_file_and_subdir_in_contracts_deploy_fail(self) -> None:
        root = self._copy_repo_bundle()
        (root / "contracts" / "deploy" / "extra.json").write_bytes(b"{}\n")
        (root / "contracts" / "deploy" / "nested").mkdir()
        findings = MOD.check_root(root)
        self.assertTrue(
            any("extra.json: unexpected file" in f for f in findings), findings
        )
        self.assertTrue(
            any("nested: unexpected subdirectory" in f for f in findings), findings
        )

    def test_symlink_or_reparse_point_fails(self) -> None:
        root = self._copy_repo_bundle()
        target = root / "contracts" / "deploy" / "deploy-contract.json"
        link = root / "contracts" / "deploy" / "extra-link.json"
        try:
            os.symlink(target, link)
        except OSError:
            with mock.patch.object(
                MOD,
                "_is_reparse_or_symlink",
                side_effect=lambda p: p.name == "deploy-contract.json",
            ):
                findings = MOD.check_root(root)
            self.assertTrue(
                any("symlink or reparse point is forbidden" in f for f in findings),
                findings,
            )
            return

        findings = MOD.check_root(root)
        self.assertTrue(
            any("symlink or reparse point is forbidden" in f for f in findings),
            findings,
        )

    def test_missing_contracts_dir_fails_closed(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            findings = MOD.check_root(Path(tmp))
            self.assertTrue(
                any(
                    "contracts/deploy: missing required directory" in f
                    for f in findings
                ),
                findings,
            )

    def test_unexpected_and_midfile_bom_fail(self) -> None:
        root = self._copy_repo_bundle()
        fed_ps1 = root / "scripts" / "deploy" / "Invoke-FederalAvdDeploy.ps1"
        fed_ps1.write_bytes(MOD.UTF8_BOM + fed_ps1.read_bytes())

        mlz_psm1 = root / "scripts" / "deploy" / "MissionLzDeploy.psm1"
        mlz_raw = mlz_psm1.read_bytes()
        mlz_psm1.write_bytes(mlz_raw + MOD.UTF8_BOM)

        findings = MOD.check_root(root)
        self.assertTrue(
            any(
                "Invoke-FederalAvdDeploy.ps1: unexpected UTF-8 BOM" in f
                for f in findings
            ),
            findings,
        )
        self.assertTrue(
            any(
                "MissionLzDeploy.psm1: mid-file UTF-8 BOM detected" in f
                for f in findings
            ),
            findings,
        )


if __name__ == "__main__":
    unittest.main()
