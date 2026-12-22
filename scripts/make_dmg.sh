#!/usr/bin/env bash
# Package Resona.app into a drag-to-Applications DMG.
# Usage: ./scripts/make_dmg.sh [--universal]
set -euo pipefail
cd "$(dirname "$0")/.."

./scripts/build_app.sh "$@"

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Info.plist 2>/dev/null || echo dev)"
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
cp -R build/Resona.app "$STAGE/"
ln -s /Applications "$STAGE/Applications"

mkdir -p dist
DMG="dist/Resona-${VERSION}.dmg"
rm -f "$DMG"
hdiutil create -volname "Resona" -srcfolder "$STAGE" -ov -format UDZO "$DMG"
echo "Built $DMG"
echo "Note: ad-hoc signed. For distribution to colleagues, sign with a"
echo "Developer ID and notarize, or recipients must right-click > Open once."
