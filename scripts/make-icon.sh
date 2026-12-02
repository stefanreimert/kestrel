#!/bin/bash
# Makes the app icon from the logo: app/Resources/AppIcon.icns and docs/logo/kestrel-icon-1024.png,
# both from docs/logo/kestrel-icon.svg.
#
#   scripts/make-icon.sh
#
# Run it again after changing the SVG and commit the results; bundle.sh copies the .icns into the app.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SVG="$ROOT/docs/logo/kestrel-icon.svg"
ICNS="$ROOT/app/Resources/AppIcon.icns"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
SET="$WORK/AppIcon.iconset"
mkdir -p "$SET" "$(dirname "$ICNS")"

echo "→ Icoon tekenen uit $SVG…" >&2
swift "$ROOT/scripts/render-svg.swift" "$SVG" \
  16="$SET/icon_16x16.png"      32="$SET/icon_16x16@2x.png" \
  32="$SET/icon_32x32.png"      64="$SET/icon_32x32@2x.png" \
  128="$SET/icon_128x128.png"   256="$SET/icon_128x128@2x.png" \
  256="$SET/icon_256x256.png"   512="$SET/icon_256x256@2x.png" \
  512="$SET/icon_512x512.png"   1024="$SET/icon_512x512@2x.png"

iconutil --convert icns "$SET" --output "$ICNS"
cp "$SET/icon_512x512@2x.png" "$ROOT/docs/logo/kestrel-icon-1024.png"
echo "✓ $ICNS" >&2
