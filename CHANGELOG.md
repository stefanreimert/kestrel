# Changelog

Alle wijzigingen per versie. Kestrel toont de sectie van een nieuwe versie bij een update.

## [Unreleased]

## [0.1.0] - Fundament

- Repo koppelen vanuit een lokale map of door te klonen van GitHub (`gh`), met per repo een worktree-map,
  setup-script, poortbereik en standaardmodel.
- Vertrouwensstap: Kestrel toont wat de repo meebrengt (CLAUDE.md, hooks, omgevingsvariabelen,
  hulpcommando's, MCP-servers, plugins, agents, skills) en bewaart een vingerafdruk. Wijkt een nieuwe worktree
  daarvan af, dan vraagt de app opnieuw. Vertrouwen kun je later intrekken of opnieuw geven.
- Worktrees aanmaken vanaf `origin/<standaardbranch>` (of een bestaande branch), met een vrije poort en het
  setup-script met live log.
- Repo-overzicht met de hoofd-checkout en worktrees, status, poort en *Opruimen* voor gemergde, schone
  worktrees. Worktree verwijderen weigert bij niet-gecommitte wijzigingen; een niet-gemergde branch blijft staan.
- Instellingen: thema (Systeem, Licht, Donker) en de standaardmap voor worktrees.
- Opslag in SQLite met migraties en een back-up vóór elke migratie.
- `scripts/install.sh` en `scripts/dev.sh`.
- Spec, design, plan, CLI-notities en afspraken voor Claude Code.
