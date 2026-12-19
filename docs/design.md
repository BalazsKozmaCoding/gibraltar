# Design decisions

<sub>(**[AI transparency](https://github.com/BalazsKozmaCoding/ai-transparency):** all **AI**, not reviewed by a human)</sub>

The decisions gibraltar is built on, one per line, with the commit that made each one and where it
is described. A change to the code or the docs that drops or weakens one of them is a design change:
it needs the user's OK, not just an edit.

The commit hashes refer to the development history of gibraltar, which is kept in a separate,
private repository.

## Changesets

1. **Every change to the machine outside a repo is a changeset**: a numbered folder with `step.conf`
   (what and why), `up.sh` (makes the change, safe to run twice), `down.sh` (undoes it) and
   `README.md`. `ff00805` · [changesets.md](changesets.md)
2. **Reversibility is stated per changeset**: `reversible=yes|partial|no`; an irreversible changeset needs
   `--irreversible` and the user's explicit OK. `ff00805` · [changesets.md](changesets.md)
3. **Changesets can depend on each other** (`requires=`): a changeset is not taken back while a later applied
   changeset builds on it. `ff00805` · [undo-and-changes.md](undo-and-changes.md)
4. **A changeset that needs root is run by the user**, in a terminal; the agent writes it and asks.
   `ff00805` · [changesets.md](changesets.md#root-and-manual-changesets)
5. **Others may change what a changeset did** (the user, an update, another agent). When the machine and
   the journal disagree, ask the user and record it (`mark`); `down.sh` copes with the thing being
   gone already. `1786abb`, `553ae23`, `93c3a06` · [rules/sysaudit.md](../rules/sysaudit.md)

## The stack: only the top changes

6. **Changesets stack up in the order they were applied on this host** (not by number), like database
   migrations, and only the top of the stack changes, so the history keeps the order things
   happened in. Each set (system, dev; decision 26) is a stack of its own. `c4c3d0d`, `7f65e9d`,
   `38bc714`, `d41e56f` · [undo-and-changes.md](undo-and-changes.md)
7. **Undo takes back only the newest changeset of its set.** A later changeset of the other set that
   builds on it or names the same files holds it in place. `38bc714`, `d41e56f`
8. **An older changeset is taken back by a revert changeset on top** (`sysaudit revert`, `reverts=`); the
   old changeset stays in the history, shown as reverted. `38bc714` ·
   [undo-and-changes.md](undo-and-changes.md#revert-take-back-an-older-changeset)
9. **Rewind undoes everything of its set applied after a changeset, newest first**, in the order they
   ran; it checks the other set before it undoes anything. `c4c3d0d`, `d41e56f` ·
   [undo-and-changes.md](undo-and-changes.md#rewind)
10. **Only the newest applied changeset of its set is changed in place** (`amend`); an older one is
    changed by a new changeset that supersedes it, shown as superseded. `7f65e9d`, `d69b31c`,
    `d41e56f` · [undo-and-changes.md](undo-and-changes.md#changing-an-applied-changeset)
11. **Taking back an older changeset stops when a later changeset touches the same files** (`touches=`),
    until `--overlap-ok` says its `down.sh` takes back only its own change. Across the sets the same
    check also stops undo and amend. `233362b` (on undo), `38bc714` (moved to revert), `d41e56f`

## The record

12. **The journal is append-only and written only by sysaudit**; an undo is a new entry, nothing is
    deleted. A `refile` entry (a move between the sets) is bookkeeping: it does not count as a
    changeset's last action. `ff00805`, `ce0b25f`, `d41e56f` ·
    [undo-and-changes.md](undo-and-changes.md#the-journal)
13. **An applied changeset is not edited**: a hash of its files is recorded at every action, and
    `status` shows `CHANGED` when they were edited afterwards. `ce0b25f`
14. **Git by default**: sysaudit commits the changeset folder and journal itself after every action,
    with who did it; it never pushes; `init` leaves an existing repository alone (`--no-git` to opt
    out). `ce0b25f` Without a git name and e-mail it commits as `<user>@<host>`, in the data folder only.
15. **Who did it**: the journal records the agent session (Claude Code session id and desktop
    session id), host and calling folder, and who wrote a changeset, not only who applied it; `show`
    leads to the conversation. `5af92af`, `af6607e`
16. **Replay applies the changesets in the order they took effect**, not by number: one order for
    both sets, since a dev changeset may build on a system one and the other way round. `0a45962`

## Agents and the guard

17. **Allowed by default, traced always**: sysaudit does not decide what an agent may change; it
    makes every change go through one place, where it is recorded and can be undone. Approving
    each changeset is an opt-in (permission rules). `45d9579` · [agents.md](agents.md)
18. **The guard is a guard rail, not a security boundary**: it stops the common direct changes and
    protects the journal and applied changesets; what it cannot stop shows up as tamper evidence
    (CHECK, git history). `ce0b25f` · [agents.md](agents.md#what-the-guard-stops)
19. **Devices driven from the machine count as outside a repo** (adb, fastboot). `3874647`
20. **Several sessions at once**: a short machine-wide lock for bookkeeping only, a per-changeset lock,
    and a draft belongs to the session that wrote it (`adopt` with the user's OK). Under the lock the
    list of changesets is read again, so two `new` never get one number. `0a45962`, `3394a54` ·
    [agents.md](agents.md#several-sessions-at-once)
21. **Generic across coding agents**: the core assumes no harness; rules go to any agent, and what
    is specific to one (hook, plugin, skills, commands) lives in an adapter. `c4c8234`, `e495add`,
    `bb4d287`
22. **Generic across machines and people**: nothing about a particular machine or person goes into
    this repository; machine-specific changesets live in the user's data folder. [AGENTS.md](../AGENTS.md)

27. **Saved conversations are not changed or deleted by an agent**: the Claude Code guard denies it for
    every profile. Reading, copying out, memory notes and scripts run by name pass. A guard rail like
    the rest (18), against accidents. [agents.md](agents.md#what-the-guard-stops)
28. **Text in a command is not a command, and reading is not a change**: the guard leaves out a
    here-document that only goes to a file, a commit message, what `grep` and `echo` get, and the files `cp`
    only reads. Only when it is sure that nothing runs them; in doubt it judges the whole command. [agents.md](agents.md#what-the-guard-stops)

## Ids and folders

23. **A changeset folder is filed under its set and the day it was made** (`YYYY/YYYY-MM-DD/`, dev
    changesets `dev/YYYY/YYYY-MM-DD/`). It moves only by `migrate` (older layouts) or `refile`
    (between the sets), recorded; the journal records the changeset's name, not its folder.
    `d87c059`, `d41e56f` · [changesets.md](changesets.md#ids-and-folders)
24. **An id never means two changesets**: daily ids (`ids=daily`) next to global ones; a short number
    that fits both is refused. `7c0c115`, `c00bf2d`
25. **The data folder is the user's choice**; `init` suggests `gibraltar-records` next to the tool
    and asks. `3e871fd`

## Two sets

26. **System changes and dev changes.** A dev changeset only affects a tool you develop yourself: its
    install or a new version, its links, launcher, own service or timer, an entry that registers only
    it with another program. Everything else, and
    anything mixed or unsure, is a system change. One data folder, one id space and one journal;
    `requires=` and `supersedes=` work across the sets in both directions. Listings and the
    changelog show system changes unless asked. Without a `dev/` folder everything reads as before.
    `d41e56f`, `54b6af2` · [changesets.md](changesets.md#two-sets-system-and-dev)
