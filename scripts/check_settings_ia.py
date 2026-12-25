#!/usr/bin/env python3
"""Audit the Settings IA v2 reorganisation against a base ref.

Checks (any failure exits 1):
1. Binding set: every `$settings.*` / `$setup.*` binding in the
   old SettingsView (Views.swift) + PetVoiceSettingsSection is
   present exactly once in the new Settings pages +
   PetVoiceSettingsSection, and no new binding appeared.
2. Search index <-> mapping doc: identical item ids.
3. Anchors: every search item id is a real on-page anchor
   (.settingsAnchor("id") or anchorID: "id") in the page
   sources — SettingsSearch.swift itself is excluded, so the
   index cannot vouch for its own anchors — and every
   scroll-fallback section anchor exists the same way.
4. Legacy tab mapping: the canonical() switch in
   SettingsView is parsed and compared case by case.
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
        (ROOT / "Sources/Resona/Pet/PetVoiceViews.swift").read_text())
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

    # 3. Anchors present in page sources (index excluded).
    page_src = ""
    for f in sorted((ROOT / "Sources/Resona/Settings").glob("*.swift")):
        if f.name != "SettingsSearch.swift":
            page_src += f.read_text()
    page_src += pet_voice_section(
        (ROOT / "Sources/Resona/Pet/PetVoiceViews.swift").read_text())
    anchored = set(re.findall(r'\.settingsAnchor\("([\w.]+)"', page_src))
    anchored |= set(re.findall(r'anchorID: "([\w.]+)"', page_src))
    missing = [i for i in index_ids if i not in anchored]
    missing_scroll = [x for x in set(scroll_ids) if x not in anchored]
    if missing or missing_scroll:
        failures.append(f"missing anchors={missing} "
                        f"missing scroll anchors={missing_scroll}")
    else:
        print(f"anchors: all {len(index_ids)} item anchors + "
              f"{len(set(scroll_ids))} section fallbacks present "
              f"as .settingsAnchor/anchorID (index excluded)")

    # 4. Legacy tab mapping, parsed from the canonical switch.
    shell = (ROOT / "Sources/Resona/Settings/SettingsView.swift").read_text()
    canonical = shell[shell.index("static func canonical"):]
    canonical = canonical[:canonical.index("static func titleKey")]
    mapping = {}
    for labels, target in re.findall(
            r'case ((?:"[\w]+"(?:,\s*)?)+):\s*return (\w+|"\w+")',
            canonical):
        for label in re.findall(r'"(\w+)"', labels):
            mapping[label] = label if target == "raw" \
                else target.strip('"')
    default = re.search(r'default:\s*return "(\w+)"', canonical)
    expected = {"capture": "recording", "engine": "recording",
                "about": "general", "general": "general",
                "recording": "recording", "overlay": "overlay",
                "ai": "ai", "connectors": "connectors",
                "pet": "pet", "privacy": "privacy"}
    pages = re.search(r'static let pages = \[([^\]]+)\]', shell)
    page_list = re.findall(r'"(\w+)"', pages.group(1)) if pages else []
    title_keys = dict(re.findall(
        r'case "(\w+)": return "(settings\.\w+)"',
        shell[shell.index("static func titleKey"):
              shell.index("static func icon")])
        ) if "static func icon" in shell else {}
    if mapping != expected or not default \
            or default.group(1) != "general" \
            or page_list != ["general", "recording", "overlay",
                             "ai", "connectors", "pet", "privacy"] \
            or set(title_keys) != {"recording", "overlay", "ai",
                                   "connectors", "pet", "privacy"}:
        failures.append(
            f"legacy tab mapping mismatch: parsed={mapping} "
            f"default={default.group(1) if default else None} "
            f"pages={page_list}")
    else:
        print("legacy tab mapping: capture/engine->recording, "
              "about->general, connectors kept, pet/privacy new, "
              "unknown->general (parsed, case by case)")

    # 5. AppSettings unchanged (keys/Keychain zero-change).
    # Path moved to App/ in the folder reorg; compare content vs base.
    if git_show(args.base, "Sources/Resona/AppSettings.swift") != \
            (ROOT / "Sources/Resona/App/AppSettings.swift").read_text():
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
