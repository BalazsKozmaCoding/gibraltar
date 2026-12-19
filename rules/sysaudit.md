## System changes: sysaudit

- Never change this machine directly outside a repo: packages, services, desktop settings, dotfiles,
  `~/.config`, `~/.local`, `/etc`, the settings of coding agents (Claude Code, OpenCode, ...). Every
  such change is a numbered changeset made with
  `sysaudit` (data folder: `sysaudit where`): `sysaudit new <name>`, fill `step.conf` (title, why,
  touches, requires, reversible yes/partial/no, sudo), `up.sh` (safe to run twice), `down.sh`,
  `README.md`; then `sysaudit apply <id>`. Changesets stack up in the order they were applied, and only
  the top changes, so the history keeps the order things happened in. `sysaudit undo <id>` takes
  back the newest changeset (a new journal entry). An older changeset is taken back by a revert changeset on top:
  `sysaudit revert <id> "<why>"` (it runs that changeset's `down.sh`; the changeset stays in the history).
  `sysaudit rewind <id>` undoes everything applied after `<id>`, newest first (show the user the
  list first). Name the exact files in `touches=`: a revert stops when a changeset applied after it
  names the same file; show the user that list, and use `--overlap-ok` only after checking that
  `down.sh` takes back only that changeset's own change.
- "Outside a repo" includes devices driven from this machine, such as a phone over adb or
  fastboot: installing or removing apps, granting permissions, changing settings, pushing or deleting
  files, flashing. Each is a changeset too (`up.sh` runs the adb command, `down.sh` undoes it, e.g.
  `adb uninstall`; `touches=` names the device). Reading (logcat, dumpsys, screenshots) and using
  the device like a person would (tapping, launching an app) are not changesets.
- The user, or another process or session (an update, an app, another agent), may also change or
  undo things a changeset did, on purpose or by accident (by hand, in a settings dialog, on the phone). When something doesn't behave
  the way the journal says, consider that first: ask the user, and with their OK record it
  (`sysaudit mark <id> down|up "<what changed>"`) or apply the changeset again. Write `down.sh` so it
  copes with the thing being gone already: check first, say so, and don't fail or remove
  something else in its place.
- The data folder is a git repository and sysaudit commits it itself (changeset folder, journal,
  changelog) on every `new`, `apply`, `undo`, `revert`, `mark`, `amend`. Never edit `journal.tsv` and never
  rewrite the data folder's git history. A changeset that was applied is not edited directly (its
  README.md excepted). Only the newest applied changeset is changed in place: `sysaudit amend <id>
  "<why>"`, edit, then `sysaudit apply <id>` again. An older one is changed by a new changeset,
  `sysaudit new <name> --supersedes <id>`: its `up.sh` changes what `<id>` left, its `down.sh`
  puts that back.
- Two sets. A dev change only affects a tool the user develops: installing it or a new version, its
  links, launcher, icon, its own user service or timer, skill links to it, an entry that registers
  only it with another program (enabling it as a KWin script, a browser's native-messaging entry):
  `sysaudit new --dev <name>`.
  Everything else (packages, `/etc`, sudo, firmware, devices, other programs' services and settings,
  desktop and agent settings, how the machine behaves), and anything mixed or unsure, is a system
  change: plain `sysaudit new <name>`. `requires=` works across the sets; each set has its own undo
  stack. `sysaudit refile <id> dev|system "<why>"` moves one. `status`, `history`, `recent` show system
  changes; add `--dev` or `--all`.
- Other sessions may use sysaudit at the same time. A draft changeset another session started is
  theirs: don't edit or apply it; ask the user, and only with their OK run `sysaudit adopt <id>`.
- One changeset = one thing you would undo as a whole: changes that only make sense together are one
  changeset; a part that could break or be undone on its own is a separate changeset. Too big if the title
  needs an "and"; too small if undoing it alone leaves something half-working.
- Changeset ids: the one `sysaudit new` gives, global (`0052`) or daily (`2026-04-21/01`, with
  `ids=daily`). Name a daily changeset with its day in commands (`sysaudit apply 04-21/1`) and in full
  in `requires=`; a bare number that fits both a global and a daily changeset is refused.
- Irreversible changesets (`reversible=no`) need the user's explicit OK before `--irreversible`.
- Changesets that need sudo (`sudo=yes`): `up.sh` and `down.sh` call `sudo` themselves. Write the changeset, then ask
  the user to run `sysaudit apply <id>` (no `sudo` in front) in a terminal.
- The command has three names for the same program: `sysaudit` (official), `gib` (short),
  `gibraltar` (full). Not found? It is `{TOOL}/sysaudit`.
- `sysaudit status` shows what is applied; `sysaudit log` shows who did what (session ids).
- Some coding agents also have a guard installed that blocks common direct changes (Claude Code: a
  PreToolUse hook; OpenCode: a plugin in the project's `.opencode/plugins/`; both run
  `{TOOL}/claude/guard.py`). It is a guard rail, not a reason to look for ways around it.
