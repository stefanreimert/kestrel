#!/bin/bash
# Builds Kestrel from this checkout and puts Kestrel.app in /Applications.
#
#   scripts/install.sh            build, install and open
#   scripts/install.sh --no-open  build and install only
#
# No earlier version is kept: while swapping, the old app waits in ~/Library/Application Support/Kestrel/previous/
# and goes once the new one is in place. To go back, check out an older tag and run this script again.
# KESTREL_INSTALL_DIR installs somewhere else (for trying out the script); the old app then waits in <dir>/previous/,
# so nothing outside that folder changes.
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

# 3. Swap in the new version. The old one waits aside until the new one is in place, then goes.
TARGET="$INSTALL_DIR/Kestrel.app"
if pgrep -f "^$TARGET/Contents/MacOS/" >/dev/null 2>&1; then
  fail "Kestrel draait nog. Sluit de app (⌘Q) en draai het script opnieuw."
fi
mkdir -p "$INSTALL_DIR"
if [ -d "$TARGET" ]; then
  OLD_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$TARGET/Contents/Info.plist" 2>/dev/null || echo onbekend)"
  SAVED="$PREVIOUS/Kestrel-$OLD_VERSION.app"
  mkdir -p "$PREVIOUS"
  rm -rf "$SAVED"
  mv "$TARGET" "$SAVED"
  if ! ditto "$APP" "$TARGET"; then
    rm -rf "$TARGET"
    mv "$SAVED" "$TARGET"
    fail "Kon de nieuwe versie niet neerzetten; Kestrel $OLD_VERSION staat er weer."
  fi
  # No earlier versions are kept (also not the ones older versions of this script kept here).
  for old in "$PREVIOUS"/Kestrel-*.app; do [ -e "$old" ] && rm -rf "$old"; done
  rmdir "$PREVIOUS" 2>/dev/null || true
else
  ditto "$APP" "$TARGET"
fi
echo "✓ Kestrel $VERSION geïnstalleerd in $TARGET"

if [ "$OPEN_AFTER" = 1 ]; then
  open "$TARGET"
fi
