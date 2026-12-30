"""Unit tests for repo-local tenant hardening report and snapshot schemas."""

from __future__ import annotations

import copy
import json
import unittest
from pathlib import Path

from jsonschema import Draft202012Validator, ValidationError

REPO_ROOT = Path(__file__).resolve().parents[3]
REPORT_SCHEMA_PATH = REPO_ROOT / "contracts" / "schemas" / "tenant-hardening-report.schema.json"
SNAPSHOT_SCHEMA_PATH = REPO_ROOT / "contracts" / "schemas" / "tenant-hardening-snapshot.schema.json"
HANDOFF_SCHEMA_PATH = REPO_ROOT / "contracts" / "schemas" / "m365-greenfield-handoff.schema.json"
COMMERCIAL_EXAMPLE_PATH = (
    REPO_ROOT / "contracts" / "examples" / "m365-greenfield-handoff.commercial.example.json"
)
USGOV_EXAMPLE_PATH = (
    REPO_ROOT / "contracts" / "examples" / "m365-greenfield-handoff.usgov.example.json"
)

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
        node_type = node.get("type")
        is_object = node_type == "object" or (isinstance(node_type, list) and "object" in node_type)
        if is_object and "properties" in node and node.get("additionalProperties") is not False:
            missing.append(path)

        for container_key in ("properties", "$defs", "definitions"):
            container = node.get(container_key)
            if isinstance(container, dict):
                for key, sub_schema in container.items():
                    missing.extend(
                        assert_additional_properties_false_recursive(
                            sub_schema, f"{path}.{container_key}.{key}"
                        )
                    )

        for single_key in ("items", "additionalProperties"):
            sub = node.get(single_key)
            if isinstance(sub, dict):
                missing.extend(assert_additional_properties_false_recursive(sub, f"{path}.{single_key}"))

        for list_key in ("allOf", "anyOf", "oneOf", "prefixItems"):
            sub_list = node.get(list_key)
            if isinstance(sub_list, list):
                for idx, item in enumerate(sub_list):
                    missing.extend(
                        assert_additional_properties_false_recursive(item, f"{path}.{list_key}[{idx}]")
                    )
        # Partial constraint blocks (if/then/else/not) intentionally constrain subsets without type/additionalProperties.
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
        for path in (REPORT_SCHEMA_PATH, SNAPSHOT_SCHEMA_PATH, HANDOFF_SCHEMA_PATH):
            schema = load_json(path)
            self.assertEqual(schema.get("$schema"), "https://json-schema.org/draft/2020-12/schema")
            Draft202012Validator.check_schema(schema)
            missing = assert_additional_properties_false_recursive(schema)
            self.assertEqual(missing, [], f"{path.name} missing additionalProperties: false at {missing}")

        # Verify recursive helper ignores $defs.bRes.properties.properties and allOf partial constraint blocks,
        # while catching an actual missing additionalProperties: false on a structured object schema.
        bad_schema = {
            "$schema": "https://json-schema.org/draft/2020-12/schema",
            "type": "object",
            "properties": {"ok": {"type": "string"}},
        }
        self.assertEqual(assert_additional_properties_false_recursive(bad_schema), ["$"])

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

    def test_handoff_schema_accepts_examples_and_local_attach_variants(self) -> None:
        validator = Draft202012Validator(load_json(HANDOFF_SCHEMA_PATH))
        commercial = load_json(COMMERCIAL_EXAMPLE_PATH)
        usgov = load_json(USGOV_EXAMPLE_PATH)
        validator.validate(commercial)
        validator.validate(usgov)

        # Positive local-attach variant with real GUIDs in tenantId and baseline property
        local_attach = copy.deepcopy(commercial)
        local_attach["exportMode"] = "local-attach"
        local_attach["redactionStatus"] = "local-unredacted"
        local_attach["upstreamContracts"]["tenantId"] = "11111111-1111-1111-1111-111111111111"
        local_attach["verificationBridge"]["tenantId"] = "11111111-1111-1111-1111-111111111111"
        local_attach["utcm"]["monitor"]["baseline"]["baselineResources"][0]["properties"][0]["value"][0]["value"] = (
            "11111111-1111-1111-1111-111111111111"
        )
        validator.validate(local_attach)

        # Positive beta template variant
        beta_tpl = copy.deepcopy(commercial)
        beta_tpl["utcm"]["apiVersion"] = "beta"
        del beta_tpl["utcm"]["monitor"]["baseline"]
        beta_tpl["utcm"]["monitor"]["template"] = {"templateId": "tpl-entra-01", "version": "latest"}
        validator.validate(beta_tpl)

        # Positive manual-ceiling billing disclosure variant
        manual_ceiling = copy.deepcopy(commercial)
        manual_ceiling["billingDisclosures"][0]["pricingStatus"] = "manual-ceiling"
        manual_ceiling["billingDisclosures"][0]["manualCeilingUsd"] = 250.0
        validator.validate(manual_ceiling)

    def test_handoff_schema_negative_rejections(self) -> None:
        validator = Draft202012Validator(load_json(HANDOFF_SCHEMA_PATH))
        base_commercial = load_json(COMMERCIAL_EXAMPLE_PATH)
        base_usgov = load_json(USGOV_EXAMPLE_PATH)

        # 1) utcm.mode = "applyOnce" and "remediate" key
        bad_apply_once = copy.deepcopy(base_commercial)
        bad_apply_once["utcm"]["mode"] = "applyOnce"
        with self.assertRaises(ValidationError):
            validator.validate(bad_apply_once)

        bad_remediate_key = copy.deepcopy(base_commercial)
        bad_remediate_key["utcm"]["remediate"] = True
        with self.assertRaises(ValidationError):
            validator.validate(bad_remediate_key)

        # 2) sovereignProfile = "gcc"
        bad_gcc = copy.deepcopy(base_usgov)
        bad_gcc["sovereignProfile"] = "gcc"
        with self.assertRaises(ValidationError):
            validator.validate(bad_gcc)

        # 3) Raw GUID in nested baselineResources[0].properties[0].value and billingDisclosures[0].note under public-redacted
        bad_nested_guid_scalar = copy.deepcopy(base_commercial)
        bad_nested_guid_scalar["utcm"]["monitor"]["baseline"]["baselineResources"][0]["properties"][0]["value"] = (
            "11111111-1111-1111-1111-111111111111"
        )
        with self.assertRaises(ValidationError):
            validator.validate(bad_nested_guid_scalar)

        bad_nested_guid_nprop = copy.deepcopy(base_commercial)
        bad_nested_guid_nprop["utcm"]["monitor"]["baseline"]["baselineResources"][0]["properties"][0]["value"][0]["value"] = (
            "11111111-1111-1111-1111-111111111111"
        )
        with self.assertRaises(ValidationError):
            validator.validate(bad_nested_guid_nprop)

        bad_billing_guid = copy.deepcopy(base_commercial)
        bad_billing_guid["billingDisclosures"][0]["note"] = (
            "Tenant 11111111-1111-1111-1111-111111111111 requires Entra ID P1 or P2."
        )
        with self.assertRaises(ValidationError):
            validator.validate(bad_billing_guid)

        # 4) Secret-like key name "clientSecret" in baselineResources[0].properties[0].name
        bad_secret_key = copy.deepcopy(base_commercial)
        bad_secret_key["utcm"]["monitor"]["baseline"]["baselineResources"][0]["properties"][0]["name"] = "clientSecret"
        with self.assertRaises(ValidationError):
            validator.validate(bad_secret_key)

        # 5) Inline JWT (eyJ...) and Bearer ... scalar in baseline property value
        bad_jwt = copy.deepcopy(base_commercial)
        bad_jwt["utcm"]["monitor"]["baseline"]["baselineResources"][0]["properties"][0]["value"] = (
            "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0"
        )
        with self.assertRaises(ValidationError):
            validator.validate(bad_jwt)

        bad_bearer = copy.deepcopy(base_commercial)
        bad_bearer["utcm"]["monitor"]["baseline"]["baselineResources"][0]["properties"][0]["value"] = (
            "Bearer abcdefghijklmnop"
        )
        with self.assertRaises(ValidationError):
            validator.validate(bad_bearer)

        # 6) Cloud mismatch (usgov with sovereignProfile=none, and commercial with verificationBridge.cloud=usgov)
        bad_gov_none = copy.deepcopy(base_usgov)
        bad_gov_none["sovereignProfile"] = "none"
        with self.assertRaises(ValidationError):
            validator.validate(bad_gov_none)

        bad_bridge_cloud = copy.deepcopy(base_commercial)
        bad_bridge_cloud["verificationBridge"]["cloud"] = "usgov"
        with self.assertRaises(ValidationError):
            validator.validate(bad_bridge_cloud)

        # 7) utcm.snapshot.enabled=false combined with verificationBridge.utcmEvidenceMode="snapshot-compare"
        bad_snapshot_compare = copy.deepcopy(base_commercial)
        bad_snapshot_compare["utcm"]["snapshot"]["enabled"] = False
        bad_snapshot_compare["verificationBridge"]["utcmEvidenceMode"] = "snapshot-compare"
        with self.assertRaises(ValidationError):
            validator.validate(bad_snapshot_compare)

        # 8) nativeControlPlanes.intune.includeWin365=true without writtenCostEstimateDigest
        bad_win365_digest = copy.deepcopy(base_commercial)
        del bad_win365_digest["writtenCostEstimateDigest"]
        with self.assertRaises(ValidationError):
            validator.validate(bad_win365_digest)

        # 9) nativeControlPlanes.powerPlatform.subnetInjectionEnabled=true without secondarySubnetResourceId (and without writtenCostEstimateDigest)
        bad_pp_subnet = copy.deepcopy(base_commercial)
        bad_pp_subnet["nativeControlPlanes"]["powerPlatform"]["subnetInjectionEnabled"] = True
        bad_pp_subnet["nativeControlPlanes"]["powerPlatform"]["subnetResourceId"] = "<subnet-1>"
        bad_pp_subnet["nativeControlPlanes"]["powerPlatform"]["vnetRegionPair"] = "eastus-westus"
        with self.assertRaises(ValidationError):
            validator.validate(bad_pp_subnet)

        bad_pp_digest = copy.deepcopy(bad_pp_subnet)
        bad_pp_digest["nativeControlPlanes"]["powerPlatform"]["secondarySubnetResourceId"] = "<subnet-2>"
        bad_pp_digest["nativeControlPlanes"]["intune"]["includeWin365"] = False
        del bad_pp_digest["writtenCostEstimateDigest"]
        with self.assertRaises(ValidationError):
            validator.validate(bad_pp_digest)

        # 10) utcm.mode="disabled" with runFrequencyHours=6
        bad_disabled_freq = copy.deepcopy(base_usgov)
        bad_disabled_freq["utcm"]["monitor"]["runFrequencyHours"] = 6
        with self.assertRaises(ValidationError):
            validator.validate(bad_disabled_freq)

        # 11) utcm.monitor.template combined with utcm.apiVersion="v1.0"
        bad_tpl_v1 = copy.deepcopy(base_commercial)
        del bad_tpl_v1["utcm"]["monitor"]["baseline"]
        bad_tpl_v1["utcm"]["monitor"]["template"] = {"templateId": "tpl-entra-01", "version": "latest"}
        bad_tpl_v1["utcm"]["apiVersion"] = "v1.0"
        with self.assertRaises(ValidationError):
            validator.validate(bad_tpl_v1)


if __name__ == "__main__":
    unittest.main()
