"""Unit tests for repo-local tenant hardening report and snapshot schemas."""

from __future__ import annotations

import json
import unittest
from pathlib import Path

from jsonschema import Draft202012Validator, ValidationError

REPO_ROOT = Path(__file__).resolve().parents[3]
REPORT_SCHEMA_PATH = REPO_ROOT / "contracts" / "schemas" / "tenant-hardening-report.schema.json"
SNAPSHOT_SCHEMA_PATH = REPO_ROOT / "contracts" / "schemas" / "tenant-hardening-snapshot.schema.json"

ALL_STATUSES = [
    "Compliant",
    "Stronger",
    "Drift",
    "Remediated",
    "Planned",
    "Incomparable",
    "NotApplicable",
    "BlockedPermission",
    "BlockedDependency",
    "BlockedPrerequisite",
    "ManualPortalOnly",
    "Skipped",
    "Exempt",
    "Unknown",
    "Failed",
]


def load_json(path: Path) -> dict:
    return json.loads(path.read_text(encoding="utf-8"))


def assert_additional_properties_false_recursive(node: object, path: str = "$") -> list[str]:
    """Return paths of structured object schemas missing additionalProperties: false."""
    missing: list[str] = []
    if isinstance(node, dict):
        if "properties" in node and node.get("additionalProperties") is not False:
            missing.append(path)
        for key, value in node.items():
            missing.extend(assert_additional_properties_false_recursive(value, f"{path}.{key}"))
    elif isinstance(node, list):
        for idx, item in enumerate(node):
            missing.extend(assert_additional_properties_false_recursive(item, f"{path}[{idx}]"))
    return missing


def sample_report() -> dict:
    return {
        "schema": "avd-ops-tenant-hardening-report/v1",
        "generatedUtc": "2026-12-29T17:30:00Z",
        "executionId": "exec-20261229-0001",
        "mode": "audit",
        "cloud": "commercial",
        "posture": "standard",
        "redacted": True,
        "tenant": {
            "tenantId": "<id-1>",
            "subscriptionId": "<id-2>",
            "operatorOid": "<id-3>",
        },
        "capabilities": {
            "entraP1": True,
            "entraP2": False,
            "intune": True,
            "win365": "Unknown",
            "mdoP1": True,
            "mdoP2": False,
            "m365AppsDesktop": True,
            "sharePoint": True,
            "teams": True,
            "auditPremium": False,
            "skuProbeStatus": "Succeeded",
            "warnings": [],
        },
        "summary": {
            "total": 2,
            "byStatus": {
                "Compliant": 1,
                "Unknown": 1,
            },
        },
        "controls": [
            {
                "controlId": "ENTRA-01",
                "domain": "entra",
                "title": "Restrict non-admin app registrations",
                "status": "Compliant",
                "tier": "TierB",
                "apiVersion": "v1.0",
                "requiredScopes": ["Policy.Read.All"],
                "details": "allowedToCreateApps is false.",
                "findings": [],
                "remediation": None,
                "manualSteps": [],
            },
            {
                "controlId": "INTUNE-06",
                "domain": "intune",
                "title": "Windows 365 provisioning and user settings",
                "status": "Unknown",
                "tier": "TierB",
                "apiVersion": "v1.0",
                "requiredScopes": ["CloudPC.ReadWrite.All"],
                "details": "Cloud PC license capability could not be determined.",
                "findings": ["SKU probe returned indeterminate result."],
                "remediation": "Re-run with CloudPC.Read.All or -IncludeWin365.",
                "manualSteps": [],
            },
        ],
    }


def sample_snapshot() -> dict:
    return {
        "schema": "avd-ops-tenant-hardening-snapshot/v1",
        "executionId": "exec-20261229-0001",
        "createdUtc": "2026-12-29T17:30:00Z",
        "createdByOid": "<id-3>",
        "tenantId": "<id-1>",
        "cloud": "usgov",
        "subscriptionId": None,
        "posture": "itar-cui",
        "resources": [
            {
                "controlId": "ENTRA-01",
                "plane": "entra",
                "resourceType": "authorizationPolicy",
                "resourceId": "authorizationPolicy",
                "endpoint": "/v1.0/policies/authorizationPolicy",
                "apiVersion": "v1.0",
                "state": {"defaultUserRolePermissions": {"allowedToCreateApps": True}},
                "parameterBag": None,
                "prioritySnapshot": [
                    {"id": "cfg-1", "displayName": "Default", "priority": 0}
                ],
                "assignmentsSnapshot": [],
            }
        ],
    }


