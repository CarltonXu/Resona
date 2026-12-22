#!/usr/bin/env bash
# Fetch the official sherpa-onnx native library (universal2: arm64 +
# x86_64) into Vendor/sherpa-onnx/lib. One-time, ~20 MB download.
# build_app.sh copies the dylibs into Resona.app/Contents/Frameworks.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="2.0.4"
ARCHIVE="sherpa-onnx-v${VERSION}-osx-universal2-shared-lib.tar.bz2"
URL="https://github.com/k2-fsa/sherpa-onnx/releases/download/v${VERSION}/${ARCHIVE}"
DEST="Vendor/sherpa-onnx"

if [ -f "$DEST/lib/libsherpa-onnx-c-api.dylib" ] && [ -f "$DEST/lib/libonnxruntime.dylib" ]; then
  echo "Native ASR library already present in $DEST/lib"
else
  mkdir -p "$DEST"
  echo "Downloading $ARCHIVE ..."
  curl -fL "$URL" -o "$DEST/$ARCHIVE"
  tar -xjf "$DEST/$ARCHIVE" -C "$DEST" --strip-components 1
  rm -f "$DEST/$ARCHIVE"
fi

for lib in libsherpa-onnx-c-api.dylib libonnxruntime.dylib; do
  archs="$(lipo -archs "$DEST/lib/$lib")"
  echo "$lib: $archs"
  case "$archs" in
    *arm64*x86_64*|*x86_64*arm64*) ;;
    *) echo "ERROR: $lib is not universal2" >&2; exit 1 ;;
  esac
done
echo "Native ASR ready. Build with ./scripts/build_app.sh"
