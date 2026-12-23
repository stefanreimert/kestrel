# Installing Kestrel

Kestrel is a native macOS app for running several Claude Code agents at once. You build it yourself from this
repository on your own Mac, and it runs the Claude Code you installed and logged in to yourself. There is no
download, account or server: the install script compiles the app, puts it in `/Applications` and opens it.

The whole install takes about 10 minutes, most of it the first build.

- [Quick install](#quick-install)
- [What you need](#what-you-need)
- [1. Install the tools](#1-install-the-tools)
- [2. Log in to Claude Code and GitHub](#2-log-in-to-claude-code-and-github)
- [3. Get the source](#3-get-the-source)
- [4. Build and install](#4-build-and-install)
- [5. First start](#5-first-start)
- [Updating](#updating)
- [Going back to an earlier version](#going-back-to-an-earlier-version)
- [Uninstalling](#uninstalling)
- [Troubleshooting](#troubleshooting)

## Quick install

Open Terminal and run:

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/stefanreimert/kestrel/main/scripts/bootstrap.sh)"
```

The script does the steps below for you:
- It installs what is missing: the Xcode Command Line Tools, Homebrew, Claude Code and the GitHub CLI. It lists
  them and asks first; Homebrew asks for your Mac password.
- It opens your browser to log in to GitHub and to Claude Code.
- It clones Kestrel to `~/Developer/kestrel`, then builds and installs it.

Run it again later to update Kestrel. To put the clone somewhere else, start it with
`KESTREL_DIR=~/somewhere/kestrel` in front. If you'd rather see each step, follow the rest of this guide: it does
the same by hand.

## What you need

| | |
| --- | --- |
| **Mac** | macOS 14 Sonoma or newer. Kestrel is developed and tested on Apple silicon. |
| **Claude** | Claude Code, logged in with your Claude account. How you log in and use it is up to you, under Anthropic's terms. Kestrel has no login of its own and never sees or stores yours. |
| **Claude Code** | The `claude` command line tool, installed with Homebrew. |
| **Developer tools** | The Xcode Command Line Tools (Swift 6, `git`). Full Xcode isn't needed. |
| **GitHub CLI** | `gh`, logged in. Kestrel uses it to open pull requests and follow their checks. |
| **Homebrew** | To install Claude Code and `gh`. See [brew.sh](https://brew.sh). |

## 1. Install the tools

Open Terminal and install the Command Line Tools if you don't have them yet:

```bash
xcode-select --install
```

Then install Claude Code and the GitHub CLI with Homebrew:

```bash
brew install --cask claude-code
```

```bash
brew install gh
```

## 2. Log in to Claude Code and GitHub

Start Claude Code once and log in with your Claude account. Type `/login` if it doesn't ask by itself, then close it
with `/exit`:

```bash
claude
```

Log in to GitHub:

```bash
gh auth login
```

> [!NOTE]
> Kestrel runs Claude Code with the login you gave it. If `ANTHROPIC_API_KEY` is set in your shell, Kestrel
> leaves it out of the agents' environment, so your agents never bill an API key by accident.

## 3. Get the source

Clone the repository to a folder where it can stay. Kestrel keeps using this folder: the app checks it for
updates and builds new versions from it.

```bash
git clone https://github.com/stefanreimert/kestrel.git ~/Developer/kestrel
```

> [!TIP]
> Avoid `~/Documents`, `~/Desktop` and `~/Downloads`. macOS protects those folders and would ask for permission
> each time Kestrel updates itself.

## 4. Build and install

Run the install script from the clone:

```bash
~/Developer/kestrel/scripts/install.sh
```

The script:

1. checks that `swift`, `git`, `claude` and `gh` are there, and tells you what is missing;
2. builds a release version of Kestrel in `build/` inside the clone (the first build takes a few minutes);
3. puts `Kestrel.app` in `/Applications`, keeping the version it replaces;
4. opens Kestrel.

Because you build the app on your own Mac, macOS opens it without an "unidentified developer" warning.

## 5. First start

Kestrel opens with a short checklist. It checks Claude Code and its login, `git`, `gh` and its login, and runs a
small test with Claude Code. Fix anything it marks there; *Open Terminal* opens the right command for you.

Then add your first project: a name, and one or more git repositories from your Mac. From there:

- **+ next to a project** starts a new agent. Each agent gets its own git worktree, branch and port, so agents
  never get in each other's way.
- **For you**, at the top of the window, lists every question or approval an agent waits for. **J** opens the
  next one.
- **⌘K** searches agents, projects, branches and pull requests.
- **⌘2** shows usage: estimated cost or tokens per day, per project and per agent.

A few defaults worth knowing:

- Agents run in Claude Code's **auto mode**. Questions and plans still come to you as cards.
- Agents and project chats can use your **claude.ai connectors and MCP servers**, as in the terminal. Sign in to them
  in Settings › Connections, or on the card an agent shows when it needs one. A project chat asks you before it
  changes something with one; choose **Always allow** to stop it asking.
- **Add an MCP server** in Settings › Connections › *Add server…*: paste what its maker gives, such as a line with
  `claude mcp add` or JSON, for all your projects or for one repository. Claude Code keeps it, so your terminal has it
  too, and the other way around.
- A repository's own **hooks and MCP servers** are only used after you trust that repository (**Trust…** on the
  repository's page, or when you add it). Your own connections do work there, but Kestrel asks you about each action.
- At most **6 agents** run at once; more wait in a queue. Subagents don't count. Change this in Settings › Agents.
- Near your plan's **5-hour limit**, Kestrel warns you at 80% and starts no new agents from 95%.
- Kestrel speaks **English and Dutch**. It follows your Mac's language; change it in Settings › General.

![Kestrel with a tree of agents on the left, an agent asking a question in the middle, and its subagents, dev server and pull request on the right](images/kestrel.png)

## Updating

Kestrel checks the clone for new releases when it starts and every 6 hours after that. When there is one, you get a
notification, and **Settings › Updates** shows what's new with an **Update** button. Kestrel builds the new version
next to the running app (if the build fails, nothing changes) and restarts as soon as all agents are done.
**Restart Now** does it at once: running agents stop cleanly and resume after the restart.

You can also update by hand. Quit Kestrel (⌘Q), then:

```bash
git -C ~/Developer/kestrel pull
```

```bash
~/Developer/kestrel/scripts/install.sh
```

To update Claude Code itself, use Settings › Updates, or `brew upgrade --cask claude-code`.

## Going back to an earlier version

Kestrel doesn't keep earlier versions. To go back, quit Kestrel (⌘Q) and build an older release from your clone:

```bash
git -C ~/Developer/kestrel checkout v0.13.2
```

```bash
~/Developer/kestrel/scripts/install.sh
```

Your data stays as it is: an older version opens a newer database. To return to the newest version, run
`git -C ~/Developer/kestrel checkout main` and the install script again. Kestrel also backs up its database before
each update and each change to its structure, in `~/Library/Application Support/Kestrel/backups/`, and keeps the ten
newest backups.

## Uninstalling

1. Quit Kestrel (⌘Q).
2. Move `/Applications/Kestrel.app` to the Trash.
3. To remove your data too: delete `~/Library/Application Support/Kestrel`. This holds Kestrel's database and
   backups; your repositories and Claude Code are not touched.
4. Delete the clone, for example `~/Developer/kestrel`.

> [!IMPORTANT]
> The worktrees of your agents live in the worktree folder (`~/.worktrees` unless you changed it in Settings ›
> General). Kestrel never removes a worktree that has uncommitted changes, so check that folder for work you want to
> keep before you delete it.

## Troubleshooting

| What you see | What to do |
| --- | --- |
| `De Xcode Command Line Tools ontbreken` or `swift is niet gevonden` | Run `xcode-select --install`, then the install script again. |
| `Kestrel draait nog` | Quit Kestrel (⌘Q) and run the install script again. |
| `claude is niet gevonden` | Run `brew install --cask claude-code`. If you installed Claude Code another way, choose it with **Connect and Test…** in Settings › Updates. |
| Agents don't start, or the checklist says you're not logged in | Run `claude` in Terminal and log in, then go back to Kestrel. |
| Kestrel can't open pull requests | Run `gh auth login` and check with `gh auth status`. |
| The update check says it can't fetch | Check your internet connection. The clone needs to reach GitHub: `git -C ~/Developer/kestrel fetch` shows the error. |
| Kestrel quit unexpectedly | Open Kestrel again and choose **View** in the strip at the top, or find the report in Settings › Updates. **Report on GitHub…** opens a filled-in issue in your browser; nothing is sent until you submit it. |
| macOS asks for access to Documents during an update | The clone is under `~/Documents`. Allow it, or move the clone elsewhere and run the install script from the new place. |

The messages of the install script are in Dutch, like the rest of the source; the app itself is in English and
Dutch.
