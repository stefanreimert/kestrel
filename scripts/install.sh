#!/bin/bash
# Builds Kestrel from this checkout and puts Kestrel.app in /Applications.
#
#   scripts/install.sh            build, install and open
#   scripts/install.sh --no-open  build and install only
#
# The previous version is kept in ~/Library/Application Support/Kestrel/previous/. The app under its old name
# (0.8.0 and older) goes to the Trash; Kestrel takes over its data at the first start.
# KESTREL_INSTALL_DIR installs somewhere else (for trying out the script); previous versions then go to
# <dir>/previous/, so nothing outside that folder changes.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
if [ -n "${KESTREL_INSTALL_DIR:-}" ]; then
  INSTALL_DIR="$KESTREL_INSTALL_DIR"
  PREVIOUS="$INSTALL_DIR/previous"
else
  INSTALL_DIR="/Applications"
  PREVIOUS="$HOME/Library/Application Support/Kestrel/previous"
fi
OPEN_AFTER=1
for arg in "$@"; do
  case "$arg" in
    --no-open) OPEN_AFTER=0 ;;
    -h|--help) sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "Onbekende optie: $arg" >&2; exit 2 ;;
  esac
done

export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"

fail() { echo "✗ $*" >&2; exit 1; }
warn() { echo "! $*" >&2; }

# 1. Tools
xcode-select -p >/dev/null 2>&1 || fail "De Xcode Command Line Tools ontbreken. Installeer ze met: xcode-select --install"
command -v swift >/dev/null 2>&1 || fail "swift is niet gevonden. Installeer de Command Line Tools: xcode-select --install"
command -v git >/dev/null 2>&1 || fail "git is niet gevonden."
if command -v claude >/dev/null 2>&1; then
  echo "✓ claude $(claude --version 2>/dev/null | head -1)"
else
  warn "claude is niet gevonden. Kestrel heeft Claude Code nodig voor sessies: brew install --cask claude-code"
fi
if command -v gh >/dev/null 2>&1; then
  echo "✓ gh $(gh --version 2>/dev/null | head -1 | awk '{print $3}')"
else
  warn "gh is niet gevonden. Nodig voor klonen en PR's: brew install gh && gh auth login"
fi
echo "✓ git $(git --version | awk '{print $3}')"
echo "✓ swift $(swift --version 2>/dev/null | sed -n 's/.*Swift version \([0-9.]*\).*/\1/p' | head -1)"

# 2. Build into build/, next to the source.
STAGE="$ROOT/build/release"
mkdir -p "$STAGE"
APP="$("$ROOT/scripts/bundle.sh" release "$STAGE" | tail -1)"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"

# 3. Swap in the new version, keeping the previous one.
TARGET="$INSTALL_DIR/Kestrel.app"
OLD_APP="$INSTALL_DIR/Kestrel.app"
if pgrep -f "^$TARGET/Contents/MacOS/" >/dev/null 2>&1; then
  fail "Kestrel draait nog. Sluit de app (⌘Q) en draai het script opnieuw."
fi
if pgrep -f "^$OLD_APP/Contents/MacOS/" >/dev/null 2>&1; then
  fail "De vorige versie van de app draait nog. Sluit die (⌘Q) en draai het script opnieuw."
fi
mkdir -p "$INSTALL_DIR"
if [ -d "$OLD_APP" ]; then
  OLD_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$OLD_APP/Contents/Info.plist" 2>/dev/null || echo onbekend)"
  if [ -n "${KESTREL_INSTALL_DIR:-}" ]; then BIN="$PREVIOUS"; else BIN="$HOME/.Trash"; fi
  mkdir -p "$BIN"
  SAVED="$BIN/Kestrel-$OLD_VERSION.app"
  [ -e "$SAVED" ] && SAVED="$BIN/Kestrel-$OLD_VERSION-$(date +%Y%m%d-%H%M%S).app"
  mv "$OLD_APP" "$SAVED"
  echo "✓ De app onder de oude naam ($OLD_VERSION) staat nu in $BIN; Kestrel neemt je gegevens over bij de eerste start"
fi
if [ -d "$TARGET" ]; then
  OLD_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$TARGET/Contents/Info.plist" 2>/dev/null || echo onbekend)"
  mkdir -p "$PREVIOUS"
  rm -rf "$PREVIOUS/Kestrel-$OLD_VERSION.app"
  mv "$TARGET" "$PREVIOUS/Kestrel-$OLD_VERSION.app"
  # Keep the three most recent previous versions.
  ls -1dt "$PREVIOUS"/Kestrel-*.app 2>/dev/null | tail -n +4 | while read -r old; do rm -rf "$old"; done
  echo "✓ Vorige versie ($OLD_VERSION) bewaard in $PREVIOUS"
fi
ditto "$APP" "$TARGET"
echo "✓ Kestrel $VERSION geïnstalleerd in $TARGET"

if [ "$OPEN_AFTER" = 1 ]; then
  open "$TARGET"
fi
