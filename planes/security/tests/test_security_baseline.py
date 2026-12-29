#!/usr/bin/env python3
# Personal project, not for production, as is; not affiliated with the author's employer or Microsoft.
"""Offline validation tests for planes/security Azure posture baseline and schema."""

from __future__ import annotations

import json
import re
import unittest
from pathlib import Path
from typing import Any

import jsonschema

PLANE_ROOT = Path(__file__).resolve().parents[1]
SCHEMA_PATH = PLANE_ROOT / "contracts" / "azure-posture-baseline.schema.json"
BASELINE_PATH = PLANE_ROOT / "baselines" / "azure-posture-baseline.json"
DRAFT_2020_12_URI = "https://json-schema.org/draft/2020-12/schema"
EMAIL_RE = re.compile(r"\b[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}\b")
ALLOWED_DOMAINS = ("example.com", "contoso.com", "users.noreply.github.com")


def _assert_recursive_no_additional_properties(node: Any, path: str = "<root>") -> None:
    if isinstance(node, dict):
        node_type = node.get("type")
        is_obj = node_type == "object" or (isinstance(node_type, list) and "object" in node_type)
        if is_obj and node.get("additionalProperties") is not False:
            raise AssertionError(f"{path}: object schema must set additionalProperties=false")
        for key, value in node.items():
            if isinstance(value, (dict, list)):
                _assert_recursive_no_additional_properties(value, f"{path}.{key}")
    elif isinstance(node, list):
        for idx, item in enumerate(node):
            if isinstance(item, (dict, list)):
                _assert_recursive_no_additional_properties(item, f"{path}[{idx}]")


class TestAzurePostureBaseline(unittest.TestCase):
    def test_schema_is_draft_2020_12_and_strict(self) -> None:
        self.assertTrue(SCHEMA_PATH.is_file())
        schema = json.loads(SCHEMA_PATH.read_text(encoding="utf-8"))
        self.assertEqual(schema.get("$schema"), DRAFT_2020_12_URI)
        jsonschema.Draft202012Validator.check_schema(schema)
        _assert_recursive_no_additional_properties(schema)

    def test_baseline_validates_and_is_100_percent_drift_audit_only(self) -> None:
        self.assertTrue(BASELINE_PATH.is_file())
        schema = json.loads(SCHEMA_PATH.read_text(encoding="utf-8"))
        baseline = json.loads(BASELINE_PATH.read_text(encoding="utf-8"))
        jsonschema.validate(instance=baseline, schema=schema)

        self.assertEqual(baseline["mode"], "DriftAuditOnly")
        controls = baseline["controls"]
        self.assertEqual([c["controlId"] for c in controls], [f"AZURE-{i:02d}" for i in range(1, 7)])

        for ctrl in controls:
            self.assertEqual(ctrl["tier"], "DriftAuditOnly")
            for ep in ctrl["endpoints"]:
                if ep["method"] == "POST":
                    self.assertTrue(ep["readOnlyAllowListedPost"])
                    self.assertTrue(ep["path"].endswith("policyStates/latest/summarize"))

        pinned = baseline["pinnedIds"]
        self.assertEqual(pinned["mcsbInitiativeId"], "1f3afdf9-d0c9-4c3d-847f-89da613e70a8")
        self.assertEqual(pinned["fedRampHighInitiativeId"], "d5264498-16f4-418a-b659-fa7ef418175f")
        self.assertEqual(pinned["nist80053Rev5InitiativeId"], "179d1daa-458f-4e47-8086-2a68d0d6c38f")
        self.assertEqual(pinned["ownerRoleDefinitionId"], "8e3af657-a8ff-443c-a75c-2fe8c4bcb635")
        self.assertEqual(pinned["userAccessAdminRoleDefinitionId"], "18d7d88d-d35e-4fb5-a5c3-7773c20a72d9")

    def test_rejects_non_audit_tier_or_unknown_properties(self) -> None:
        schema = json.loads(SCHEMA_PATH.read_text(encoding="utf-8"))
        baseline = json.loads(BASELINE_PATH.read_text(encoding="utf-8"))

        bad_extra = dict(baseline)
        bad_extra["extra"] = True
        with self.assertRaises(jsonschema.ValidationError):
            jsonschema.validate(instance=bad_extra, schema=schema)

        bad_tier = json.loads(BASELINE_PATH.read_text(encoding="utf-8"))
        bad_tier["controls"][0]["tier"] = "TierB"
        with self.assertRaises(jsonschema.ValidationError):
            jsonschema.validate(instance=bad_tier, schema=schema)

    def test_no_disallowed_emails_or_crlf(self) -> None:
        for path in (SCHEMA_PATH, BASELINE_PATH, Path(__file__).resolve()):
            raw = path.read_bytes()
            self.assertNotIn(b"\r\n", raw, msg=f"{path} must use LF line endings")
            text = raw.decode("utf-8")
            for match in EMAIL_RE.finditer(text):
                addr = match.group(0)
                self.assertTrue(
                    any(addr.endswith("@" + d) for d in ALLOWED_DOMAINS),
                    msg=f"Disallowed email {addr} in {path}",
                )


if __name__ == "__main__":
    unittest.main()
