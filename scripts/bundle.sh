#!/bin/bash
# Builds Kestrel with SwiftPM and wraps the binary in a signed .app bundle.
#
#   scripts/bundle.sh <debug|release> <output-dir>
#
# Prints the path of the finished Kestrel.app on the last line. Used by install.sh and dev.sh.
set -euo pipefail

CONFIG="${1:?gebruik: bundle.sh <debug|release> <output-dir>}"
OUT="${2:?gebruik: bundle.sh <debug|release> <output-dir>}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PACKAGE="$ROOT/app"
VERSION="$(tr -d '[:space:]' < "$ROOT/VERSION")"
BUILD_NUMBER="$(git -C "$ROOT" rev-list --count HEAD 2>/dev/null || echo 1)"
COMMIT="$(git -C "$ROOT" rev-parse --short HEAD 2>/dev/null || echo unknown)"
BUNDLE_ID="local.kestrel.Kestrel"

echo "→ Bouwen ($CONFIG, versie $VERSION)…" >&2
swift build -c "$CONFIG" --package-path "$PACKAGE" --product Kestrel >&2
BIN_DIR="$(swift build -c "$CONFIG" --package-path "$PACKAGE" --show-bin-path)"

APP="$OUT/Kestrel.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/Kestrel" "$APP/Contents/MacOS/Kestrel"
# SwiftPM resource bundles (such as GRDB's privacy manifest).
for bundle in "$BIN_DIR"/*.bundle; do
  [ -e "$bundle" ] && cp -R "$bundle" "$APP/Contents/Resources/"
done
# App icon, made from docs/logo/kestrel-icon.svg by scripts/make-icon.sh.
cp "$PACKAGE/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key><string>nl</string>
  <key>CFBundleDisplayName</key><string>Kestrel</string>
  <key>CFBundleExecutable</key><string>Kestrel</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleName</key><string>Kestrel</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD_NUMBER</string>
  <key>KestrelCommit</key><string>$COMMIT</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSSupportsAutomaticGraphicsSwitching</key><true/>
</dict>
</plist>
PLIST

# Ad-hoc signature: enough for a locally built app, no developer account needed.
codesign --force --sign - --identifier "$BUNDLE_ID" "$APP" >&2
echo "$APP"
