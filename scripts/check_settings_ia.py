#!/usr/bin/env python3
"""Audit the Settings IA v2 reorganisation against a base ref.

Checks (any failure exits 1):
1. Binding set: every `$settings.*` / `$setup.*` binding in the
   old SettingsView (Views.swift) + PetVoiceSettingsSection is
   present exactly once in the new Settings pages +
   PetVoiceSettingsSection, and no new binding appeared.
2. Search index <-> mapping doc: identical item ids.
3. Anchors: every search item id appears as an on-page anchor
   literal, and every scroll-fallback section anchor exists.
4. Legacy tab mapping strings are present in SettingsView.
5. AppSettings.swift (preference keys / Keychain) is unchanged
   vs the base ref.

Usage: python3 scripts/check_settings_ia.py [--base <git-ref>]
Default base is the v0.14.11 commit the branch was cut from.
"""
import argparse
import pathlib
import re
import subprocess
import sys
from collections import Counter

ROOT = pathlib.Path(__file__).parent.parent


def git_show(ref, path):
    return subprocess.run(
        ["git", "show", f"{ref}:{path}"], cwd=ROOT,
        capture_output=True, text=True, check=True).stdout


def bindings(src):
    return Counter(re.findall(r"\$(settings|setup)\.(\w+)", src))


def pet_voice_section(src):
    return src.split("struct PetVoiceBubbleView")[0]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--base", default="6acd92b")
    args = ap.parse_args()
    failures = []

    # 1. Binding set old vs new.
    old_views = git_show(args.base, "Sources/Resona/Views.swift")
    old_settings = old_views[old_views.index("struct SettingsView: View {"):]
    old_settings = old_settings[:old_settings.index("/// Toolbar update badge.")]
    old = bindings(old_settings) + bindings(pet_voice_section(
        git_show(args.base, "Sources/Resona/PetVoiceViews.swift")))

    new_src = ""
    for f in sorted((ROOT / "Sources/Resona/Settings").glob("*.swift")):
        new_src += f.read_text()
    new_src += pet_voice_section(
        (ROOT / "Sources/Resona/PetVoiceViews.swift").read_text())
    new = bindings(new_src)
    if old != new:
        failures.append(
            f"binding diff: missing={sorted((old - new).items())} "
            f"added={sorted((new - old).items())}")
    else:
        print(f"bindings: {sum(old.values())} occurrences, "
              f"{len(old)} distinct — identical old/new")

    # 2. Search index <-> mapping doc ids.
    search = (ROOT / "Sources/Resona/Settings/SettingsSearch.swift").read_text()
    index_ids = re.findall(r'\.init\(id: "([\w.]+)"', search)
    scroll_ids = [s for s in re.findall(r'scrollID: "([\w.]+)"', search)]
    mapping = (ROOT / "docs/settings-ia-mapping.md").read_text()
    mapping_ids = re.findall(r"^\| \d+ \| `([\w.]+)`", mapping, re.M)
    if index_ids != mapping_ids:
        failures.append(
            f"index/mapping mismatch: index-only="
            f"{sorted(set(index_ids) - set(mapping_ids))} "
            f"mapping-only={sorted(set(mapping_ids) - set(index_ids))} "
            f"order-equal={index_ids == mapping_ids}")
    else:
        print(f"search index <-> mapping: {len(index_ids)} items, identical")

    # 3. Anchors present in page sources.
    missing = [i for i in index_ids if f'"{i}"' not in new_src]
    missing_scroll = [s for s in set(scroll_ids) if f'"{s}"' not in new_src]
    if missing or missing_scroll:
        failures.append(f"missing anchors={missing} "
                        f"missing scroll anchors={missing_scroll}")
    else:
        print(f"anchors: all {len(index_ids)} item anchors + "
              f"{len(set(scroll_ids))} section fallbacks present")

    # 4. Legacy tab mapping.
    shell = (ROOT / "Sources/Resona/Settings/SettingsView.swift").read_text()
    for needle in ['case "capture", "engine": return "recording"',
                   'case "about": return "general"',
                   '"connectors", "pet", "privacy"']:
        if needle not in shell:
            failures.append(f"legacy tab mapping missing: {needle}")
    print("legacy tab mapping: capture/engine->recording, "
          "about->general, connectors kept, pet/privacy new")

    # 5. AppSettings unchanged (keys/Keychain zero-change).
    diff = subprocess.run(
        ["git", "diff", args.base, "--",
         "Sources/Resona/AppSettings.swift"],
        cwd=ROOT, capture_output=True, text=True).stdout
    if diff.strip():
        failures.append("AppSettings.swift changed vs base")
    else:
        print("AppSettings.swift: unchanged vs base")

    if failures:
        print("\nFAIL:")
        for f in failures:
            print(" -", f)
        sys.exit(1)
    print("Settings IA audit passed")


if __name__ == "__main__":
    main()
