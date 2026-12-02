#!/bin/sh
# Builds a universal (arm64 + x86_64) ad-hoc-signed HerdrTouchBar binary into ../bin/ (or $1)
# and records the SHA-256 of the TouchBar.swift it was built from. Run after editing TouchBar.swift
# so start.sh can use the prebuilt binary instead of compiling on the user's machine.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
src="$here/TouchBar.swift"
out="${1:-$here/../bin}"
mkdir -p "$out"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# macOS 13 is the oldest target whose x86_64 slice links without the Swift compatibility
# libraries, which recent Command Line Tools ship for arm64 only.
for arch in arm64 x86_64; do
  swiftc -O -target "$arch-apple-macos13" -o "$tmp/HerdrTouchBar-$arch" "$src" -framework AppKit
done
lipo -create -output "$tmp/HerdrTouchBar" "$tmp/HerdrTouchBar-arm64" "$tmp/HerdrTouchBar-x86_64"
# lipo invalidates the per-arch signatures, so re-sign the universal binary.
codesign -s - -f -i dev.herdr.touchbar "$tmp/HerdrTouchBar"

mv -f "$tmp/HerdrTouchBar" "$out/HerdrTouchBar"
shasum -a 256 "$src" | cut -d' ' -f1 >"$out/HerdrTouchBar.sha256"
echo "built $out/HerdrTouchBar ($(lipo -archs "$out/HerdrTouchBar")) from $(cat "$out/HerdrTouchBar.sha256")"
