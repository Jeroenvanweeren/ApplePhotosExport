#!/bin/zsh
# Packages a release: dist/photos-export-<version>.zip containing
#   photos-export   universal binary (built if missing)
#   README.pdf      README as PDF
#   README.txt      README as plain text
#   CHANGELOG.txt   full changelog
#   LICENSE.txt
# and dist/RELEASE_NOTES.md (this version's changelog entry) for the GitHub release.
#
# Needs: pandoc (brew install pandoc) and Google Chrome (for the PDF).
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION=$(sed -nE 's/.*toolVersion = "([^"]+)".*/\1/p' Sources/Version.swift)
NAME="photos-export-$VERSION"
OUT="dist/$NAME"
CHROME="${CHROME:-/Applications/Google Chrome.app/Contents/MacOS/Google Chrome}"

command -v pandoc >/dev/null || { echo "pandoc ontbreekt (brew install pandoc)" >&2; exit 1; }
[[ -x "$CHROME" ]] || { echo "Google Chrome niet gevonden: $CHROME" >&2; exit 1; }

# A release always has a changelog entry for its version.
NOTES=$(awk -v v="$VERSION" '
  $0 ~ "^## \\[" v "\\]" { on = 1; next }
  on && /^## \[/ { exit }
  on { print }' CHANGELOG.md)
if [[ -z "${NOTES//[[:space:]]/}" ]]; then
  echo "CHANGELOG.md heeft geen sectie '## [$VERSION] - <datum>'. Voeg die toe vóór een release." >&2
  exit 1
fi

[[ -x photos-export ]] || ./build.sh --universal

rm -rf dist build/docs
mkdir -p "$OUT" build/docs

cp photos-export "$OUT/"
cp LICENSE "$OUT/LICENSE.txt"

# Plain-text versions
# (no "simple" tables: those ignore --columns; multiline tables wrap within 100 characters)
pandoc README.md    -f gfm -t plain-simple_tables-pipe_tables --columns=100 -o "$OUT/README.txt"
pandoc CHANGELOG.md -f gfm -t plain-simple_tables-pipe_tables --columns=100 -o "$OUT/CHANGELOG.txt"

# PDF: Markdown -> HTML (pandoc) -> PDF (headless Chrome)
pandoc README.md -f gfm -t html5 --standalone \
  --metadata pagetitle="photos-export $VERSION — README" \
  --include-in-header=scripts/readme-style.html \
  -o build/docs/README.html
"$CHROME" --headless=new --disable-gpu --no-pdf-header-footer --print-to-pdf-no-header \
  --print-to-pdf="$PWD/$OUT/README.pdf" "file://$PWD/build/docs/README.html" 2>/dev/null
[[ -s "$OUT/README.pdf" ]] || { echo "README.pdf is niet gemaakt" >&2; exit 1; }

# Release notes for GitHub: this version's changelog entry + install hint
{
  print -r -- "$NOTES"
  print
  print "## Installation"
  print
  print "Download \`$NAME.zip\`, unzip it and run \`./photos-export --help\` in Terminal."
  print "The binary is not notarized by Apple. If macOS blocks it, run:"
  print
  print '```bash'
  print "xattr -d com.apple.quarantine photos-export"
  print '```'
  print
  print "Full documentation: README.pdf / README.txt in the zip. Changes: CHANGELOG.txt."
} > dist/RELEASE_NOTES.md

# Zip (ditto keeps the executable bit)
(cd dist && ditto -c -k --norsrc --noextattr --keepParent "$NAME" "$NAME.zip")
echo "Klaar: dist/$NAME.zip"
unzip -l "dist/$NAME.zip"
