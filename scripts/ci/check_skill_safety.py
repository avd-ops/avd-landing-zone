#!/usr/bin/env python3
"""Read-only skill and prompt safety guard (ADR 0078 Wave 1).

Scans every file under .claude/skills/ and .github/prompts/ and fails closed if any
file contains banned mutator references or hidden/bidi characters.
Standard-library only.
"""

from __future__ import annotations

import argparse
import re
import sys
from pathlib import Path

TARGET_DIRS = (".claude/skills", ".github/prompts")

RULES: tuple[tuple[str, re.Pattern[str]], ...] = (
    ("banned-invoke", re.compile(r"\bInvoke-[A-Za-z][A-Za-z0-9_-]*", re.IGNORECASE)),
    ("banned-az-deployment", re.compile(r"\baz\s+deployment\b", re.IGNORECASE)),
    ("banned-connect-mggraph", re.compile(r"\bConnect-MgGraph\b", re.IGNORECASE)),
    (
        "banned-planes-mutator",
        re.compile(
            r"planes/[^\s`'\"\)]*(?:scripts/|\.(?:ps1|sh)\b)"
            r"|\b(?:Deploy|Remove|Install|Initialize|Reset|Set|Start|Stop|Add)-Avd[A-Za-z0-9_-]*",
            re.IGNORECASE,
        ),
    ),
)

HIDDEN_CHAR_RE = re.compile(
    "[\u200b-\u200f\u202a-\u202e\u2060-\u206f\ufe00-\ufe0f\U000e0000-\U000e01ef]"
)


def scan_file(path: Path, root: Path) -> list[str]:
    rel = path.relative_to(root).as_posix()
    findings: list[str] = []
    try:
        text = path.read_text(encoding="utf-8")
    except (OSError, UnicodeDecodeError) as exc:
        return [f"{rel}:1: read-error: {exc}"]

    if "\ufeff" in text[1:]:
        findings.append(f"{rel}:1: hidden-chars: mid-file U+FEFF BOM detected")

    for line_no, line in enumerate(text.splitlines(), start=1):
        hidden = HIDDEN_CHAR_RE.search(line)
        if hidden:
            code = f"U+{ord(hidden.group(0)):04X}"
            findings.append(f"{rel}:{line_no}: hidden-chars: forbidden character {code}")
        for rule_name, pattern in RULES:
            for match in pattern.finditer(line):
                findings.append(f"{rel}:{line_no}: {rule_name}: {match.group(0)}")
    return findings


def check_root(root: Path) -> list[str]:
    findings: list[str] = []
    for rel_dir in TARGET_DIRS:
        target = root / rel_dir
        if not target.is_dir():
            findings.append(f"{rel_dir}: missing required directory")
            continue
        files = sorted(p for p in target.rglob("*") if p.is_file())
        if not files:
            findings.append(f"{rel_dir}: directory contains no files to scan")
            continue
        for file_path in files:
            findings.extend(scan_file(file_path, root))
    return findings


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Verify .claude/skills/ and .github/prompts/ stay strictly read-only."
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

    count = sum(
        1
        for rel_dir in TARGET_DIRS
        for p in (root / rel_dir).rglob("*")
        if p.is_file()
    )
    print(f"PASS check_skill_safety: scanned {count} files across {', '.join(TARGET_DIRS)}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
