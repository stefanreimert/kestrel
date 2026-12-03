#!/bin/bash
# Brings the String Catalogs up to date with the texts in the code.
#
#   scripts/sync-strings.sh
#
# Builds the package (debug), then runs xcstringstool sync on both catalogs with the strings the compiler
# extracted: new texts are added (Dutch, the key, only), texts that are gone are marked stale. Afterwards the
# Localization tests list every key that still needs an English translation; add it to the catalog
# (app/Sources/<target>/Resources/Localizable.xcstrings, "en" with state "translated") and remove stale keys.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PACKAGE="$ROOT/app"

echo "→ Bouwen…" >&2
swift build --package-path "$PACKAGE" >&2
INTERMEDIATES="$PACKAGE/.build/out/Intermediates.noindex/Kestrel.build/Debug"

sync_target() {
  local target="$1" build_dir="$2"
  local objects="$INTERMEDIATES/$build_dir/Objects-normal/$(uname -m)"
  local catalog="$PACKAGE/Sources/$target/Resources/Localizable.xcstrings"
  local files=() file name
  for file in "$objects"/*.stringsdata; do
    [ -e "$file" ] || continue
    name="$(basename "$file" .stringsdata)"
    # Skip what is left over from a deleted source file; keep SwiftPM's generated sources.
    case "$name" in
      resource_bundle_accessor|GeneratedStringSymbols_*) ;;
      *) [ -n "$(find "$PACKAGE/Sources/$target" -name "$name.swift" -print -quit)" ] || continue ;;
    esac
    files+=("$file")
  done
  if [ ${#files[@]} -eq 0 ]; then
    echo "Geen .stringsdata gevonden in $objects" >&2
    exit 1
  fi
  echo "→ $target: ${#files[@]} bestanden" >&2
  xcrun xcstringstool sync "$catalog" --stringsdata "${files[@]}"
}

sync_target KestrelCore KestrelCore-t.build
sync_target Kestrel Kestrel-p.build

echo "→ Controleren…" >&2
swift test --package-path "$PACKAGE" --filter LocalizationTests
