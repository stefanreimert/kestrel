#!/bin/bash
# Sets up Kestrel on a Mac in one go: the Xcode Command Line Tools, Homebrew, Claude Code and gh (each only when
# missing), the logins of gh and Claude Code, a clone of the repository, and then scripts/install.sh.
#
#   bash -c "$(curl -fsSL https://raw.githubusercontent.com/stefanreimert/kestrel/main/scripts/bootstrap.sh)"
#   scripts/bootstrap.sh [--no-open]
#
# Running it again updates the clone (git pull) and installs again. --no-open goes to install.sh.
# KESTREL_DIR: where the clone goes (default ~/Developer/kestrel). KESTREL_REPO: the GitHub repository (default
# stefanreimert/kestrel). KESTREL_INSTALL_DIR and KESTREL_BUNDLE_ID go to install.sh.
#
# Runs on the bash that comes with macOS (3.2): no mapfile, no associative arrays, careful with empty arrays.
set -euo pipefail

REPO="${KESTREL_REPO:-stefanreimert/kestrel}"
DIR="${KESTREL_DIR:-$HOME/Developer/kestrel}"
INTERACTIVE=0
if [ -t 0 ] && [ -t 1 ]; then INTERACTIVE=1; fi

INSTALL_ARGS=()
for arg in "$@"; do
  case "$arg" in
    --no-open) INSTALL_ARGS+=("$arg") ;;
    -h|--help)
      if [ -f "${BASH_SOURCE[0]:-}" ]; then sed -n '2,11p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
      else echo "Installeert Kestrel. Optie: --no-open. Zie docs/INSTALL.md."; fi
      exit 0 ;;
    *) echo "Onbekende optie: $arg" >&2; exit 2 ;;
  esac
done

export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"

step() { printf '\n→ %s\n' "$*"; }
ok() { echo "✓ $*"; }
warn() { echo "! $*" >&2; }
fail() { echo "✗ $*" >&2; exit 1; }
have() { command -v "$1" >/dev/null 2>&1; }
brew_path() {
  local candidate
  for candidate in /opt/homebrew/bin/brew /usr/local/bin/brew; do
    if [ -x "$candidate" ]; then echo "$candidate"; return; fi
  done
  command -v brew 2>/dev/null || true
}
# Yes unless the answer starts with n. Only asked in a terminal.
confirm() {
  local answer
  printf '%s [J/n] ' "$1"
  read -r answer || answer=n
  case "$answer" in [nN]*) return 1 ;; *) return 0 ;; esac
}

# 1. This Mac
[ "$(uname -s)" = Darwin ] || fail "Kestrel is een app voor macOS."
MACOS="$(sw_vers -productVersion)"
[ "${MACOS%%.*}" -ge 14 ] || fail "Kestrel heeft macOS 14 of nieuwer nodig; deze Mac heeft $MACOS."
ok "macOS $MACOS"

# 2. What is missing
MISSING=()
xcode-select -p >/dev/null 2>&1 || MISSING+=("de Xcode Command Line Tools")
NEED_BREW=0
if ! have claude || ! have gh; then
  NEED_BREW=1
  [ -n "$(brew_path)" ] || MISSING+=("Homebrew (brew.sh)")
fi
have claude || MISSING+=("Claude Code (brew install --cask claude-code)")
have gh || MISSING+=("GitHub CLI (brew install gh)")

