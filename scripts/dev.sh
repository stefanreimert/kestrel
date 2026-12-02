#!/bin/bash
# Builds a debug bundle in build/dev/ and opens it. Notifications and the menu bar only work in a bundle,
# not with `swift run`.
#
#   scripts/dev.sh                 build and open (your own data in ~/Library/Application Support/Kestrel)
#   scripts/dev.sh --temp-data     build and open with an empty data folder in /tmp
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"

ENV_ARGS=()
for arg in "$@"; do
  case "$arg" in
    --temp-data) ENV_ARGS=(--env "KESTREL_SUPPORT_DIR=$(mktemp -d /tmp/kestrel-dev.XXXXXX)") ;;
    -h|--help) sed -n '2,7p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "Onbekende optie: $arg" >&2; exit 2 ;;
  esac
done

mkdir -p "$ROOT/build/dev"
APP="$("$ROOT/scripts/bundle.sh" debug "$ROOT/build/dev" | tail -1)"
pkill -f "^$APP/Contents/MacOS/Kestrel" 2>/dev/null || true
open -n ${ENV_ARGS[@]+"${ENV_ARGS[@]}"} "$APP"
echo "✓ $APP geopend"
