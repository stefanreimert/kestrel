# Kestrel

Native macOS-app (SwiftUI, macOS 14+) om meerdere Claude Code-sessies tegelijk te beheren: per repo, per git
worktree en per sessie. Open source onder de MIT-licentie (`LICENSE`); ieder bouwt de app zelf.

Lees eerst:

1. `docs/SPEC.md` — de spec. Begin bij de sectie **Besluiten**: die gaat voor op alles. De stand per fase staat
   onder **Bouwplan**; wat er per versie is veranderd in `CHANGELOG.md`. Hoe fasen 1–10 zijn gebouwd staat in
   `docs/GESCHIEDENIS.md`; lees dat alleen als je de achtergrond nodig hebt.
2. `docs/NOTES.md` — geverifieerde feiten over de `claude`-CLI (flags, events, antwoordformaten).
3. `docs/design/` — de schermontwerpen als HTML, licht en donker (zie de README daar).

Staat er in code of docs "(PLAN, …)", dan verwijst dat naar het bouwplan, dat niet meer in de repository staat.

## Kern van de architectuur

- De app start per sessie de `claude`-CLI van de gebruiker (Homebrew) met stream-json in/uit, `cwd` = worktree.
  Geen Agent SDK, geen Node.
- Approvals, vragen en plannen lopen over stdin/stdout van hetzelfde `claude`-proces
  (`--permission-prompt-tool stdio`, `control_request`/`control_response`). Geen apart MCP-programma.
- Git-werk via `git` en `gh`. Opslag in SQLite met migraties en een back-up vóór elke migratie.

## Regels

- Volg de spec. Is iets onduidelijk of wil je afwijken: vraag het eerst, en werk daarna **Besluiten** in
  `docs/SPEC.md` bij.
- Controleer aannames over de `claude`-CLI (`claude --help`, docs op code.claude.com) en leg ze vast in
  `docs/NOTES.md` voordat je erop bouwt.
- Processen altijd starten met een argumentenlijst, nooit via een shell-string met invoer. Uitzondering: het
  setup-script van een repo, dat de gebruiker zelf invult.
- Onderbreken met een `interrupt` op stdin; stoppen met SIGINT, nooit met SIGTERM.
- Een worktree met niet-gecommitte wijzigingen wordt nooit automatisch verwijderd.
- Hooks en MCP-servers van een repo pas gebruiken nadat de gebruiker de repo heeft vertrouwd.
- Geen secrets in bestanden, logs of tests. Kestrel bewaart geen Claude-login.
- Parse de stream-json-output tolerant: onbekende events en velden overslaan, nooit crashen.
- UI-teksten in het Nederlands én het Engels. Schrijf de Nederlandse tekst in de code (dat is de sleutel): in
  SwiftUI als letterlijke tekst of `String(localized:)`, in Core met `localized("…")`. Zet de Engelse vertaling
  in de String Catalog van het target (`app/Sources/<target>/Resources/Localizable.xcstrings`);
  `scripts/sync-strings.sh` vindt nieuwe teksten en `LocalizationTests` eist voor elke tekst een vertaling.
- Code, identifiers, commits en PR's in het Engels.
- Native macOS-stijl met systeemkleuren, zodat licht en donker vanzelf werken.

## Testen

- Logica zit in `KestrelCore` en heeft tests. UI-code blijft dun.
- Sessietests gebruiken een nep-`claude` (een script dat opgenomen stream-json uit `app/Tests/Fixtures/`
  afspeelt), zodat tests geen tokens kosten.
- Core-teksten zijn in tests Nederlands (`Localization.language` blijft `nl`); zet die taal niet in een test,
  maar gebruik `Localization.string(_:language:)`.
- Echte proefruns met de CLI alleen in tijdelijke mappen, met korte prompts en een klein model (`--model haiku`).

## Werkafspraken

- Per fase uit het bouwplan een branch (`fase-1-fundament`, …), kleine commits en een PR via `gh`.
- Na elke fase: `swift build` en `swift test` groen, `scripts/lint.sh` zonder bevindingen, `scripts/install.sh` werkt,
  `CHANGELOG.md` bijgewerkt, fase afgevinkt in `docs/SPEC.md`. Dan stoppen en de gebruiker laten
  testen.
- Na akkoord: mergen en taggen (`v0.1.0` na fase 1, `v0.2.0` na fase 2, …).
- Houd de commando's hieronder actueel.

## Commando's

Vanuit de root van de repo:

```bash
swift build --package-path app                 # bouwen (debug)
swift test --package-path app                  # alle tests
scripts/dev.sh                                 # debug-bundel bouwen en openen
scripts/dev.sh --temp-data                     # idem, met een lege database in /tmp
scripts/install.sh                             # release bouwen, naar /Applications, openen
scripts/bootstrap.sh                           # nieuwe Mac: tools, logins, kloon en install.sh in één keer
scripts/sync-strings.sh                        # nieuwe teksten in de String Catalogs zetten en vertalingen controleren
scripts/lint.sh                                # swift format lint met de regels uit .swift-format (niet de opmaak)
scripts/release.sh 0.10.0                      # tag v0.10.0 maken en pushen (op main, na de merge)
KESTREL_INSTALL_DIR=/tmp/x scripts/install.sh --no-open   # installatiescript proberen zonder /Applications
```

- CI (`.github/workflows/ci.yml`) draait bij elke PR met code en op `main` `scripts/lint.sh`, `swift build` en
  `swift test`, met Xcode 27.2. Een PR met alleen docs slaat hem over. Zet je een lint-regel uit in `.swift-format`,
  noem dan in `scripts/lint.sh` waarom.
- `scripts/bundle.sh <debug|release> <map>` maakt `Kestrel.app` (Info.plist uit `VERSION`, ad-hoc
  gesigneerd); `dev.sh`, `install.sh` en de updater in de app gebruiken het. `KESTREL_SOURCE` (bronmap voor
  updates) en `KESTREL_BUNDLE_ID` (bijv. een eigen id voor een proefinstallatie) sturen het.
- Updates proberen zonder je eigen app: installeer uit een kloon met tags in een tijdelijke map, met
  `KESTREL_INSTALL_DIR`, `KESTREL_BUNDLE_ID` en open met `open --env KESTREL_SUPPORT_DIR=…`.
- `scripts/make-icon.sh` maakt `app/Resources/AppIcon.icns` (en een PNG van 1024 px) uit
  `docs/logo/kestrel-icon.svg` en, tot en met 32 px, `kestrel-icon-small.svg`. Draai het na een wijziging
  aan het logo en commit het resultaat.
- De app in het Engels proberen zonder je instelling te veranderen: `open <app> --args -AppleLanguages '(en)'`
  (een startargument wordt niet bewaard; Instellingen toont dan wel de herstart-melding).
- `KESTREL_SUPPORT_DIR` laat de app een andere datamap gebruiken dan
  `~/Library/Application Support/Kestrel`.
- `KESTREL_GH` laat de app een andere `gh` gebruiken, bijv. een nep-`gh` die uit bestanden antwoordt, om
  commit, PR, CI en opruimen na merge te proberen zonder GitHub (`open --env KESTREL_GH=… <app>`).
- Release: na het mergen van een fase op `main` `scripts/release.sh <versie>`. Heeft `CHANGELOG.md` de sectie al
  (de PR zet `VERSION` en schrijft die), dan maakt het alleen de tag en pusht die; anders maakt het met
  `--title "…"` van `[Unreleased]` de sectie. `--no-push` en `--skip-tests` om te proberen.