def sample_journal_entry() -> dict:
    return {
        "schema": "avd-ops-tenant-hardening-journal-entry/v1",
        "executionId": "exec-20261229-0001",
        "controlId": "ENTRA-01",
        "operationId": "op-001",
        "plane": "entra",
        "resourceId": "authorizationPolicy",
        "action": "PATCH",
        "beforeHash": "a" * 64,
        "observedAfterHash": "b" * 64,
        "createdResourceId": None,
        "status": "succeeded",
        "timestampUtc": "2026-12-29T17:31:00Z",
        "reversibility": "reversible",
    }


def sample_receipt() -> dict:
    return {
        "schema": "avd-ops-tenant-hardening-receipt/v1",
        "executionId": "exec-20261229-0001",
        "completedUtc": "2026-12-29T17:35:00Z",
        "tenantId": "<id-1>",
        "cloud": "commercial",
        "snapshotSha256": "c" * 64,
        "journalSha256": "d" * 64,
        "createdResources": [
            {
                "controlId": "ENTRA-13",
                "plane": "entra",
                "resourceType": "conditionalAccessPolicy",
                "id": "policy-1",
                "displayName": "[avd-ops-hardening] Block legacy authentication",
                "stamp": "[avd-ops-hardening]",
            }
        ],
        "summary": {"succeeded": 1, "failed": 0, "skipped": 0},
    }


class TenantHardeningSchemaTests(unittest.TestCase):
    def test_schemas_are_valid_draft_2020_12_with_additional_properties_false(self) -> None:
        for path in (REPORT_SCHEMA_PATH, SNAPSHOT_SCHEMA_PATH):
            schema = load_json(path)
            self.assertEqual(schema.get("$schema"), "https://json-schema.org/draft/2020-12/schema")
            Draft202012Validator.check_schema(schema)
            missing = assert_additional_properties_false_recursive(schema)
            self.assertEqual(missing, [], f"{path.name} missing additionalProperties: false at {missing}")

    def test_report_schema_accepts_all_statuses_and_unknown_capabilities(self) -> None:
        validator = Draft202012Validator(load_json(REPORT_SCHEMA_PATH))
        for status in ALL_STATUSES:
            payload = sample_report()
            payload["controls"][0]["status"] = status
            validator.validate(payload)

        unknown_caps = sample_report()
        for cap_key in (
            "entraP1",
            "entraP2",
            "intune",
            "win365",
            "mdoP1",
            "mdoP2",
            "m365AppsDesktop",
            "sharePoint",
            "teams",
            "auditPremium",
        ):
            unknown_caps["capabilities"][cap_key] = "Unknown"
        validator.validate(unknown_caps)

    def test_report_schema_rejects_unknown_properties_and_invalid_statuses(self) -> None:
        validator = Draft202012Validator(load_json(REPORT_SCHEMA_PATH))

        bad_top = sample_report()
        bad_top["unexpected"] = True
        with self.assertRaises(ValidationError):
            validator.validate(bad_top)

        bad_status = sample_report()
        bad_status["controls"][0]["status"] = "BogusStatus"
        with self.assertRaises(ValidationError):
            validator.validate(bad_status)

        bad_cap = sample_report()
        bad_cap["capabilities"]["entraP1"] = "Maybe"
        with self.assertRaises(ValidationError):
            validator.validate(bad_cap)

        bad_summary = sample_report()
        bad_summary["summary"]["byStatus"]["BogusStatus"] = 1
        with self.assertRaises(ValidationError):
            validator.validate(bad_summary)

    def test_snapshot_schema_accepts_all_three_variants_and_nullable_fields(self) -> None:
        validator = Draft202012Validator(load_json(SNAPSHOT_SCHEMA_PATH))
        validator.validate(sample_snapshot())

        entry = sample_journal_entry()
        validator.validate(entry)

        entry_nulls = sample_journal_entry()
        entry_nulls["beforeHash"] = None
        entry_nulls["observedAfterHash"] = None
        entry_nulls["createdResourceId"] = "created-id-1"
        entry_nulls["reversibility"] = "created"
        validator.validate(entry_nulls)

        validator.validate(sample_receipt())

    def test_snapshot_schema_rejects_unknown_properties_and_invalid_variants(self) -> None:
        validator = Draft202012Validator(load_json(SNAPSHOT_SCHEMA_PATH))

        bad_snapshot = sample_snapshot()
        bad_snapshot["extraField"] = "nope"
        with self.assertRaises(ValidationError):
            validator.validate(bad_snapshot)

        bad_entry = sample_journal_entry()
        bad_entry["observedAfterHash"] = 123
        with self.assertRaises(ValidationError):
            validator.validate(bad_entry)

        bad_entry_status = sample_journal_entry()
        bad_entry_status["status"] = "completed"
        with self.assertRaises(ValidationError):
            validator.validate(bad_entry_status)

        bad_receipt = sample_receipt()
        bad_receipt["createdResources"][0]["unexpected"] = 1
        with self.assertRaises(ValidationError):
            validator.validate(bad_receipt)


if __name__ == "__main__":
    unittest.main()
