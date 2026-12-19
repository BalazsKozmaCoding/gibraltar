# Undo and changing a changeset

<sub>(**[AI transparency](https://github.com/BalazsKozmaCoding/ai-transparency):** proposed by <img src="img/transparency/human.svg" alt="human" align="absmiddle"> · drafted by <img src="img/transparency/ai.svg" alt="AI" align="absmiddle"> · reviewed by — · approved by —)</sub>

Applied changesets stack up like database migrations: each was applied on top of the ones before it.
Only the top of the stack changes, so the history always keeps the order things happened in.
"Newest" and "after" below mean the order the changesets were applied in on this machine. With several
sessions at work, that can differ from their numbers.

## Two stacks: system and dev

System changes and dev changes ([Two sets](changesets.md#two-sets-system-and-dev)) are two stacks.
Undo, amend and rewind act within the set of the changeset, so a stream of versions of your own tools
never stands between you and a system change.

The sets still meet. A changeset is held in place by a later changeset of the other set that:

- builds on it (`requires=`, `supersedes=` or `reverts=` naming it), or
- names the same file or folder in `touches=`.

Undo, amend and rewind then refuse and name it; undo it first, or take the held changeset back with a
revert changeset. `status` lists the system changes held by dev changes on its last line, and
`show <id>` says what needs a changeset ("needed by"). Without a `dev/` folder there is one stack,
as before.

## Undo

`sysaudit undo <id>` takes back the newest applied changeset of its set: it runs the changeset's `down.sh` and adds a
journal entry. Nothing is deleted.

An older changeset is refused. Undoing it in place would put it back in the middle of the history, and
the order of the changesets would no longer say what happened when. The message names the two ways on:
a revert changeset, or `rewind`.

## Revert: take back an older changeset

`sysaudit revert <id> "<why>"` makes a new changeset on top and applies it. Its `step.conf` says
`reverts="<id>"`; applying it runs `<id>`'s `down.sh`, undoing it runs `<id>`'s `up.sh`, each in
`<id>`'s own folder. `<id>` stays where it is in the history: `status` and `history` show it as
`reverted`, with `-> <new id>` after the title.

Before it makes the changeset, sysaudit looks at the changesets applied after `<id>`:

- One that names it in `requires=`, `supersedes=` or `reverts=` blocks the revert: take that one
  back first.
- One whose `touches=` names the same file or folder stops it too. A `down.sh` that puts back a
  whole file would also take back that later changeset's change. If you checked that `down.sh` takes
  back only the changeset's own change, `--overlap-ok` continues anyway.

`touches=` is free text. The check compares the words that start with `~` or `/` (`$HOME/...`
counts as `~/...`), so name the exact files there.

![Undo of the newest changeset, and a revert changeset for an older one](img/undo-order.svg)

## Rewind

`sysaudit rewind <id>` undoes, newest first, every changeset of `<id>`'s set applied after `<id>`. The
machine is then as it was right after `<id>`, for that set. It lists the changesets and asks first.
Before it undoes anything it checks the other set: if a changeset there holds one of them in place,
nothing is undone.

![Rewind follows the order the changesets were applied in](img/rewind-order.svg)

## Changing an applied changeset

An applied changeset records what ran on the machine, so it is not simply edited.

- **A draft** (never applied, or only failed applies) can be edited freely. After a failed apply
  or undo the changeset is open again, so the script can be fixed.
- **The newest applied changeset of its set:** `sysaudit amend <id> "<why>"` records the reason and opens the changeset.
  Edit it, then `sysaudit apply <id>` runs `up.sh` again and records the new contents.
  `sysaudit seal <id>` records them without running anything, for example after a fix to
  `down.sh` only. An undone changeset can be amended too; applying it again makes it the newest.
- **An older applied changeset** is not edited. A new changeset changes it instead:
  `sysaudit new <name> --supersedes <id>`. Its `up.sh` goes from what `<id>` left to the new state,
  its `down.sh` goes back. While it is applied, `status` and `history` show `<id>` as
  `superseded`, with `-> <new id>` after the title. Undoing the new changeset returns to the previous
  version.

![Amend only the newest changeset; an older one gets a superseding changeset](img/amend-supersede.svg)

## The journal

`journal.tsv` in the data folder is append-only, and only sysaudit writes it. Each entry records
the action, the time, the host, the calling folder and the agent session.

**CHECK column.** At every action sysaudit records a hash of the changeset's files (all except the top
`README.md`, which stays free to edit). `sysaudit status` shows whether the files still match:
`ok`; `CHANGED` when someone edited them afterwards; `open` while amended; `draft` for a changeset
never applied; `-` when no hash was
recorded yet (entries from older versions; `sysaudit seal` records them).

**Git.** The data folder is a git repository. `new`, `apply`, `undo`, `revert`, `rewind`, `mark`, `amend`,
`seal` and `changelog` commit what they wrote (the changeset folder, `journal.tsv`, the changelog) and
nothing else, with the session ids, host and folder in the commit message. A failed commit is a
warning, never a failed apply. sysaudit never pushes; add a private remote yourself if you want a
copy off the machine. `sysaudit init --no-git` makes a data folder without git (`git=no` in its
`sysaudit.conf`).

**Replay** applies, on a new machine, every changeset that is in effect, in the order the changesets took
effect, not their numbers: one order for both sets.

**refile entries** record a move between the sets. They are bookkeeping: they do not count as the
changeset's last action (open, locked).
