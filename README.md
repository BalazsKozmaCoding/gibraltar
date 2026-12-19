<img src="docs/img/logo.svg" alt="gibraltar logo: the Rock of Gibraltar" width="112">

# ai-sysaudit · Project Gibraltar

<sub>(**[AI transparency](https://github.com/BalazsKozmaCoding/ai-transparency):** proposed by <img src="docs/img/transparency/human.svg" alt="human" align="absmiddle"> · drafted by <img src="docs/img/transparency/ai.svg" alt="AI" align="absmiddle"> · reviewed by <img src="docs/img/transparency/human.svg" alt="human" align="absmiddle"> · approved by <img src="docs/img/transparency/human.svg" alt="human" align="absmiddle"> at [`v0.1`](https://github.com/BalazsKozmaCoding/gibraltar/compare/v0.1...main))</sub>

With this tool, the changes your coding agent makes to your machine outside a repo become recorded
changesets that you can look up, apply again on a new machine and, in most cases, undo.

Inside a repository, git records what an agent changed. Changes to the machine itself (installed
programs, background services, desktop settings, configuration files) have no such record, so later
it is hard to tell what was changed, why, and how to undo it. With gibraltar, each such change is a
**changeset**: a recorded change that can be applied again on a new machine and, in most cases,
undone. A journal records every apply and undo: when it happened, and who ran it, you or a Claude
Code session. For a session it records its id, so you can find the conversation.

Each changeset is applied on top of the previous ones, in order, on a single machine: a laptop, a
workstation, a virtual machine or a home server.

The name comes from the Strait of Gibraltar: every ship that sails between the Atlantic Ocean and
the Mediterranean Sea passes through it, where it can be seen. In the same way, every change the AI agent
makes to the machine has to go through gibraltar: the agent writes the change down in a numbered
folder and runs it through gibraltar, which records it in the journal.

## Using gibraltar (for humans)

### Example: battery drain during sleep

Your laptop loses a lot of battery while it sleeps. You ask your coding agent to fix it: the
laptop should use deep sleep, which is set in a system settings file. The agent does not write that
file directly; it writes a changeset and applies it. The battery drain is gone.

If later the lid no longer wakes the laptop, you ask the agent what changed lately. It finds
this changeset and takes it back.

Changesets stack up in the order they were applied, and only the top of the stack changes, so the
history always shows what happened when. The newest changeset can be undone directly. An older one,
like this changeset a week later, is taken back by a new changeset on top that undoes it. How it works:
[Undo and changing a changeset](docs/undo-and-changes.md).

The changeset is a folder, filed under the day it was made:

```text
2026/2026-03-09/0012-deep-sleep/
  step.conf    what the changeset changes and why
  up.sh        the commands that make the change
  down.sh      the commands that undo it
  README.md    notes, if there is more to say
```

Its files are in this repository:
[example/2026/2026-03-09/0012-deep-sleep/](example/2026/2026-03-09/0012-deep-sleep/).

This is a real changeset: the battery drain needed to be fixed on the author's laptop.

### Install

Your coding agent can do it. Point it to this README, for example: "Install gibraltar, for details
check https://github.com/BalazsKozmaCoding/gibraltar". It will suggest keeping the changesets in
`gibraltar-records`, next to the tool; say yes, or name another folder. The details for the agent
are in [Installing gibraltar](#installing-gibraltar).

### Asking about the gibraltar changesets

Ask your coding agent in plain words, for example "what did we change on this machine last
week?". It looks it up in the gibraltar changesets.

In Claude Code and OpenCode you can also use the `/gib` skill (also `/gibraltar`). Some useful
commands:

| Ask | What you get |
|---|---|
| `/gib` | the list of its commands |
| `/gib explain` | what the latest changeset does, line by line |
| `/gib recent` | what changed in the last days |
| `/gib find <words>` | the changesets that mention the words |

All commands: [Skills: /gib and /gibraltar](docs/agents.md#skills-gib-and-gibraltar).

### Changesets that need your password

Some changesets change system files, and that needs administrator (root) rights. The agent can't
type your password, so it asks you to apply that changeset yourself in a terminal, for example
`gib apply deep-sleep`. The commands are described in [Commands](#commands), in the part for AI
agents.

### System requirements and footprint

Though the tool itself is designed to be system agnostic, as of today, its code is written with a Linux environment in mind: 
the command and the changesets' scripts are bash, the guard script is written in Python
3 (standard library only), and the guard script assumes Linux standards for changing something in the system. 

Migrating to other operating systems: The core mechanics of gibraltar do not depend on Linux. A reasonably capable AI agent should be able to migrate the toolset to Windows or macOS as well. For example, on Windows machines, the tool could be rewritten based on PowerShell scripts. The tool needs no extra packages and runs nothing in the background.

It does not need a particular coding agent harness (the program the agent runs in). What each one
gets:

| Harness | Rules | Guard | `/gib` skill | Session recorded in the journal |
|---|---|---|---|---|
| Claude Code | yes | yes (a hook) | yes | yes |
| OpenCode | yes | yes (a plugin per project) | yes, as a command | no |
| any other | yes | no | no | no |

The command also works without any agent, from a terminal.

## Making changes with gibraltar (for AI agents)

The rest of this page is for coding agents working on a machine that uses gibraltar (and for a
person who wants to know what is asked of them).

### Installing gibraltar

Installing gibraltar is a change to the machine too, so it is recorded as changesets, starting with the
first one. It needs `git` and `python3` (Arch: `python`). The same steps with every file's content, for Debian,
Fedora and Arch, the check at the end, updating and removing: [Installing and updating](docs/install.md).

1. Ask the user where the data folder should be. Suggest `~/code/gibraltar-records`, next to the
   tool; it should stay private and becomes a git repository. Then:

   ```bash
   git clone https://github.com/BalazsKozmaCoding/gibraltar ~/code/gibraltar
   ~/code/gibraltar/sysaudit init ~/code/gibraltar-records    # or the folder the user named
   ```

   In a terminal, `sysaudit init` without a folder asks the same question itself (Enter accepts
   the suggestion); with no terminal it stops and says to ask the user.

2. First changeset, `~/code/gibraltar/sysaudit new gibraltar-command`: `up.sh` clones the repository if it is
   missing, links the three command names (`sysaudit`, `gib`, `gibraltar`) into `~/.local/bin`
   and runs `sysaudit init` with the data folder; `down.sh` removes the links. Apply it.
3. Next changeset, the rules and the guard: `up.sh` runs `sysaudit guard install` (Claude Code) or
   `sysaudit guard install opencode <project>` (OpenCode, see [Coding agents](docs/agents.md#opencode)),
   `down.sh` the matching `uninstall`. While `~/.local/bin` is not on the PATH, write
   `~/code/gibraltar/sysaudit` instead of `sysaudit`, also in the scripts.
4. Optional changeset: `sysaudit skills install` (`/gib` and `/gibraltar` in Claude Code) and, for
   OpenCode, `sysaudit skills install opencode`; the matching `uninstall` in `down.sh`.
5. Ask the user to end this session and start the agent again: the rules are read when a session
   starts, and only then is the guard sure to work.

On a new machine, `SYSAUDIT_DIR=<data folder> ~/code/gibraltar/sysaudit replay` applies every changeset
again, these included. What the install adds to the machine:
[what the install changes](docs/agents.md#what-the-install-changes).

### What the install adds

The install adds one link per command name in `~/.local/bin`, one setting file
(`~/.config/sysaudit/dir`) and lock files in `$XDG_RUNTIME_DIR`. The agent rules and guard add a
marked block to an instruction file, a hook entry, two skill links and, for OpenCode, two command
files ([details](docs/agents.md#what-the-install-changes)). Everything else is in your data folder.

Tests: `tests/run.sh` (uses temporary folders only).

### The rules

Every change to the machine outside a repo is a changeset. The full rules are in
[`rules/sysaudit.md`](rules/sysaudit.md); `sysaudit rules install` or `sysaudit guard install`
puts them into the agent's instruction file. In short:

1. `sysaudit new <name>`, then fill in `step.conf` (title, why, the exact files in `touches`,
   `reversible`, `sudo`), `up.sh` (safe to run twice) and `down.sh`. Installing or updating a tool
   you develop yourself is a dev change: `sysaudit new --dev <name>`
   ([two sets](docs/changesets.md#two-sets-system-and-dev)).
2. `sysaudit apply <id>`, as a command of its own. Test the undo once: `sysaudit undo <id>`, then
   `sysaudit apply <id>`.
3. A changeset that needs root: write it, then ask the user to run `sysaudit apply <id>` in a terminal.
   An irreversible changeset needs the user's explicit OK before `--irreversible`.
4. Only the top of the stack changes (one stack for system changes, one for dev changes).
   `sysaudit undo <id>` takes back the newest changeset of its set; an older
   one is taken back by a changeset on top, `sysaudit revert <id> "<why>"`
   ([how](docs/undo-and-changes.md#revert-take-back-an-older-changeset)).
5. Never edit `journal.tsv`, an applied changeset, or the data folder's git history. To change the
   newest applied changeset, use `sysaudit amend`; for an older one, a new changeset with `--supersedes`
   ([how](docs/undo-and-changes.md#changing-an-applied-changeset)).
6. A draft another session started is theirs: ask the user before `sysaudit adopt`.

### Commands

The commands `sysaudit`, `gib` and `gibraltar` can be used interchangeably, so people can use
whichever they remember best. The main commands:

| Command | What it does |
|---|---|
| `sysaudit status` | every system changeset: applied, reverted or pending on this machine (`--dev`, `--all`) |
| `sysaudit new <name>` | create the next changeset folder (`--dev` for a dev change) |
| `sysaudit apply <id>` | run the changeset's `up.sh` and record it |
| `sysaudit undo <id>` | take back the newest changeset: run its `down.sh` and record it |
| `sysaudit revert <id> "<why>"` | take back an older changeset with a new changeset on top |
| `sysaudit rewind <id>` | undo everything of its set applied after `<id>`, newest first |
| `sysaudit refile <id> dev\|system "<why>"` | move a changeset to the other set |
| `sysaudit recent [days]` | what changed lately |
| `sysaudit find <words>` | search the changesets |
| `sysaudit show [<id>]` | one changeset in detail, with the session that made it |
| `sysaudit log` | the latest journal entries |
| `sysaudit replay` | apply again every changeset that was applied and not undone, after a reinstall or on a new machine |

`<id>` is the number (`12` or `0012`) or the name (`deep-sleep`). All commands: `sysaudit help` and
[Changesets](docs/changesets.md#all-commands).

### The guard

With the guard installed, a direct change (for example writing a file under `/etc` or enabling a
service) is denied with a message that says to write a changeset. It is a guard rail, not a reason to
look for ways around it. What it stops: [Coding agents](docs/agents.md#what-the-guard-stops).

### Documentation

- [Installing and updating](docs/install.md): the install step by step, updating from an earlier version and what
  is new, removing it.
- [Changesets](docs/changesets.md): the changeset folder, ids, how much goes into one changeset, root and manual changesets,
  all commands.
- [Undo and changing a changeset](docs/undo-and-changes.md): undo, rewind, changing an applied changeset,
  the journal.
- [Coding agents](docs/agents.md): the rules, the guard for Claude Code and OpenCode, the skills,
  several sessions at once.

### Changing this repository

See [AGENTS.md](AGENTS.md).

## License

MIT
