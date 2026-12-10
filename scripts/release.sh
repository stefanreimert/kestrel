#!/bin/bash
# Makes a release: VERSION, the CHANGELOG.md section, an annotated tag v<version>, and pushes them.
#
#   scripts/release.sh <version> [--title "Titel"] [--summary "korte samenvatting"] [--no-push] [--skip-tests]
#
# Run it on main after the PR of the phase is merged. Two ways:
#   - The PR already set VERSION and wrote "## [<version>] - Titel" in CHANGELOG.md: the script only tags and pushes
#     the tag.
#   - Otherwise it sets VERSION, turns the lines under "## [Unreleased]" into "## [<version>] - <title>" (needs
#     --title), commits "Release v<version>", tags and pushes main and the tag.
# It refuses when the working tree is not clean, HEAD is not main or not equal to origin/main, the version is not
# x.y.z or lower than VERSION, or the tag exists here or on origin. Kestrel's updater (channel Releases) picks up
# the new tag at its next check.
#
#   KESTREL_RELEASE_REMOTE   remote to check and push to (default: origin)
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
REMOTE="${KESTREL_RELEASE_REMOTE:-origin}"

fail() { echo "✗ $*" >&2; exit 1; }
info() { echo "→ $*" >&2; }

version=""
title=""
summary=""
push=1
tests=1
while [ $# -gt 0 ]; do
  case "$1" in
    --title) [ $# -ge 2 ] || fail "--title heeft een tekst nodig"; title="$2"; shift 2 ;;
    --summary) [ $# -ge 2 ] || fail "--summary heeft een tekst nodig"; summary="$2"; shift 2 ;;
    --no-push) push=0; shift ;;
    --skip-tests) tests=0; shift ;;
    -h|--help) sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    -*) fail "Onbekende optie: $1" ;;
    *) [ -z "$version" ] || fail "Eén versie tegelijk"; version="$1"; shift ;;
  esac
done
[ -n "$version" ] || fail "Gebruik: scripts/release.sh <versie> [--title \"Titel\"] [--summary \"…\"] [--no-push] [--skip-tests]"
version="${version#v}"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "Versie moet x.y.z zijn, niet $version"
tag="v$version"

cd "$ROOT"
branch="$(git symbolic-ref --quiet --short HEAD || true)"
[ "$branch" = "main" ] || fail "Niet op main (nu: ${branch:-detached HEAD}). Merge de PR en ga naar main."
[ -z "$(git status --porcelain)" ] || fail "De werkmap is niet schoon. Commit of stash eerst."

info "Ophalen van $REMOTE…"
git fetch --quiet --tags "$REMOTE" main
[ "$(git rev-parse HEAD)" = "$(git rev-parse "$REMOTE/main")" ] \
  || fail "main is niet gelijk aan $REMOTE/main. Pull of push eerst."
if git rev-parse -q --verify "refs/tags/$tag" >/dev/null; then fail "Tag $tag bestaat al."; fi
[ -z "$(git ls-remote --tags "$REMOTE" "refs/tags/$tag")" ] || fail "Tag $tag bestaat al op $REMOTE."

current="$(tr -d '[:space:]' < VERSION)"
lowest="$(printf '%s\n%s\n' "$current" "$version" | sort -t. -k1,1n -k2,2n -k3,3n | head -1)"
[ "$lowest" = "$current" ] || fail "$version is lager dan VERSION ($current)."

# The section of this version in CHANGELOG.md: "## [0.10.0] - Titel".
heading="$(grep -E "^## \[$(printf '%s' "$version" | sed 's/\./\\./g')\]" CHANGELOG.md | head -1 || true)"
changed=0
if [ -n "$heading" ]; then
  section_title="$(printf '%s' "$heading" | sed -E 's/^## \[[^]]*\]( - )?//')"
  [ -z "$title" ] || [ "$title" = "$section_title" ] \
    || fail "CHANGELOG.md noemt $version al \"$section_title\", niet \"$title\"."
  title="$section_title"
  # Lines left under [Unreleased] would not be in this release.
  unreleased="$(awk '/^## \[Unreleased\]/{on=1; next} /^## \[/{on=0} on && NF' CHANGELOG.md)"
  [ -z "$unreleased" ] || echo "! Onder [Unreleased] staan nog regels; die horen niet bij $tag." >&2
else
  [ -n "$title" ] || fail "CHANGELOG.md heeft nog geen sectie [$version]; geef --title om [Unreleased] daarvan te maken."
  grep -q '^## \[Unreleased\]' CHANGELOG.md || fail "CHANGELOG.md heeft geen sectie [Unreleased]."
  unreleased="$(awk '/^## \[Unreleased\]/{on=1; next} /^## \[/{on=0} on && NF' CHANGELOG.md)"
  [ -n "$unreleased" ] || fail "[Unreleased] in CHANGELOG.md is leeg: niets om uit te brengen."
  RELEASE_HEADING="## [$version] - $title" perl -0pi -e 's/^## \[Unreleased\]\n/## [Unreleased]\n\n$ENV{RELEASE_HEADING}\n/m' CHANGELOG.md
  changed=1
fi
if [ "$current" != "$version" ]; then
  printf '%s\n' "$version" > VERSION
  changed=1
fi

if [ "$tests" = 1 ]; then
  info "Bouwen en testen…"
  swift build --package-path app >&2 || { git checkout -- VERSION CHANGELOG.md; fail "Bouwen mislukt; niets veranderd."; }
  swift test --package-path app >&2 || { git checkout -- VERSION CHANGELOG.md; fail "Tests mislukt; niets veranderd."; }
fi

if [ "$changed" = 1 ]; then
  git add VERSION CHANGELOG.md
  git commit --quiet -m "Release $tag"
  info "Commit: Release $tag"
fi
message="Kestrel $version: $title"
[ -z "$summary" ] || message="$message – $summary"
git tag -a "$tag" -m "$message"
info "Tag: $tag ($message)"

if [ "$push" = 1 ]; then
  [ "$changed" = 0 ] || git push --quiet "$REMOTE" main
  git push --quiet "$REMOTE" "$tag"
  echo "✓ $tag staat op $REMOTE. Kestrel ziet hem bij de volgende controle (Instellingen › Updates)." >&2
else
  echo "✓ $tag gemaakt, niet gepusht. Push met: git push $REMOTE main $tag" >&2
fi
