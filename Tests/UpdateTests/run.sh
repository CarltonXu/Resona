#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

swiftc -parse-as-library \
  "$ROOT/Sources/Resona/Foundation/UpdateCore.swift" \
  "$ROOT/Sources/Resona/Foundation/UpdateService.swift" \
  "$ROOT/Tests/UpdateTests/main.swift" -o "$WORK/check"
"$WORK/check" "$WORK"
