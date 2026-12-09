#!/bin/bash
# Builds Kestrel with SwiftPM and wraps the binary in a signed .app bundle.
#
#   scripts/bundle.sh <debug|release> <output-dir>
#
# Prints the path of the finished Kestrel.app on the last line. Used by install.sh, dev.sh and by the app
# itself when it builds an update.
#
#   KESTREL_SOURCE     the checkout the app updates from (default: this checkout); in Info.plist
#   KESTREL_BUNDLE_ID  bundle identifier (default: local.kestrel.Kestrel); an update keeps the
#                      identifier of the app it replaces
#
# An app from before the name Kestrel (0.8.0 and older) updates with its own variables and expects the app under
# its old name in <output-dir>. It gets that, with Kestrel inside; at its first start Kestrel renames itself
# (NameMigration.swift).
set -euo pipefail

OLD_NAME=Kestrel
OLD_BUNDLE_ID=local.kestrel.Kestrel
APP_NAME=Kestrel
if [ -z "${KESTREL_SOURCE:-}${KESTREL_BUNDLE_ID:-}" ] && [ -n "${KESTREL_SOURCE:-}${KESTREL_BUNDLE_ID:-}" ]; then
  KESTREL_SOURCE="${KESTREL_SOURCE:-}"
  KESTREL_BUNDLE_ID="${KESTREL_BUNDLE_ID:-}"
  # The old app's own identifier becomes Kestrel's; a trial install keeps its own.
  [ "$KESTREL_BUNDLE_ID" = "$OLD_BUNDLE_ID" ] && KESTREL_BUNDLE_ID=""
  APP_NAME="$OLD_NAME"
fi

CONFIG="${1:?gebruik: bundle.sh <debug|release> <output-dir>}"
OUT="${2:?gebruik: bundle.sh <debug|release> <output-dir>}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PACKAGE="$ROOT/app"
VERSION="$(tr -d '[:space:]' < "$ROOT/VERSION")"
BUILD_NUMBER="$(git -C "$ROOT" rev-list --count HEAD 2>/dev/null || echo 1)"
COMMIT="$(git -C "$ROOT" rev-parse --short HEAD 2>/dev/null || echo unknown)"
BUNDLE_ID="${KESTREL_BUNDLE_ID:-local.kestrel.Kestrel}"
SOURCE="${KESTREL_SOURCE:-$ROOT}"
SOURCE_XML="$(printf '%s' "$SOURCE" | sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g')"

echo "→ Bouwen ($CONFIG, versie $VERSION)…" >&2
swift build -c "$CONFIG" --package-path "$PACKAGE" --product Kestrel >&2
BIN_DIR="$(swift build -c "$CONFIG" --package-path "$PACKAGE" --show-bin-path)"

APP="$OUT/$APP_NAME.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/Kestrel" "$APP/Contents/MacOS/Kestrel"
# SwiftPM resource bundles (such as GRDB's privacy manifest).
for bundle in "$BIN_DIR"/*.bundle; do
  [ -e "$bundle" ] && cp -R "$bundle" "$APP/Contents/Resources/"
done
# The app's own translations (nl.lproj, en.lproj from app/Sources/Kestrel/Resources/Localizable.xcstrings) go
# next to the app: SwiftUI looks up its texts in the main bundle. Core finds its own in its resource bundle.
cp -R "$BIN_DIR/Kestrel_Kestrel.bundle/Contents/Resources/"*.lproj "$APP/Contents/Resources/"
for language in nl en; do
  for dir in "$APP/Contents/Resources" "$APP/Contents/Resources/Kestrel_KestrelCore.bundle/Contents/Resources"; do
    if [ ! -f "$dir/$language.lproj/Localizable.strings" ]; then
      echo "Vertalingen ontbreken: $dir/$language.lproj" >&2
      exit 1
    fi
  done
done
# App icon, made from docs/logo/kestrel-icon*.svg by scripts/make-icon.sh.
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
  <key>CFBundleLocalizations</key><array><string>nl</string><string>en</string></array>
  <key>CFBundleName</key><string>Kestrel</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD_NUMBER</string>
  <key>KestrelCommit</key><string>$COMMIT</string>
  <key>KestrelSource</key><string>$SOURCE_XML</string>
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
