#!/bin/zsh
# Bouwt de photos-export command-line tool.
set -euo pipefail
cd "$(dirname "$0")"
swiftc -O -swift-version 5 \
  -framework Photos -framework ImageIO -framework CoreLocation \
  -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker Info.plist \
  -o photos-export \
  Sources/*.swift
codesign --force --sign - photos-export
echo "Gebouwd: $(pwd)/photos-export"
