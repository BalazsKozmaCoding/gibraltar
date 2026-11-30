# Coding agents

<sub>(**[AI transparency](https://github.com/BalazsKozmaCoding/ai-transparency):** proposed by <img src="img/transparency/human.svg" alt="human" align="absmiddle"> · drafted by <img src="img/transparency/ai.svg" alt="AI" align="absmiddle"> · reviewed by — · approved by —)</sub>

sysaudit works with any coding agent (harness). Two parts connect it to one:

- **Rules:** a text the agent reads at the start of every session, telling it to make every system
  change a changeset.
- **Guard:** a check before each command or file edit that stops direct system changes and tells
  the agent to write a changeset instead.

What each harness gets:

| Harness | Rules | Guard | `/gib` skill | Session recorded in the journal |
|---|---|---|---|---|
| Claude Code | yes | yes (a hook) | yes | yes |
| OpenCode | yes | yes (a plugin per project) | yes, as a command | no |
| any other | yes | no | no | no |

Rules work with any harness whose instruction file can include them; without a guard, nothing
holds the agent to them. OpenCode's `/` menu lists command files, not skills, so for OpenCode the
skill comes as two commands ([below](#skills-gib-and-gibraltar)).

## What a turn looks like

You ask the agent to back up your documents folder every evening.

1. The agent tries `systemctl --user enable --now backup-docs.timer`. The guard denies it: this
   changes the system outside a repo; make it a changeset.
2. The agent runs `sysaudit new backup-docs` and writes `step.conf`, `up.sh` and `down.sh`. The
   changeset is a draft, so the guard lets these edits through.
3. It runs `sysaudit apply 4` on its own, not chained with other commands. sysaudit checks the
   dependencies, runs `up.sh` and records the action with the agent's session id.
4. It tests the undo once: `sysaudit undo 4`, then `sysaudit apply 4`.

If the changeset needs root, the agent can't type your password: it asks you to run `gib apply <id>`
in a terminal. An irreversible changeset needs your explicit OK before the agent applies it with
`--irreversible`. Afterwards `gib log` shows which session applied the changeset and when, and
`gib show` leads to that conversation.

**Allowed by default, recorded always.** sysaudit does not decide what an agent may change. It
makes every change go through one place, where it is recorded and can be undone. By default the
agent applies its changesets without asking you. To approve each changeset yourself, add Claude Code
permission rules that make `sysaudit apply`, `undo`, `revert`, `rewind`, `mark` and `replay` ask (also the
hidden `up`/`down`, and the `gib` and `gibraltar` forms), for example
`"permissions": {"ask": ["Bash(gib apply *)", …]}` in `~/.claude/settings.json`. Make that a changeset
too.

## Rules

The rules text is [`rules/sysaudit.md`](../rules/sysaudit.md).

```bash
sysaudit rules install [FILE]     # put the rules as a marked block into FILE
sysaudit rules status [FILE]
sysaudit rules uninstall [FILE]   # removes only the block
```

The default FILE is a shared instruction file, `~/.config/agents/AGENTS.md` (or
`$SYSAUDIT_RULES_FILE`). The rest of that file is left alone, so your own rules for all agents can
live there too. Point each agent's instruction file to it; for an agent that can't include
another file, give its own file as FILE.

## Claude Code

```bash
sysaudit guard install      # hook in ~/.claude/settings.json, rules in the shared file,
                            # and a block in ~/.claude/CLAUDE.md that imports them (@path)
sysaudit guard status
sysaudit guard uninstall    # removes the hook and the CLAUDE.md block, keeps the shared file
```

An older install had the full rules in CLAUDE.md; `guard status` reports it as the old format and
`guard install` switches it to the import.

For a second Claude Code profile (another config folder, started with `CLAUDE_CONFIG_DIR`), run
`CLAUDE_CONFIG_DIR=<folder> sysaudit guard install` (and `skills install`).

### Skills: /gib and /gibraltar

```bash
sysaudit skills install     # links the skills into ~/.claude/skills ($CLAUDE_CONFIG_DIR/skills)
sysaudit skills status
sysaudit skills uninstall   # removes only links that point here

sysaudit skills install opencode     # OpenCode: gib.md and gibraltar.md in ~/.config/opencode/commands
sysaudit skills status opencode
sysaudit skills uninstall opencode   # removes only the files it wrote
```

`/gib` (or `/gibraltar`) lets you ask a Claude Code or OpenCode session about the changesets. It only
reads.

| Command | What it does |
|---|---|
| `/gib` | lists these commands |
| `/gib explain [id]` | shows the changeset's `up.sh` and explains each command and option in it; without an id, the current changeset (this session's newest draft, else the newest changeset) |
| `/gib recent [days]`, `find <words>`, `show [id]` | the sysaudit commands of the same name |
| `/gib history [n]` | the last n changesets (default 10) |
| `/gib status` | the sysaudit command of the same name |

The links point into this repository, so a change to a skill takes effect without reinstalling.
OpenCode's commands hold a copy of the skill's text, so OpenCode reads nothing outside the project
to run them. After a change to the skill, run `sysaudit skills install opencode` again;
`sysaudit skills status opencode` says `outdated` until then. `/gib explain` reads the changeset's
`up.sh` in the data folder, so OpenCode asks once for access to that folder.

## OpenCode

```bash
sysaudit guard install opencode [PROJECT]     # plugin in PROJECT/.opencode/plugins/gibraltar.js
sysaudit guard status opencode [PROJECT]      # (default PROJECT: the current folder)
sysaudit guard uninstall opencode [PROJECT]   # removes the plugin if it is gibraltar's
```

The plugin is a file in the project's repo, not a change to the machine. Before each tool call it
passes the call to the same guard as Claude Code's hook (`claude/guard.py`). It finds the guard
through the `gibraltar` or `sysaudit` command on PATH or in `~/.local/bin`, so the file holds no
machine-specific path and can be committed.

OpenCode can't include other files from its instruction files, so put the rules into the
project's own AGENTS.md: `sysaudit rules install <project>/AGENTS.md` (run it again to update).

Limits: the `patch` tool is not checked (its file paths are inside the patch text), and changesets
created from an OpenCode session are recorded as the user's (the session is not recorded).

## What the guard stops

The guard (`claude/guard.py`) denies commands and file edits that change the system outside a
changeset: `apt`, `systemctl enable`, desktop settings, writes to `~/.config`, `/etc` and the settings
of coding agents, and so on. The message tells the agent what to do instead.

**Devices** driven from the machine count too. These `adb` commands are denied outside a changeset:
`install`, `uninstall`, `push`, `reboot`; `shell pm install/uninstall/grant/revoke/clear …`,
`settings put`, `appops set`, `setprop`, `svc`, and file changes under `/sdcard` or `/data`; also
`fastboot` flashing. Reading (`devices`, `mdns`, `connect`, `pair`, `logcat`, `dumpsys`, `getprop`,
`pm list`, `screencap`) and using the device like a person would (`input`, `monkey`, `am start`)
pass. A device changeset's `up.sh` runs the adb command, its `down.sh` undoes it (e.g.
`adb uninstall <package>`), and `touches=` names the device.

**The data folder** is protected too. An agent that tries to edit `journal.tsv`, change an applied
changeset, or rewrite the data folder's git history (`reset --hard`, `commit --amend`, `rebase`,
`push --force` …) is denied and told what to do instead.

**What it does not protect against.** It is a guard rail against mistakes, not a security
boundary. The agent runs as your Unix user and could still change files by a route the guard does
not recognize (a Python one-liner, a script file). What remains is tamper evidence: `status` flags
a changeset whose files changed after it was applied (CHECK `CHANGED`), and git history shows every
change to the journal. Rewriting that history is the remaining way to hide something; a remote
you push to keeps a copy the agent can't rewrite unnoticed.

Known limits: a command that only reads a system file with `cp` is blocked too; adb is recognized
by name or path at the start of a command, not through a variable (`"$ADB" install`); changes made
through tools other than Bash and the file tools are not seen.

`SYSAUDIT_GUARD=off` in a session's environment turns the guard off for that session.

## Several sessions at once

Several agent sessions (and you, in a terminal) can use sysaudit at the same time.

- **Scripts run in parallel.** A short machine-wide lock (`$XDG_RUNTIME_DIR/sysaudit.lock`) covers
  only the bookkeeping before and after a script. `up.sh` and `down.sh` run outside it, so a long
  install does not hold up another session. `new` takes the lock too, so two sessions never get
  the same number.
- **One changeset runs once at a time.** A second `apply` or `undo` of a changeset that is still running is
  refused, and so is an `undo` while a changeset that requires it is being applied. Two different changesets
  that change the same file at the same time are not detected. apt has its own lock; for anything
  else, say in the changeset's README.md that it must not run alongside another.
- **Replay follows the order the changesets really ran**, not their numbers: 0023 may have run before
  0022.
- **A draft belongs to the session that wrote it** (ran `new`, or last `amend`). With the guard
  installed, another Claude Code session may not edit or apply it and is told to ask you. With your
  OK, `sysaudit adopt <id> "<note>"` records the takeover. A session is recognized by its Claude
  Code session id or the desktop app's session id, which stays the same across a restart. Drafts
  you start in a terminal belong to no one.
- **If the data folder moves** while a command runs, the command reads the setting again under the
  lock and records in the new place if the changeset is there.

## What the install changes

On the machine: a marked block in `~/.config/agents/AGENTS.md` (rules); for Claude Code, one hook
entry in `~/.claude/settings.json` and a marked block in `~/.claude/CLAUDE.md` that imports the
rules; with the skills, two links in `~/.claude/skills`, and for OpenCode two command files in
`~/.config/opencode/commands`. With a second Claude Code profile, the
same in its config folder.

These are changes to the machine, so make each a changeset: for example an `up.sh` that runs
`sysaudit skills install` and a `down.sh` that runs `sysaudit skills uninstall`.
