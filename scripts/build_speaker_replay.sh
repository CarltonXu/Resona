#!/bin/sh
set -eu

if [ "$#" -ne 1 ]; then
    printf '%s\n' "usage: $0 OUTPUT_BINARY" >&2
    exit 2
fi

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
output=$1
case "$output" in
    /*) ;;
    *) output="$PWD/$output" ;;
esac
include_dir="$root/Sources/CSherpa/include"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

cat > "$tmp/module.modulemap" <<EOF
module CSherpa {
    umbrella "$include_dir"
    export *
}
EOF

clang -O2 -I "$include_dir" -c "$root/Sources/CSherpa/resona_asr.c" -o "$tmp/resona_asr.o"
mkdir -p "$(dirname "$output")"
cd "$root"
swift_sources=$(sed -n 's|.*"\$ROOT/\(Sources/[^" ]*\.swift\)".*|\1|p' "$root/scripts/run_core_tests.sh")
xcrun swiftc -O -parse-as-library \
    -I "$tmp" \
    -Xcc -fmodule-map-file="$tmp/module.modulemap" \
    "$root/Tests/SpeakerReplay/main.swift" \
    "$root/Tests/SpeakerReplay/ReplayEnrollment.swift" \
    $swift_sources \
    "$tmp/resona_asr.o" \
    -framework AVFoundation \
    -o "$output"
