"""Unit tests for scripts/ci/check_skill_safety.py (ADR 0078 Wave 1)."""

from __future__ import annotations

import importlib.util
import sys
import tempfile
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[3]
SCRIPT_PATH = REPO_ROOT / "scripts" / "ci" / "check_skill_safety.py"

SPEC = importlib.util.spec_from_file_location("check_skill_safety", SCRIPT_PATH)
assert SPEC is not None and SPEC.loader is not None
MOD = importlib.util.module_from_spec(SPEC)
sys.modules[SPEC.name] = MOD
SPEC.loader.exec_module(MOD)


class SkillSafetyTests(unittest.TestCase):
    def _make_repo(self, skill_text: str, prompt_text: str = "Read-only prompt.\n") -> Path:
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        root = Path(tmp.name)
        skill = root / ".claude" / "skills" / "sample" / "SKILL.md"
        prompt = root / ".github" / "prompts" / "sample.prompt.md"
        skill.parent.mkdir(parents=True, exist_ok=True)
        prompt.parent.mkdir(parents=True, exist_ok=True)
        skill.write_text(skill_text, encoding="utf-8")
        prompt.write_text(prompt_text, encoding="utf-8")
        return root

    def test_real_repo_passes(self) -> None:
        self.assertEqual(MOD.check_root(REPO_ROOT), [])

    def test_clean_fixture_passes(self) -> None:
        root = self._make_repo("# Safe\nEmit inert JSON only.\n")
        self.assertEqual(MOD.check_root(root), [])

    def test_rejects_invoke_federal_avd_deploy(self) -> None:
        root = self._make_repo("Run " + "Invoke" + "-FederalAvdDeploy.ps1 now.\n")
        findings = MOD.check_root(root)
        self.assertTrue(any("banned-invoke" in f for f in findings), findings)

    def test_rejects_invoke_mggraph_request(self) -> None:
        root = self._make_repo("Call " + "Invoke" + "-MgGraphRequest -Uri /me\n")
        findings = MOD.check_root(root)
        self.assertTrue(any("banned-invoke" in f for f in findings), findings)

    def test_rejects_az_deployment(self) -> None:
        root = self._make_repo("Execute az  " + "deployment sub create\n")
        findings = MOD.check_root(root)
        self.assertTrue(any("banned-az-deployment" in f for f in findings), findings)

    def test_rejects_connect_mggraph(self) -> None:
        root = self._make_repo("Authenticate with " + "Connect" + "-MgGraph\n")
        findings = MOD.check_root(root)
        self.assertTrue(any("banned-connect-mggraph" in f for f in findings), findings)

    def test_rejects_planes_intune_script(self) -> None:
        root = self._make_repo("Run planes/intune/scripts/" + "Deploy" + "-AvdIntune.ps1\n")
        findings = MOD.check_root(root)
        self.assertTrue(any("banned-planes-mutator" in f for f in findings), findings)

    def test_rejects_planes_security_script(self) -> None:
        root = self._make_repo("Call planes/security/scripts/" + "Remove" + "-AvdSecurityTier.ps1\n")
        findings = MOD.check_root(root)
        self.assertTrue(any("banned-planes-mutator" in f for f in findings), findings)

    def test_rejects_deploy_avd_verb(self) -> None:
        root = self._make_repo("Run " + "Deploy" + "-AvdEntra.ps1 directly.\n")
        findings = MOD.check_root(root)
        self.assertTrue(any("banned-planes-mutator" in f for f in findings), findings)

    def test_rejects_hidden_bidi_char(self) -> None:
        root = self._make_repo("Safe text\u202ehidden\n")
        findings = MOD.check_root(root)
        self.assertTrue(any("hidden-chars" in f for f in findings), findings)

    def test_fails_closed_on_missing_or_empty_dirs(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            findings = MOD.check_root(root)
            self.assertEqual(len(findings), 2)
            (root / ".claude" / "skills").mkdir(parents=True)
            (root / ".github" / "prompts").mkdir(parents=True)
            findings_empty = MOD.check_root(root)
            self.assertEqual(len(findings_empty), 2)


if __name__ == "__main__":
    unittest.main()
