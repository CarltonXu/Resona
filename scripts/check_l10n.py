#!/usr/bin/env python3
"""Verify zh/en string tables in L10n.swift carry identical keys."""
import pathlib, re, sys
src = pathlib.Path(__file__).parent.parent.joinpath(
    "Sources/Resona/Presentation/L10n.swift").read_text()
tables = {}
for name in ("zh", "en"):
    block = src.split(f"static let {name}")[1]
    block = block[:block.index("\n    ]")]
    tables[name] = set(re.findall(r'"([\w.]+)":', block))
missing_en = tables["zh"] - tables["en"]
missing_zh = tables["en"] - tables["zh"]
print(f"zh keys: {len(tables['zh'])}, en keys: {len(tables['en'])}")
if missing_en or missing_zh:
    print("missing in en:", sorted(missing_en))
    print("missing in zh:", sorted(missing_zh))
    sys.exit(1)
print("L10n tables aligned")
