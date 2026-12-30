#!/usr/bin/env bash
# Build Resona.app (ad-hoc signed with a stable identifier so TCC
# permissions survive rebuilds).
#
# Usage:
#   ./scripts/build_app.sh              # native arch only
#   ./scripts/build_app.sh --universal  # arm64 + x86_64 (Intel Macs too)
set -euo pipefail
cd "$(dirname "$0")/.."

UNIVERSAL=0
for arg in "$@"; do
  case "$arg" in
    --universal) UNIVERSAL=1 ;;
    *) echo "Unknown option: $arg (supported: --universal)" >&2; exit 2 ;;
  esac
done

if [ "$UNIVERSAL" -eq 1 ]; then
  DEVELOPER_DIR_ACTIVE="$(xcode-select -p)"
  if xcrun --find xcbuild >/dev/null 2>&1 ||
     [ -x "$DEVELOPER_DIR_ACTIVE/../SharedFrameworks/XCBuild.framework/Versions/A/Support/xcbuild" ] ||
     [ -x "$DEVELOPER_DIR_ACTIVE/../SharedFrameworks/SwiftBuild.framework/Versions/A/Support/swbuild" ]; then
    swift build -c release --arch arm64 --arch x86_64
    BIN=".build/apple/Products/Release/Resona"
  else
    echo "xcbuild not found; building universal slices with SwiftPM"
    UNIVERSAL_TMP="$(mktemp -d)"
    trap 'rm -rf "$UNIVERSAL_TMP"' EXIT
    ARM_TRIPLE="arm64-apple-macosx14.4"
    INTEL_TRIPLE="x86_64-apple-macosx14.4"
    swift build -c release --triple "$ARM_TRIPLE"
    swift build -c release --triple "$INTEL_TRIPLE"
    ARM_BIN_DIR="$(swift build -c release --triple "$ARM_TRIPLE" --show-bin-path)"
    INTEL_BIN_DIR="$(swift build -c release --triple "$INTEL_TRIPLE" --show-bin-path)"
    BIN="$UNIVERSAL_TMP/Resona"
    lipo -create "$ARM_BIN_DIR/Resona" "$INTEL_BIN_DIR/Resona" -output "$BIN"
  fi
else
  swift build -c release
  BIN=".build/release/Resona"
fi

# Native ASR dylibs (optional at build time: without them the app
# falls back to the Python sidecar; fetch with fetch_native_asr.sh).
NATIVE_LIB="Vendor/sherpa-onnx/lib"
if [ "$UNIVERSAL" -eq 1 ]; then
  for lib in libsherpa-onnx-c-api.dylib libonnxruntime.dylib; do
    if [ ! -f "$NATIVE_LIB/$lib" ]; then
      echo "Universal build needs the native ASR library; run:" >&2
      echo "  ./scripts/fetch_native_asr.sh" >&2
      exit 1
    fi
    if ! lipo "$NATIVE_LIB/$lib" -verify_arch arm64 x86_64; then
      echo "ERROR: $lib lacks arm64+x86_64" >&2
      exit 1
    fi
  done
fi

APP="build/Resona.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/asr" "$APP/Contents/Frameworks"
cp "$BIN" "$APP/Contents/MacOS/Resona"
if [ -f "$NATIVE_LIB/libsherpa-onnx-c-api.dylib" ]; then
  cp "$NATIVE_LIB/libsherpa-onnx-c-api.dylib" "$NATIVE_LIB/libonnxruntime.dylib" \
     "$APP/Contents/Frameworks/"
  # dlopen'ed at runtime; rpath keeps @rpath/libonnxruntime resolvable.
  install_name_tool -add_rpath "@executable_path/../Frameworks" \
    "$APP/Contents/MacOS/Resona" 2>/dev/null || true
  echo "Bundled native ASR library (no Python needed)"
else
  echo "NOTE: native ASR library not found; app will use Python fallback."
  echo "      Run ./scripts/fetch_native_asr.sh to bundle it."
fi
cp Info.plist "$APP/Contents/Info.plist"
cp asr/worker.py asr/glossary-asr.tsv asr/glossary-translation.tsv \
   "$APP/Contents/Resources/asr/"
if [ -d Resources/ProviderIcons ]; then
  mkdir -p "$APP/Contents/Resources/ProviderIcons"
  cp Resources/ProviderIcons/*.png "$APP/Contents/Resources/ProviderIcons/"
fi
if [ -d Resources/WhaleArt ]; then
  mkdir -p "$APP/Contents/Resources/WhaleArt"
  cp Resources/WhaleArt/*.png "$APP/Contents/Resources/WhaleArt/"
fi
if [ -d Assets/AppIcon.iconset ]; then
  iconutil -c icns Assets/AppIcon.iconset -o "$APP/Contents/Resources/AppIcon.icns" || true
fi

SIGN_IDENTITY="${MACOS_SIGNING_IDENTITY:--}"
SIGN_ARGS=(--force --deep --sign "$SIGN_IDENTITY" --identifier com.carlton.resona)
if [ "$SIGN_IDENTITY" != "-" ]; then
  SIGN_ARGS+=(--options runtime)
fi
if [ -f "Assets/Resona.entitlements" ]; then
  SIGN_ARGS+=(--entitlements Assets/Resona.entitlements)
fi
if [ -n "${MACOS_SIGNING_KEYCHAIN:-}" ]; then
  SIGN_ARGS+=(--keychain "$MACOS_SIGNING_KEYCHAIN")
fi
codesign "${SIGN_ARGS[@]}" "$APP"
codesign --verify --deep --strict --all-architectures "$APP"
if [ "$UNIVERSAL" -eq 1 ]; then
  lipo "$APP/Contents/MacOS/Resona" -verify_arch arm64 x86_64
  echo "Architectures: $(lipo -archs "$APP/Contents/MacOS/Resona")"
fi
echo "Signed $APP with identity: $SIGN_IDENTITY"
echo "Built $APP"
echo "Open it with: open $APP"
