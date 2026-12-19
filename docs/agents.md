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
changeset: packages (`apt`, `dnf`, `rpm`, `pacman`, `zypper`, `snap`, `flatpak`), `systemctl enable`, desktop
settings, writes to `~/.config`, `~/.local`, `/etc` and the settings of coding agents, and so on. A path kept in a
variable counts too (`t=~/.local/bin/x; ln -s y "$t"`). The message says that nothing was run, why, and
what to do instead.

**Reading is not a change.** What `cp`, `ln`, `install` and `rsync` only read may be anywhere
(`cp ~/.config/x /tmp`), unless the copy lands on a protected file (`cp /etc/skel/.bashrc ~/`). A changeset's `up.sh`
may be shown, searched or checked with `bash -n`, and a program's name looked up (`command -v useradd`).

**Text in a command is not a command.** A here-document that only goes to a file, the message of a
`git commit`, `merge` or `tag`, what `grep` searches for, what `echo` prints on the screen, the script of
`sed -i` and a sentence given to `gh` or `claude` may name any command or path: an agent can write a
document, or a draft's `up.sh`, that says `apt install`. The text is still judged when something may run it:

- a shell gets it (`bash <<E`, `cat <<E | sh`, `bash -c "$(cat <<E …)"`), or it is Python or Node code
  that starts programs;
- the same command writes it to a file and then runs that file or a copy of it, also through `make`, `npm run`,
  `run-parts`, `xargs sh`, `find -exec` or a git hook;
- it goes through a pipe or a variable to something that may run it (`grep … | sh`, `eval "$x"`);
- it is in a `$(...)` that the shell runs.

When the guard can't follow the command, it judges all of it. A refusal says what matched.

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

**Saved conversations** (Claude Code) are protected: the `.jsonl` files under `projects/` in `~/.claude`,
in every `~/.claude-*` profile and in `$CLAUDE_CONFIG_DIR`, subagents' too. Denied: editing one with the
file tools; deleting, moving, overwriting or changing one in the shell (`rm`, `mv`, `>`, `tee`, `sed -i`,
`truncate`, `touch`, `gzip`, `find -delete`, `rsync --delete`, `claude purge` …); removing or moving a folder that holds
them, up to the profile folder itself. The check follows `cd`, simple variables, `for` loops, `xargs`,
`bash -c` and here-documents that a shell may run (`bash <<E`, `cat <<E | bash`, a script run in the
same command). Reading, copying a conversation to a place where there is none yet, and everything in a
project's `memory/` folder pass. Scripts run by name (`python3 tool.py`) pass, whatever they do.

**What it does not protect against.** It is a guard rail against mistakes, not a security
boundary. The agent runs as your Unix user and could still change files by a route the guard does
not recognize (a Python one-liner, a script file). What remains is tamper evidence: `status` flags
a changeset whose files changed after it was applied (CHECK `CHANGED`), and git history shows every
change to the journal. Rewriting that history is the remaining way to hide something; a remote
you push to keeps a copy the agent can't rewrite unnoticed.

Not caught for conversations: a script or inline Python/Node code that deletes or rewrites one; a path the
guard can't work out from the command text (most `$(...)`, `${X:-default}`); commands it doesn't list; a
changeset's own `up.sh`; Claude Code's own cleanup of old conversations (`cleanupPeriodDays`); `doas rm` and
`ionice … rm`; an `rm` inside `echo "$(…)"`, or one that `echo … | tee` writes into a script that the same command runs. An agent
can't delete a throwaway conversation it made itself either: ask the user.

Known limits. Stopped although nothing would change here: text with such a command inside Python or Node
code that also starts programs; a command that goes to another machine or a container (`ssh host "apt install x"`);
a file command with such a path in its text; a program like `useradd`, or an `up.sh`, named to a shell function or
in a loop that does not run it; a search or a reason given to `sysaudit` that names one, when the call is joined with
other commands (`;`, `&`, `|`) or names `sysaudit` through a variable. Not stopped although something would: a script written in one command and
run in the next; an installer that a command fetches and runs (`curl ... | sh`) or that is run by name; `pip install`;
adb through a variable (`"$ADB" install`); a file copied into the home folder when only the folder is named
(`cp dotfiles/.bashrc ~/`); a change after `cd` into a settings folder (`cd ~/.config && rm foo`); some spellings of the
home folder in a variable (`d=$HOME; rm -rf $d/.config/foo`); a long option before a `dnf` or `pacman` change
(`sudo --user root dnf install x`); Python that starts a program from a list (`subprocess.run(['apt','install','x'])`);
a path the guard can't work out from the text; changes made through tools other
than Bash and the file tools. After `export HOME=<folder>` in a command, `~` and `$HOME` are taken for that folder, when it is certain that the rest of the
command runs with it (not in `( )`, an `if` or a function, and set only once).

**Linked settings files are not protected at their target.** When `settings.json`, `CLAUDE.md` or `AGENTS.md` is a
link (into a dotfiles repository, say), an agent that edits the file it points to changes the live settings, the guard's
own hook included, and the guard does not stop it: that file is a file of a repository to it. The same holds for Write and
Edit on the link itself, which the guard judges by its target. A Bash command that names the path under `~/.claude` or
`~/.config` is stopped. If this matters to you, look at the diff of your dotfiles before you commit.

`SYSAUDIT_GUARD=off` in a session's environment turns the guard off for that session.

## Several sessions at once

Several agent sessions (and you, in a terminal) can use sysaudit at the same time.

- **Scripts run in parallel.** A short machine-wide lock (`$XDG_RUNTIME_DIR/sysaudit.lock`; without
  that folder, in `/tmp/sysaudit-<user id>/`) covers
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

If a `<!-- sysaudit:begin -->` line in one of these instruction files has lost its `<!-- sysaudit:end -->` line, `rules`
and `guard` `install` and `uninstall` change nothing and end with exit code 1: taking the block out would delete your own
text below it. The message names the file and the missing line; put the line back where the block ends (or delete the
begin line and the old block yourself) and run the command again. `sysaudit rules status` and `guard status` say
`broken`.

On the machine: a marked block in `~/.config/agents/AGENTS.md` (rules); for Claude Code, one hook
entry in `~/.claude/settings.json` and a marked block in `~/.claude/CLAUDE.md` that imports the
rules; with the skills, two links in `~/.claude/skills`, and for OpenCode two command files in
`~/.config/opencode/commands`. With a second Claude Code profile, the
same in its config folder.

The hook entry, added to the list `hooks.PreToolUse` in `settings.json`, with the full path of the tool's folder; the rest of
the file stays:

```json
{
  "matcher": "Bash|Write|Edit|MultiEdit|NotebookEdit",
  "hooks": [
    {"type": "command", "command": "python3 -I /home/you/code/gibraltar/claude/guard.py", "timeout": 10}
  ]
}
```

The block at the end of `CLAUDE.md`; the block in `AGENTS.md` has the same two markers around the text of
[`rules/sysaudit.md`](../rules/sysaudit.md):

```text
<!-- sysaudit:begin -->
@/home/you/.config/agents/AGENTS.md
<!-- sysaudit:end -->
```

These are changes to the machine, so make each a changeset: for example an `up.sh` that runs
`sysaudit skills install` and a `down.sh` that runs `sysaudit skills uninstall`.
