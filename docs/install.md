# Installing and updating gibraltar

<sub>(**[AI transparency](https://github.com/BalazsKozmaCoding/ai-transparency):** all **AI**, not reviewed by a human)</sub>

For the coding agent that sets gibraltar up for a person, on Debian, Ubuntu, Fedora, Arch or another Linux.
The short version is in the [README](../README.md#installing-gibraltar).

## 1. Look first, change nothing

| Check | If it is missing |
|---|---|
| `git --version` | ask the user to install it |
| `python3 --version` (3.9 or newer; for the rules and the guard) | ask the user to install it |
| `command -v flock sha256sum awk` | they come with every common distribution (`util-linux`, `coreutils`, `gawk` or `mawk`) |
| `git config user.name; git config user.email` | nothing to do: sysaudit then commits in its own data folder as `<user>@<host>` and leaves the git settings alone |
| `echo "$PATH"` contains `~/.local/bin` | see [step 4](#4-the-command-on-the-path) |

Installing a package needs the user's password, which an agent cannot type. Give the user the one line for their
system, to run in a terminal:

| System | Command |
|---|---|
| Debian, Ubuntu | `sudo apt install git python3` |
| Fedora | `sudo dnf install git python3` |
| Arch | `sudo pacman -S --needed git python` |

On Debian without `sudo` (a root password was chosen at the installation): `su -c 'apt install git python3'`. A changeset
with `sudo=yes` calls `sudo` in its scripts, so there the user needs `sudo` set up first, or makes such changes by hand.

## 2. The tool and the data folder

Ask the user one thing: where to keep the records. Suggest `~/code/gibraltar-records`. It is made if it is missing, also
`~/code`. Not below `~/.config`, `~/.local` or `/etc`: the guard keeps agents out of these.

```bash
git clone https://github.com/BalazsKozmaCoding/gibraltar ~/code/gibraltar
~/code/gibraltar/sysaudit init ~/code/gibraltar-records
```

The folder becomes a git repository on this computer only. It names files and settings of the machine, so it stays
private.

## 3. The install as changesets

`new` prints the folder of the new changeset, with drafts of its files in it. Replace `up.sh` and `down.sh` as a whole where
a whole file is shown below; where only last lines are shown, keep the draft and add them at its end. Then apply it. Each
`sysaudit` command is a command of its own, not joined with others.

Use the full path `~/code/gibraltar/sysaudit` until `command -v sysaudit` finds it. That can stay so in your shell after the
user has logged in again, as many agents' shells do not read `~/.bashrc`.

**First: the command.** `~/code/gibraltar/sysaudit new gibraltar-command`

`step.conf`: change only these lines.

```bash
title="gibraltar: the commands sysaudit, gib and gibraltar"
why="record the changes coding agents make to this computer"
touches="~/.local/bin/sysaudit ~/.local/bin/gib ~/.local/bin/gibraltar ~/.config/sysaudit/dir"
```

`up.sh`:

```bash
#!/usr/bin/env bash
set -euo pipefail
tool="$HOME/code/gibraltar"
[ -e "$tool/sysaudit" ] || git clone https://github.com/BalazsKozmaCoding/gibraltar "$tool"
mkdir -p "$HOME/.local/bin"
for name in sysaudit gib gibraltar; do
  link="$HOME/.local/bin/$name"
  if [ -e "$link" ] || [ -L "$link" ]; then
    [ "$(readlink -f "$link")" = "$(readlink -f "$tool/sysaudit")" ] && continue
    echo "$link is something else: left alone, nothing done" >&2; exit 1
  fi
  ln -s "$tool/sysaudit" "$link"
done
"$tool/sysaudit" init "$SYSAUDIT_DATA"
```

`down.sh`:

```bash
#!/usr/bin/env bash
set -euo pipefail
for name in sysaudit gib gibraltar; do
  link="$HOME/.local/bin/$name"
  if [ -L "$link" ] && [ "$(readlink -f "$link")" = "$(readlink -f "$HOME/code/gibraltar/sysaudit")" ]; then rm "$link"; fi
done
echo "kept: the tool, the data folder and ~/.config/sysaudit/dir, which says where it is"
```

`init` is in `up.sh` again for a new machine, where a replay of the changesets sets it; here it changes nothing.

`~/code/gibraltar/sysaudit apply gibraltar-command`

**Second: the rules and the guard.** `~/code/gibraltar/sysaudit new gibraltar-guard`. For Claude Code:

| File | Content |
|---|---|
| `step.conf` | `title="gibraltar: rules and guard for Claude Code"`, `why="agents put system changes into changesets"`, `touches="~/.claude/settings.json ~/.claude/CLAUDE.md ~/.config/agents/AGENTS.md"` |
| `up.sh`, last line | `"$HOME/code/gibraltar/sysaudit" guard install` |
| `down.sh`, last lines | `"$HOME/code/gibraltar/sysaudit" guard uninstall` and `"$HOME/code/gibraltar/sysaudit" rules uninstall` |

`~/code/gibraltar/sysaudit apply gibraltar-guard`. For OpenCode and other agents: [Coding agents](agents.md).

- **The user wants to see it first?** The exact lines are in [What the install changes](agents.md#what-the-install-changes).
- **Dotfiles as links:** a `settings.json` or `CLAUDE.md` that is a link stays one. The file it points to is changed, so the
  user's dotfiles repository shows the change; committing it is up to them.
- **More than one Claude Code profile** (`ls -d ~/.claude-*`, or `$CLAUDE_CONFIG_DIR` is set): the guard goes into `~/.claude`
  only. Ask the user which others should have it. For each, one more line in `up.sh` and `down.sh`, for example
  `CLAUDE_CONFIG_DIR="$HOME/.claude-work" "$HOME/code/gibraltar/sysaudit" guard install`, its files in `touches=`, and the
  same for `skills install`.

**Third, ask the user:** do they want `/gib`, a command to ask about the changesets in plain words? Then the same way, with `skills install` and `skills uninstall`;
`touches="~/.claude/skills/gib ~/.claude/skills/gibraltar"`.

## 4. The command on the PATH

`command -v sysaudit` finds nothing when `~/.local/bin` is not on the PATH:

- **Debian, Ubuntu:** `~/.profile` adds the folder at login if it exists by then. It was made in step 3, so logging out and
  in again is enough.
- **Fedora:** `~/.bashrc` adds it already.
- **Arch, or another shell:** a changeset that adds `export PATH="$HOME/.local/bin:$PATH"` to `~/.bashrc` or `~/.zshrc`,
  and takes that line out again in `down.sh`. In fish: `fish_add_path ~/.local/bin`.

Until then `~/code/gibraltar/sysaudit` does the same. The rules and the guard do not need the PATH.

## 5. Start the agent again, then check

The rules are read when a session starts. The guard may work at once in sessions that are open (seen with Claude Code
2.1.353), but do not count on it. Ask the user to end this Claude Code session (`/exit`) and to start a new one (`claude`, or
`claude --continue` to go on with the conversation).

| Check, in the new session | Good when |
|---|---|
| `~/code/gibraltar/sysaudit status` | the changesets say `applied` and `ok` |
| `~/code/gibraltar/sysaudit guard status` | hook, import and rules say `installed` |
| ask the agent to run `touch ~/.config/gibraltar-test` | it is stopped, with "Nothing was run and nothing was changed" |

If the last one is not stopped, the session has not loaded the guard yet, or `python3` is missing. Delete the file
`~/.config/gibraltar-test` then.

**What a person sees from now on:** when the agent is about to change the computer, the command is stopped, the agent
writes a changeset and applies it. For one that needs the password it asks the user to run `sysaudit apply <id>` in a
terminal window of their own: `! sysaudit apply <id>` typed into Claude Code cannot ask for the password. Work inside repositories goes on as before.

## Updating

Two parts: the program follows its folder, and the texts it wrote into the agents' files are written again. Look at the
versions first: `git -C ~/code/gibraltar fetch --tags`, then `git -C ~/code/gibraltar tag`, and
`git -C ~/code/gibraltar describe --tags` for the one in use. The data folder needs nothing: old journals and changesets
stay as they are. If the update stops because a `sysaudit:end` line is missing from an
instruction file, no instruction file or setting was changed, but the program is already at v0.2: repair the file (see
[What the install changes](agents.md#what-the-install-changes)) and apply the changeset again, or stay on 0.1 with
`git -C ~/code/gibraltar checkout v0.1`.

Then one changeset, for example from 0.1 to 0.2, `sysaudit new gibraltar-0-2`:

| File | Last lines |
|---|---|
| `up.sh` | `git -C "$HOME/code/gibraltar" fetch -q --tags`, `git -C "$HOME/code/gibraltar" checkout -q v0.2`, `"$HOME/code/gibraltar/sysaudit" guard install` |
| `down.sh` | `git -C "$HOME/code/gibraltar" checkout -q v0.1`, `"$HOME/code/gibraltar/sysaudit" guard install` |

With OpenCode's `/gib` commands also `skills install opencode`. Sessions that are already open use the new guard at once;
the new rules text is read by new sessions.

**Links.** 0.1 put a plain file in place of a linked `settings.json`, `CLAUDE.md` or `AGENTS.md`. 0.2 keeps links, but does
not bring these back. If they were links, move what the plain file holds into the file it pointed at and link it again, as
another changeset.

### What is new in 0.2

- **The guard stops fewer commands that change nothing.** Text is not taken for a command any more (a commit message, a
  document, a search, an `echo`), nor is reading: copying a file out of `~/.config`, showing a changeset's `up.sh`,
  `apt-get -s`.
- **It notices more real changes:** `dnf`, `rpm`, `pacman`, `zypper`; `git clone`, `curl -o`, `tar -C` into `~/.local` and
  the like; a path kept in a variable.
- **Its message says** that nothing was run, why, what matched, and what to do next.
- **Saved Claude Code conversations** are not changed or deleted by an agent.
- **Two sets:** installs of tools you develop yourself are dev changes (`sysaudit new --dev`), listed apart from system
  changes, with an undo order of their own. Without dev changes everything reads as before; `sysaudit refile` moves a
  changeset later. [More](changesets.md#two-sets-system-and-dev)
- **Several users of one computer** do not block each other where there is no `$XDG_RUNTIME_DIR`.
- **It runs without a `hostname` command** (Arch) and without a git name and e-mail.
- **Before going back to 0.1,** check that every `sysaudit:begin` line in your instruction files still has its
  `sysaudit:end` line: 0.1 deletes everything below one that has none, without saying so.
- **Back to 0.1** works with the same data folder while it holds no dev changesets. 0.1 does not see those, and would
  give their numbers out again.

## Removing it

Undo the install changesets, newest first (`sysaudit undo <id>`), or take them back with `sysaudit revert` when others
came after them. Then delete `~/code/gibraltar` and `~/.config/sysaudit`. The data folder is the record of what was
changed: keep it, or delete it.
