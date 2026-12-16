#!/bin/zsh
# Builds the photos-export command-line tool.
#   ./build.sh              build for this Mac's architecture
#   ./build.sh --universal  build a universal binary (Apple silicon + Intel), as used for releases
set -euo pipefail
cd "$(dirname "$0")"

MIN_MACOS=13.0
VERSION=$(sed -nE 's/.*toolVersion = "([^"]+)".*/\1/p' Sources/Version.swift)
[[ -n "$VERSION" ]] || { echo "Versie niet gevonden in Sources/Version.swift" >&2; exit 1; }

if [[ "${1:-}" == "--universal" ]]; then
  ARCHS=(arm64 x86_64)
else
  ARCHS=($(uname -m))
fi

mkdir -p build
# Info.plist with the version filled in
cp Info.plist build/Info.plist
plutil -replace CFBundleVersion -string "$VERSION" build/Info.plist
plutil -replace CFBundleShortVersionString -string "$VERSION" build/Info.plist

SLICES=()
for arch in $ARCHS; do
  swiftc -O -swift-version 5 \
    -target "$arch-apple-macos$MIN_MACOS" \
    -framework Photos -framework ImageIO -framework CoreLocation \
    -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker build/Info.plist \
    -o "build/photos-export-$arch" \
    Sources/*.swift
  SLICES+=("build/photos-export-$arch")
done

lipo -create -output photos-export $SLICES
codesign --force --sign - photos-export
echo "Gebouwd: $(pwd)/photos-export (versie $VERSION, $(lipo -archs photos-export))"
