# Kestrel

A native macOS app for running several Claude Code agents at once.

Per project, Kestrel shows a tree of agents. Each agent works in its own git worktree, branch and port, so agents
never get in each other's way. An agent can hand work to other agents and brings it together in one pull request.
Questions, plans and approvals from every agent come together in one place, *For you*. Kestrel runs the Claude Code
you installed and logged in to yourself; it has no server, no account and no login of its own.

![Kestrel with a tree of agents on the left, an agent asking a question in the middle, and its subagents, dev server and pull request on the right](docs/images/kestrel.png)

## What it does

- **A tree per project**: main agents, the agents they delegate to, and Claude's own subagents, each with its
  state, model and what it's doing now.
- **For you**: every question, plan and approval that waits for you, with the recommended answer first.
- **One worktree per agent**, with its own branch and port, a terminal and a dev server.
- **Pull requests** via `gh`, with their checks, and cleanup after the merge.
- **Oversight**: Kestrel notices an agent that's stuck on the same error, two main agents changing the same files,
  a context that's almost full, or an agent that's been quiet for long.
- **Usage**: estimated cost or tokens per day, per project and per agent, and your plan's 5-hour and weekly limits.
- **Updates itself** from your clone of this repository.
- In **English and Dutch**, light and dark.

## Install

You need macOS 14 or newer and Claude Code. In Terminal:

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/stefanreimert/kestrel/main/scripts/bootstrap.sh)"
```

The script installs what is missing (the Xcode Command Line Tools, Homebrew, Claude Code and the GitHub CLI), asks
you to log in to GitHub and to Claude Code, then builds Kestrel on your Mac, puts it in `/Applications` and opens it. See
**[docs/INSTALL.md](docs/INSTALL.md)** for the full guide: the tools, logging in, the first start, updating,
going back to an earlier version, uninstalling and troubleshooting.

## For developers

```bash
swift build --package-path app
```

```bash
swift test --package-path app
```

`scripts/dev.sh` builds and opens a debug version; `scripts/dev.sh --temp-data` does the same with an empty
database in `/tmp`. The project's own documents are in Dutch:

- [docs/SPEC.md](docs/SPEC.md): the specification, starting with the decisions (*Besluiten*).
- [docs/PLAN.md](docs/PLAN.md): the plan and where it stands; [docs/GESCHIEDENIS.md](docs/GESCHIEDENIS.md): how
  it was built so far.
- [docs/NOTES.md](docs/NOTES.md): verified facts about the `claude` CLI.
- [docs/design/](docs/design/): the screen designs, light and dark.
- [CLAUDE.md](CLAUDE.md): the working agreements for Claude Code.
- [CHANGELOG.md](CHANGELOG.md): what changed per version.

## License

Kestrel is released under the [MIT License](LICENSE).

Claude Code is Anthropic's software and comes with Anthropic's own terms. Kestrel doesn't include it: it runs the
`claude` you installed yourself, with your own login. How you log in to Claude Code and use it is up to you, under
Anthropic's terms.
