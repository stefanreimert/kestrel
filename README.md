# Kestrel

Een macOS-app om meerdere Claude Code-sessies tegelijk te beheren: repo's koppelen, per taak een git worktree,
sessies, approvals, review en PR's. Alleen voor persoonlijk gebruik, met je eigen Claude-abonnement.

- Spec: [docs/SPEC.md](docs/SPEC.md)
- Afspraken voor Claude Code: [CLAUDE.md](CLAUDE.md)
- Design: [docs/design/](docs/design/)
- Prompts om te bouwen: [docs/START-PROMPT.md](docs/START-PROMPT.md)

## Installeren

```bash
brew install --cask claude-code
brew install gh && gh auth login
claude                                   # één keer inloggen met je abonnement
gh repo clone <jij>/kestrel ~/Developer/kestrel
~/Developer/kestrel/scripts/install.sh  # beschikbaar vanaf fase 1
```
