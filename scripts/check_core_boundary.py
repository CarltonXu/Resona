#!/usr/bin/env python3
"""Verify Foundation-only boundary for every Core Swift file listed in run_core_tests.sh."""
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
runner = (ROOT / "scripts/run_core_tests.sh").read_text()

rel_paths = re.findall(r'"\$ROOT/(Sources/[^"]+\.swift)"', runner)
if not rel_paths:
    print("FAIL: no Swift files parsed from scripts/run_core_tests.sh")
    sys.exit(1)

forbidden = re.compile(r"^\s*import\s+(AppKit|SwiftUI|Combine|AVFoundation|CoreAudio|ScreenCaptureKit|Vision)\b", re.M)
failures = []
for rel in rel_paths:
    path = ROOT / rel
    if not path.exists():
        failures.append(f"missing file in run_core_tests.sh: {rel}")
        continue
    src = path.read_text()
    match = forbidden.search(src)
    if match:
        failures.append(f"{rel}: forbidden UI/platform import `{match.group(0).strip()}`")

if failures:
    print("FAIL:")
    for item in failures:
        print(" -", item)
    sys.exit(1)

print(f"Core boundary check passed ({len(rel_paths)} Foundation-only files verified)")
