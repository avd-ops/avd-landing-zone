#!/usr/bin/env python3
"""Fail-closed verifier for vendored deploy contracts and migrated CLI harnesses.

Verifies contracts/deploy/baseline.lock.json, paired *.lock.json integrity,
LF-only UTF-8 encoding, absence of symlinks/reparse points, and harness parity.
Standard-library only.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import stat
import sys
from pathlib import Path
from typing import Any

SHA256_HEX_RE = re.compile(r"\A[0-9a-f]{64}\Z")
SHA40_HEX_RE = re.compile(r"\A[0-9a-f]{40}\Z")
UTF8_BOM = b"\xef\xbb\xbf"
REPARSE_ATTR = getattr(stat, "FILE_ATTRIBUTE_REPARSE_POINT", 0x400)

PRICING_LOCKS: dict[str, str] = {
    "deploy-contract.lock.json": "deploy-contract.json",
    "retail-prices.lock.json": "retail-prices.snapshot.json",
    "missionlz-contract.lock.json": "missionlz-contract.json",
    "missionlz-retail-prices.lock.json": "missionlz-retail-prices.snapshot.json",
    "retail-catalog.lock.json": "retail-catalog.snapshot.json",
}

SCHEMA_LOCKS: dict[str, str] = {
    "caf-binding.lock.json": "caf-binding.schema.json",
    "federalavd-handoff.lock.json": "federalavd-handoff.schema.json",
}

BOM_ALLOWED_HARNESSES = frozenset({"scripts/deploy/MissionLzDeploy.psm1"})
VALID_PARITY_MODES = frozenset({"byte-identical", "path-resolution-fallback"})


def _is_reparse_or_symlink(path: Path) -> bool:
    if path.is_symlink():
        return True
    try:
        st = os.lstat(path)
    except OSError:
        return False
    attrs = getattr(st, "st_file_attributes", 0)
    return bool(attrs & REPARSE_ATTR)


def _is_positive_int(value: Any) -> bool:
    return isinstance(value, int) and not isinstance(value, bool) and value > 0


def _read_lf_bytes(
    path: Path, rel: str, *, allow_offset0_bom: bool = False
) -> tuple[bytes | None, list[str]]:
    errors: list[str] = []
    if _is_reparse_or_symlink(path):
        return None, [f"{rel}: symlink or reparse point is forbidden"]
    if not path.is_file():
        return None, [f"{rel}: missing regular file"]
    try:
        raw = path.read_bytes()
    except OSError as exc:
        return None, [f"{rel}: read error: {exc}"]

    if b"\r" in raw:
        errors.append(f"{rel}: contains CR (0x0D) bytes; LF-only UTF-8 required")

    if raw.startswith(UTF8_BOM):
        if not allow_offset0_bom:
            errors.append(f"{rel}: unexpected UTF-8 BOM at offset 0")
        if UTF8_BOM in raw[len(UTF8_BOM) :]:
            errors.append(f"{rel}: mid-file UTF-8 BOM detected")
    elif UTF8_BOM in raw:
        errors.append(f"{rel}: mid-file UTF-8 BOM detected")

    return raw, errors


def _load_json_bytes(raw: bytes, rel: str) -> tuple[Any, list[str]]:
    try:
        text = raw.decode("utf-8")
        return json.loads(text), []
    except (UnicodeDecodeError, json.JSONDecodeError) as exc:
        return None, [f"{rel}: invalid UTF-8 JSON: {exc}"]


def check_root(root: Path) -> list[str]:
    findings: list[str] = []

    contracts_parent = root / "contracts"
    if contracts_parent.exists() and _is_reparse_or_symlink(contracts_parent):
        findings.append("contracts: symlink or reparse point is forbidden")
        return findings

    deploy_dir = contracts_parent / "deploy"
    if not deploy_dir.exists():
        findings.append("contracts/deploy: missing required directory")
        return findings
    if _is_reparse_or_symlink(deploy_dir):
        findings.append("contracts/deploy: symlink or reparse point is forbidden")
        return findings
    if not deploy_dir.is_dir():
        findings.append("contracts/deploy: expected a directory")
        return findings

    baseline_path = deploy_dir / "baseline.lock.json"
    baseline_raw, err = _read_lf_bytes(
        baseline_path, "contracts/deploy/baseline.lock.json"
    )
    findings.extend(err)
    if baseline_raw is None:
        return findings

    baseline, jerr = _load_json_bytes(
        baseline_raw, "contracts/deploy/baseline.lock.json"
    )
    findings.extend(jerr)
    if not isinstance(baseline, dict):
        findings.append(
            "contracts/deploy/baseline.lock.json: top-level JSON object required"
        )
        return findings

    if baseline.get("schema") != "avd-deploy-baseline-lock/v1":
        findings.append(
            "contracts/deploy/baseline.lock.json: schema must be 'avd-deploy-baseline-lock/v1'"
        )
    if baseline.get("sourceRepo") != "avd-ops/avd-ops":
        findings.append(
            "contracts/deploy/baseline.lock.json: sourceRepo must be 'avd-ops/avd-ops'"
        )
    source_commit = baseline.get("sourceCommit")
    if not isinstance(source_commit, str) or not SHA40_HEX_RE.match(source_commit):
        findings.append(
            "contracts/deploy/baseline.lock.json: sourceCommit must be 40-char lowercase hex"
        )

    contracts_map = baseline.get("contracts")
    harnesses_map = baseline.get("harnesses")
    if not isinstance(contracts_map, dict) or not contracts_map:
        findings.append(
            "contracts/deploy/baseline.lock.json: contracts must be a non-empty object"
        )
        return findings
    if not isinstance(harnesses_map, dict) or not harnesses_map:
        findings.append(
            "contracts/deploy/baseline.lock.json: harnesses must be a non-empty object"
        )
        return findings

    actual_names: set[str] = set()
    for entry in sorted(deploy_dir.iterdir(), key=lambda p: p.name):
        rel = f"contracts/deploy/{entry.name}"
        if _is_reparse_or_symlink(entry):
            findings.append(f"{rel}: symlink or reparse point is forbidden")
            continue
        if entry.is_dir():
            findings.append(f"{rel}: unexpected subdirectory in flat contracts/deploy")
            continue
        actual_names.add(entry.name)

    expected_names = set(contracts_map.keys()) | {"baseline.lock.json"}
    for extra in sorted(actual_names - expected_names):
        findings.append(
            f"contracts/deploy/{extra}: unexpected file not listed in baseline.lock.json"
        )

    actual_contract_hashes: dict[str, tuple[str, int]] = {}
    actual_contract_bytes: dict[str, bytes] = {}

    for filename, meta in sorted(contracts_map.items()):
        rel = f"contracts/deploy/{filename}"
        if (
            "/" in filename
            or "\\" in filename
            or filename in {"", ".", ".."}
            or filename == "baseline.lock.json"
        ):
            findings.append(
                f"contracts/deploy/baseline.lock.json: invalid contract key '{filename}'"
            )
            continue
        if not isinstance(meta, dict):
            findings.append(f"{rel}: metadata in baseline.lock.json must be an object")
            continue
        expected_sha = meta.get("sha256")
        expected_bytes = meta.get("bytes")
        source_path = meta.get("sourcePath")
        if not isinstance(source_path, str) or not source_path:
            findings.append(f"{rel}: missing sourcePath in baseline.lock.json")
        if not isinstance(expected_sha, str) or not SHA256_HEX_RE.match(expected_sha):
            findings.append(f"{rel}: invalid sha256 in baseline.lock.json")
            continue
        if not _is_positive_int(expected_bytes):
            findings.append(f"{rel}: invalid bytes in baseline.lock.json")
            continue

        raw, rerr = _read_lf_bytes(deploy_dir / filename, rel)
        findings.extend(rerr)
        if raw is None:
            continue

        actual_len = len(raw)
        actual_sha = hashlib.sha256(raw).hexdigest()
        actual_contract_hashes[filename] = (actual_sha, actual_len)
        actual_contract_bytes[filename] = raw

        if actual_len != expected_bytes:
            findings.append(
                f"{rel}: byte count mismatch (actual={actual_len} baseline={expected_bytes})"
            )
        if actual_sha != expected_sha:
            findings.append(
                f"{rel}: sha256 mismatch (actual={actual_sha} baseline={expected_sha})"
            )

    for lock_name, target_name in sorted(PRICING_LOCKS.items()):
        lock_rel = f"contracts/deploy/{lock_name}"
        if lock_name not in actual_contract_bytes:
            findings.append(f"{lock_rel}: missing required pricing lockfile")
            continue
        if target_name not in actual_contract_hashes:
            findings.append(
                f"contracts/deploy/{target_name}: missing target for {lock_name}"
            )
            continue
        lock_doc, lerr = _load_json_bytes(actual_contract_bytes[lock_name], lock_rel)
        findings.extend(lerr)
        if not isinstance(lock_doc, dict):
            findings.append(f"{lock_rel}: expected JSON object")
            continue
        if lock_doc.get("schema") != "avd-pricing-catalog-lock/v1":
            findings.append(f"{lock_rel}: schema must be 'avd-pricing-catalog-lock/v1'")
        actual_sha, actual_len = actual_contract_hashes[target_name]
        if lock_doc.get("rawLfSha256") != f"sha256:{actual_sha}":
            findings.append(
                f"{lock_rel}: rawLfSha256 mismatch for {target_name} "
                f"(actual=sha256:{actual_sha} lock={lock_doc.get('rawLfSha256')})"
            )
        if (
            not _is_positive_int(lock_doc.get("bytes"))
            or lock_doc.get("bytes") != actual_len
        ):
            findings.append(
                f"{lock_rel}: bytes mismatch for {target_name} "
                f"(actual={actual_len} lock={lock_doc.get('bytes')})"
            )

    for lock_name, target_name in sorted(SCHEMA_LOCKS.items()):
        lock_rel = f"contracts/deploy/{lock_name}"
        if lock_name not in actual_contract_bytes:
            findings.append(f"{lock_rel}: missing required schema lockfile")
            continue
        if target_name not in actual_contract_hashes:
            findings.append(
                f"contracts/deploy/{target_name}: missing target for {lock_name}"
            )
            continue
        lock_doc, lerr = _load_json_bytes(actual_contract_bytes[lock_name], lock_rel)
        findings.extend(lerr)
        if not isinstance(lock_doc, dict):
            findings.append(f"{lock_rel}: expected JSON object")
            continue
        actual_sha, _ = actual_contract_hashes[target_name]
        if lock_doc.get("sha256") != actual_sha:
            findings.append(
                f"{lock_rel}: sha256 mismatch for {target_name} "
                f"(actual={actual_sha} lock={lock_doc.get('sha256')})"
            )

    scripts_dir = root / "scripts"
    deploy_scripts_dir = scripts_dir / "deploy"
    for d_rel, d_path in (
        ("scripts", scripts_dir),
        ("scripts/deploy", deploy_scripts_dir),
    ):
        if d_path.exists() and _is_reparse_or_symlink(d_path):
            findings.append(f"{d_rel}: symlink or reparse point is forbidden")

    for rel_path, meta in sorted(harnesses_map.items()):
        if not rel_path.startswith("scripts/deploy/") or ".." in Path(rel_path).parts:
            findings.append(
                f"contracts/deploy/baseline.lock.json: invalid harness key '{rel_path}'"
            )
            continue
        if not isinstance(meta, dict):
            findings.append(
                f"{rel_path}: metadata in baseline.lock.json must be an object"
            )
            continue

        parity_mode = meta.get("parityMode")
        source_sha = meta.get("sourceSha256")
        migrated_sha = meta.get("migratedSha256")
        source_path = meta.get("sourcePath")
        if not isinstance(source_path, str) or not source_path:
            findings.append(f"{rel_path}: missing sourcePath in baseline.lock.json")
        if parity_mode not in VALID_PARITY_MODES:
            findings.append(f"{rel_path}: invalid parityMode '{parity_mode}'")
        if not isinstance(source_sha, str) or not SHA256_HEX_RE.match(source_sha):
            findings.append(f"{rel_path}: invalid sourceSha256 in baseline.lock.json")
            continue
        if not isinstance(migrated_sha, str) or not SHA256_HEX_RE.match(migrated_sha):
            findings.append(f"{rel_path}: invalid migratedSha256 in baseline.lock.json")
            continue
        if parity_mode == "byte-identical" and source_sha != migrated_sha:
            findings.append(
                f"{rel_path}: parityMode is 'byte-identical' but sourceSha256 != migratedSha256"
            )

        allow_bom = rel_path in BOM_ALLOWED_HARNESSES
        raw, rerr = _read_lf_bytes(
            root / rel_path, rel_path, allow_offset0_bom=allow_bom
        )
        findings.extend(rerr)
        if raw is None:
            continue

        actual_sha = hashlib.sha256(raw).hexdigest()
        if actual_sha != migrated_sha:
            findings.append(
                f"{rel_path}: sha256 mismatch (actual={actual_sha} migratedSha256={migrated_sha})"
            )

    return findings


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Verify vendored contracts/deploy/ files and scripts/deploy/ harnesses against baseline.lock.json."
    )
    parser.add_argument(
        "--root",
        type=Path,
        default=Path(__file__).resolve().parents[2],
        help="Repository root directory (default: two levels above this script).",
    )
    args = parser.parse_args(argv)
    root = args.root.resolve()

    findings = check_root(root)
    if findings:
        for item in findings:
            print(f"FAIL {item}", file=sys.stderr)
        return 1

    baseline = json.loads(
        (root / "contracts/deploy/baseline.lock.json").read_text(encoding="utf-8")
    )
    print(
        "PASS check_deploy_contracts: verified "
        f"{len(baseline['contracts'])} contracts and {len(baseline['harnesses'])} harnesses"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
