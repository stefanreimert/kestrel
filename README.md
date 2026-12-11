# Kestrel

Een macOS-app om meerdere Claude Code-agents tegelijk te beheren: per project een boom van agents, elk met een
eigen git worktree, branch en poort; een agent besteedt werk uit aan agents en maakt één PR. Alleen voor persoonlijk gebruik, met je eigen Claude-abonnement.

- Spec: [docs/SPEC.md](docs/SPEC.md)
- Afspraken voor Claude Code: [CLAUDE.md](CLAUDE.md)
- Design: [docs/design/](docs/design/)
- Plan en stand: [docs/PLAN.md](docs/PLAN.md); hoe het tot nu toe gebouwd is: [docs/GESCHIEDENIS.md](docs/GESCHIEDENIS.md)

## Installeren

```bash
brew install --cask claude-code
brew install gh && gh auth login
claude                                   # één keer inloggen met je abonnement
gh repo clone <jij>/kestrel ~/Developer/kestrel
~/Developer/kestrel/scripts/install.sh
```
