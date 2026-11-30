# Changesets

<sub>(**[AI transparency](https://github.com/BalazsKozmaCoding/ai-transparency):** proposed by <img src="img/transparency/human.svg" alt="human" align="absmiddle"> · drafted by <img src="img/transparency/ai.svg" alt="AI" align="absmiddle"> · reviewed by — · approved by —)</sub>

A changeset is one change to the machine, kept as a folder in your data folder (`sysaudit where`
prints it).

## The changeset folder

`sysaudit new night-light` creates the next folder, filed under the day it was created:

```
2026/2026-03-09/0004-night-light/
  step.conf    settings, see below
  up.sh        makes the change; must be safe to run twice
  down.sh      undoes it (not there when reversible=no)
  README.md    details; for a manual changeset, the instructions
```

`step.conf` fields:

| Field | Meaning |
|---|---|
| `title`, `why` | what the changeset does and why |
| `touches` | the files, folders, packages or devices it changes. Name exact paths (`~/...`, `/...`): revert compares them ([why](undo-and-changes.md#revert-take-back-an-older-changeset)) |
| `requires` | ids of changesets this one builds on. They can't be undone while this one is applied |
| `supersedes` | id of an older changeset this one changes ([how](undo-and-changes.md#changing-an-applied-changeset)) |
| `reverts` | id of the older changeset this one takes back; set by `sysaudit revert` ([how](undo-and-changes.md#revert-take-back-an-older-changeset)) |
| `reversible` | `yes`; `partial` (the undo can't restore everything; README.md says what); `no` (no `down.sh`; applying needs `--irreversible`) |
| `sudo` | `yes` if it needs root |
| `manual` | `yes` if it can only be done by hand, in a GUI |

`up.sh` and `down.sh` run in the changeset folder. `SYSAUDIT_DATA` is the data folder and
`SYSAUDIT_STEP` the changeset's name (with a `/` in it for a [daily id](#ids-and-folders)); use
`$SYSAUDIT_DATA` rather than `cd ..`.

## How much goes into one changeset

One changeset is one thing you would undo as a whole. Changes that only make sense together (a package
and the launcher fix it needs) are one changeset. A part that could break or be undone on its own is a
separate changeset. Too big: the title needs an "and". Too small: undoing it alone leaves something
half-working.

## Root and manual changesets

A changeset with `sudo=yes` asks for your password, so you run it in a terminal. An agent that hits one
writes the changeset and asks you to run `sysaudit apply <id>`.

A changeset that can only be done by hand (`manual=yes`) has its instructions in README.md. Do it, then
record it with `sysaudit mark <id> up "<note>"`.

## Ids and folders

Every command takes the id (`4`, `0004`) or the name (`night-light`), wherever the folder is. An id
or name that matches more than one changeset is an error that lists them.

The `YYYY/YYYY-MM-DD/` part of the path only files the changeset: it is the day of its `new` and never
changes. `ls 2026/2026-11-1*` shows what was made when; `sysaudit find` and `recent` search all
folders. Older layouts (changeset folders at the top level, or `YYYY/MM/`) keep working;
`sysaudit migrate` moves them into `YYYY/YYYY-MM-DD/` with `git mv` in one commit.

**Daily ids.** With `ids=daily` in `sysaudit.conf`, new changesets are numbered from 01 each day and the
day is part of the id: folder `2026/2026-04-21/01-foo/`, id `2026-04-21/01`. Commands also take
`04-21/1`. Changesets made before the switch keep their numbers, so one data folder can hold both kinds.
So that one id never means two changesets:

- `0003` (4 digits) is always a global id. A short number (`3`) works only when exactly one changeset,
  global or daily, has it; it never means "today's 3".
- `requires=` takes a daily id in full (`2026-04-21/01`), because `04-21/1` repeats next year.

`status` and `history` list global changesets by number, then daily changesets by day and number.

## The current changeset

`show`, `path` and `open` without an id use the current changeset: the newest draft (or amended changeset)
of the calling Claude Code session, else the newest changeset. `open` opens the folder with `xdg-open`;
set `open=dolphin` in `sysaudit.conf` (or `SYSAUDIT_OPEN`) for another program.

## All commands

```bash
sysaudit status                 # every changeset: applied / reverted / pending, and the CHECK column
sysaudit new night-light         # create the next changeset folder
sysaudit apply 4                # run up.sh and record it
sysaudit undo 4                 # the newest changeset: run its down.sh and record it
sysaudit revert 2 "lid stopped waking"   # an older changeset: a changeset on top that takes it back
sysaudit rewind 2               # undo everything applied after changeset 2, newest first
sysaudit mark 5 up "done by hand in System Settings"   # record a changeset without running it
sysaudit amend 4 "down.sh missed the timer unit"       # reopen the newest applied changeset
sysaudit new night-light-2 --supersedes 4               # change an older applied changeset
sysaudit seal                   # record the contents of applied changesets from an older journal
sysaudit adopt 7 "user agreed"  # take over a draft another session started
sysaudit replay                 # new machine: apply every changeset in effect, in the order it took effect
sysaudit log                    # recent journal entries
sysaudit history 20             # the last 20 changesets: date, changeset, state, check, title
sysaudit recent 7               # what changed in the last 7 days
sysaudit find printer           # changesets whose title, why, touches, README or notes mention the words
sysaudit show 4                 # one changeset: settings, files, journal, the session that made it
sysaudit path 4                 # print the changeset's folder
sysaudit open                   # open the current changeset's folder in the file manager
sysaudit changelog              # regenerate the Markdown changelog from the journal
sysaudit migrate                # refile an older data folder into YYYY/YYYY-MM-DD/
sysaudit where                  # print the data folder
```

`sysaudit help` explains each one. Undo, rewind, amend and supersede are described in
[Undo and changing a changeset](undo-and-changes.md); the agent commands (`rules`, `guard`, `skills`)
in [Coding agents](agents.md).
