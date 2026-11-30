---
name: gib
description: Gibraltar (sysaudit) changesets on this machine. Shows a changeset's up.sh and explains each command and option in it, lists what changed lately and the last changesets across days, finds changesets. Use when the user invokes /gib or /gibraltar, or asks what a sysaudit / gib changeset does or which changesets were made recently.
argument-hint: "[explain [id] | history [n] | find <words> | recent [days] | status | show [id]]"
---

# /gib

`gib` is the short name of `sysaudit` (also `gibraltar`): one program. Every change to the machine
outside a repo is a numbered changeset in the data folder (`gib where`), filed as
`YYYY/YYYY-MM-DD/NNNN-name/` (global id: `52`, `0052`, `0052-name`) or, with daily ids,
`YYYY/YYYY-MM-DD/NN-name/` (id `2026-04-21/1` or `04-21/1`). `0052` is always a global id;
`52` and `name` alone work when only one changeset matches.

This skill only reads and explains. It never runs `apply`, `undo`, `revert`, `rewind`, `mark`, `amend`,
`adopt` or `seal`; if the user wants one of those, say the command and let them ask for it.

Arguments: `$ARGUMENTS`

Run each `gib` command on its own in Bash (not chained with other commands). Answer in the user's
language.

## No arguments

Run nothing. Reply with one sentence on what gibraltar changesets are and this list:

| Command | What it does |
|---|---|
| `/gib` | this list |
| `/gib explain [id]` | a changeset's up.sh, each command and option explained (default: the current changeset) |
| `/gib recent [days]` | what changed in the last days (default 2) |
| `/gib find <words>` | changesets whose title, why, touches, README or notes mention all the words |
| `/gib show [id]` | one changeset's settings, files and journal entries |
| `/gib history [n]` | the last n changesets, newest first, across days (default 10) |
| `/gib status` | every changeset: applied / reverted / pending, and whether its files still match |

## explain [id]

The point is the script: what exactly runs, and what each part of it does. The rest (step.conf,
README, journal) the user can open in the changeset's folder, so keep it out of the answer.

1. Run `gib path <id>` (no id: `gib path`, the current changeset) and read `up.sh` there; read
   `step.conf` and `README.md` too, but only to understand the script.
2. One sentence: what the changeset changes on the machine.
3. `up.sh`, under its file name, in a ```bash code block, as it is. Longer than about 60 lines:
   show the part that makes the change and say which lines were left out.
4. The main part: go through the script piece by piece, in order, for a reader who does not know
   these commands. For each command or block: what the program is (e.g. `code` is VS Code's
   command line, `python3 -I -` runs the Python code that follows in isolated mode), what each
   option and argument means (`--install-extension <id>`, `-f`, `set -euo pipefail` …), and what
   that part is for in this changeset (why it is there: a check that makes it safe to run twice, the
   actual change, a message). Quote the line or fragment you explain. Skip nothing that runs;
   comment lines need no explanation.
5. If the script does something the title or README does not say, point it out. Nothing else:
   no section on `down.sh`, the state or the journal.

## history [n]

Run `gib history <n>` (default 10) and show its output as a code block. Add one line only if
something stands out (a pending or reverted changeset, CHECK not `ok`).

## find, recent, status, show

Run `gib <command> <arguments>` as given and show the output; summarize only when it is long.

## Anything else

Run `gib help`, say that the subcommand is not one of this skill's, and show the list above.
