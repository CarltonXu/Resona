#!/usr/bin/env bash
# Build Resona.app (ad-hoc signed with a stable identifier so TCC
# permissions survive rebuilds).
#
# Usage:
#   ./scripts/build_app.sh              # native arch only
#   ./scripts/build_app.sh --universal  # arm64 + x86_64 (Intel Macs too)
# Universal builds need full Xcode; with Command Line Tools only the
# cross-compile may fail, in which case this script says so plainly.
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
  if ! swift build -c release --arch arm64 --arch x86_64; then
    echo >&2
    echo "Universal build failed. This usually means only Command Line" >&2
    echo "Tools are installed; install full Xcode, select it with" >&2
    echo "  sudo xcode-select -s /Applications/Xcode.app" >&2
    echo "then re-run: ./scripts/build_app.sh --universal" >&2
    exit 1
  fi
  BIN=".build/apple/Products/Release/Resona"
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
    archs="$(lipo -archs "$NATIVE_LIB/$lib")"
    case "$archs" in
      *arm64*x86_64*|*x86_64*arm64*) ;;
      *) echo "ERROR: $lib lacks arm64+x86_64 ($archs)" >&2; exit 1 ;;
    esac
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
echo "Signed $APP with identity: $SIGN_IDENTITY"
echo "Built $APP"
if [ "$UNIVERSAL" -eq 1 ]; then
  echo "Architectures: $(lipo -archs "$APP/Contents/MacOS/Resona" 2>/dev/null || echo unknown)"
fi
echo "Open it with: open $APP"