if [ ${#MISSING[@]} -gt 0 ]; then
  echo "Nog niet op deze Mac:"
  for item in "${MISSING[@]}"; do echo "  • $item"; done
  [ "$INTERACTIVE" = 1 ] || fail "Draai dit script in Terminal: het installeert deze en vraagt soms je wachtwoord."
  confirm "Installeren?" || fail "Gestopt; er is niets veranderd."
fi

# 3. Tools
if ! xcode-select -p >/dev/null 2>&1; then
  step "Xcode Command Line Tools installeren"
  xcode-select --install >/dev/null 2>&1 || true
  echo "  macOS opent een venster: kies Installeren. Het script wacht tot het klaar is (vaak 5 tot 15 minuten)."
  waited=0
  until xcode-select -p >/dev/null 2>&1; do
    sleep 5
    waited=$((waited + 5))
    [ "$waited" -lt 3600 ] || fail "De Command Line Tools zijn er na een uur nog niet. Draai het script opnieuw als ze klaar zijn."
  done
fi
ok "Xcode Command Line Tools"

if [ "$NEED_BREW" = 1 ]; then
  if [ -z "$(brew_path)" ]; then
    step "Homebrew installeren (vraagt om je wachtwoord)"
    /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
  fi
  BREW="$(brew_path)"
  [ -n "$BREW" ] || fail "Homebrew is niet gevonden. Installeer het via https://brew.sh en draai het script opnieuw."
  eval "$("$BREW" shellenv)"
  ok "Homebrew"
  if ! have claude; then
    step "Claude Code installeren"
    brew install --cask claude-code
  fi
  if ! have gh; then
    step "GitHub CLI installeren"
    brew install gh
  fi
fi
ok "claude $(claude --version 2>/dev/null | head -1)"
ok "gh $(gh --version 2>/dev/null | head -1 | awk '{print $3}')"

# 4. Logins. Kestrel uses them and stores neither.
if ! gh auth status --hostname github.com >/dev/null 2>&1; then
  [ "$INTERACTIVE" = 1 ] || fail "gh is niet ingelogd. Draai: gh auth login"
  step "Inloggen bij GitHub (er opent een browser)"
  gh auth login --hostname github.com --git-protocol https --web
fi
# git itself may then fetch with the gh login: the clone and Kestrel's update check use plain git.
gh auth setup-git --hostname github.com >/dev/null 2>&1 || warn "gh auth setup-git lukte niet; bijwerken vanuit de app kan dan om een login vragen."
ok "GitHub: ingelogd"

# Claude Code's own login (`claude auth login`, the Claude account by default). Checked without API keys from the
# environment, as Kestrel runs it.
claude_logged_in() {
  env -u ANTHROPIC_API_KEY -u ANTHROPIC_AUTH_TOKEN claude auth status 2>/dev/null | grep -q '"loggedIn": *true'
}
if ! claude_logged_in; then
  if [ "$INTERACTIVE" = 1 ]; then
    step "Inloggen bij Claude Code (er opent een browser)"
    env -u ANTHROPIC_API_KEY -u ANTHROPIC_AUTH_TOKEN claude auth login
    claude_logged_in || warn "Claude Code is nog niet ingelogd. Kestrel vraagt het bij de eerste start opnieuw."
  else
    warn "Claude Code is niet ingelogd. Draai: claude auth login"
  fi
fi
claude_logged_in && ok "Claude: ingelogd"

# 5. The source. Kestrel keeps using this folder: it checks it for updates and builds new versions from it.
case "$DIR" in
  "$HOME/Documents"*|"$HOME/Desktop"*|"$HOME/Downloads"*)
    warn "$DIR staat in een map die macOS beschermt; bij elke update vraagt macOS dan om toestemming. Kies liever een andere met KESTREL_DIR=…" ;;
esac
if [ -d "$DIR/.git" ]; then
  [ -f "$DIR/scripts/install.sh" ] || fail "$DIR is een git-repo, maar niet van Kestrel. Kies een andere map met KESTREL_DIR=…"
  step "Bijwerken: $DIR"
  git -C "$DIR" pull --ff-only --quiet \
    || fail "Bijwerken van $DIR lukt niet (eigen wijzigingen of een andere branch?). Los dat op en draai het script opnieuw."
elif [ -e "$DIR" ] && [ -n "$(ls -A "$DIR" 2>/dev/null)" ]; then
  fail "$DIR bestaat al en is geen kloon van Kestrel. Kies een andere map met KESTREL_DIR=…"
else
  step "Klonen: $REPO → $DIR"
  mkdir -p "$(dirname "$DIR")"
  gh repo clone "$REPO" "$DIR" -- --quiet
fi
ok "Bron: $DIR ($(git -C "$DIR" describe --tags --always 2>/dev/null))"

# 6. Build and install.
step "Kestrel bouwen en installeren (de eerste keer een paar minuten)"
exec "$DIR/scripts/install.sh" ${INSTALL_ARGS[@]+"${INSTALL_ARGS[@]}"}
