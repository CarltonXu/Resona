#!/bin/sh
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

sanitizer=${NATIVE_SPEAKER_SANITIZER:-}
sanitizer_flags=""
case "$sanitizer" in
  "") ;;
  address) sanitizer_flags="-fsanitize=address -fno-omit-frame-pointer" ;;
  undefined) sanitizer_flags="-fsanitize=undefined -fno-omit-frame-pointer" ;;
  address,undefined) sanitizer_flags="-fsanitize=address,undefined -fno-omit-frame-pointer" ;;
  *) printf '%s\n' "unsupported NATIVE_SPEAKER_SANITIZER: $sanitizer" >&2; exit 2 ;;
esac

clang -std=c11 -Wall -Wextra $sanitizer_flags \
  -I"$root/Sources/CSherpa/include" \
  "$root/Tests/NativeSpeakerTests/main.c" \
  -o "$tmp/native-speaker-tests"

if [ "$sanitizer" = "address" ] || [ "$sanitizer" = "address,undefined" ]; then
  ASAN_OPTIONS=${ASAN_OPTIONS:-detect_leaks=0} "$tmp/native-speaker-tests"
else
  "$tmp/native-speaker-tests"
fi
