#!/usr/bin/env bash
# Tests for sysaudit and the Claude Code guard. Each test works in a fresh temporary data folder;
# nothing outside it is touched. Run: tests/run.sh
set -uo pipefail

ROOT="$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd)"
TOOL="$ROOT/sysaudit"
GUARD="$ROOT/claude/guard.py"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

export XDG_RUNTIME_DIR="$TMP/run" XDG_CONFIG_HOME="$TMP/config"
export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.invalid
export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.invalid
unset CLAUDE_CODE_SESSION_ID CLAUDE_CODE_HOST_SESSION_ID SYSAUDIT_GUARD
mkdir -p "$XDG_RUNTIME_DIR" "$XDG_CONFIG_HOME"

PASS=0 FAIL=0 CUR=""
ok()   { PASS=$((PASS+1)); }
fail() { FAIL=$((FAIL+1)); echo "FAIL [$CUR] $*"; }
# Without pipefail: in `cmd | grep -q x`, grep exits at the first match and cmd may then die of
# SIGPIPE, which pipefail would count as a failure.
check()      { if (set +o pipefail; eval "$1"); then ok; else fail "$1"; fi; }
check_eq()   { if [ "$1" = "$2" ]; then ok; else fail "${3:-}: expected [$2], got [$1]"; fi; }

sa() { "$TOOL" "$@"; }

# A fresh git data folder with steps a, b (requires a), c. Each step's up.sh writes a marker file
# outside the data folder, down.sh removes it.
fresh() { # name
  CUR="$1"
  export SYSAUDIT_DIR="$TMP/$1/data" OUT="$TMP/$1/out"
  mkdir -p "$OUT"
  sa init "$SYSAUDIT_DIR" >/dev/null
  local n d
  for n in a b c; do
    d="$(sa new "$n")"
    sed -i "s/^title=\"\"/title=\"step $n\"/" "$d/step.conf"
    [ "$n" = b ] && sed -i 's/^requires=""/requires="0001"/' "$d/step.conf"
    printf 'touch "$OUT/%s"; echo "$SYSAUDIT_DATA" > "$OUT/%s.data"\n' "$n" "$n" >> "$d/up.sh"
    printf 'rm -f "$OUT/%s"\n' "$n" >> "$d/down.sh"
  done
}

# The older layout: move the step folders to the top level, as data folders made before
# YYYY/YYYY-MM-DD/ have them.
flatten() {
  local name path
  while IFS=$'\t' read -r name path; do
    git -C "$SYSAUDIT_DIR" mv -- "$path" "$SYSAUDIT_DIR/$name"
  done < <(cd "$SYSAUDIT_DIR" && ls -d [0-9][0-9][0-9][0-9]/*/*/ | sed 's:/$::' | while read -r p; do printf '%s\t%s\n' "$(basename "$p")" "$SYSAUDIT_DIR/$p"; done)
  git -C "$SYSAUDIT_DIR" commit -qm "flat layout" >/dev/null
  rmdir "$SYSAUDIT_DIR"/[0-9][0-9][0-9][0-9]/* "$SYSAUDIT_DIR"/[0-9][0-9][0-9][0-9] 2>/dev/null || true
}

MONTH="$(date +%Y/%F)"   # where `new` files a step today: YYYY/YYYY-MM-DD

# --- new: dated layout ----------------------------------------------------------------------------
fresh new-dated
check '[ -d "$SYSAUDIT_DIR/$MONTH/0001-a" ] && [ -d "$SYSAUDIT_DIR/$MONTH/0003-c" ]'
check '[ ! -e "$SYSAUDIT_DIR/0001-a" ]'
check_eq "$(cd "$SYSAUDIT_DIR" && ls)" "$(printf '%s\n' "${MONTH%/*}" journal.tsv)" "top level holds only the year folder and journal"
check 'git -C "$SYSAUDIT_DIR" log --format=%s | grep -q "new 0003-c"'

# --- ids resolve the same in both layouts ---------------------------------------------------------
for layout in dated flat; do
  fresh "resolve-$layout"
  [ "$layout" = flat ] && flatten
  for q in 2 0002 0002-b b; do
    check_eq "$(sa show "$q" | head -1)" "== 0002-b: step b" "show $q ($layout)"
  done
  check_eq "$(sa show 9 2>&1)" "sysaudit: no such changeset: 9" "show 9: one error ($layout)"
  sa apply 1 >/dev/null && sa apply b >/dev/null && sa apply 0003 >/dev/null
  check '[ -e "$OUT/a" ] && [ -e "$OUT/b" ] && [ -e "$OUT/c" ]'
  check_eq "$(cat "$OUT/a.data")" "$SYSAUDIT_DIR" "SYSAUDIT_DATA in up.sh ($layout)"
  check '{ sa undo 1 2>&1 || true; } | grep -q "0001-a is not the newest applied changeset"'
  check_eq "$(sa status | awk '$1 ~ /^000/ {print $1, $2, $5}' | tr '\n' ' ')" \
    "0001-a applied ok 0002-b applied ok 0003-c applied ok " "status ($layout)"
  sa rewind 1 --yes >/dev/null
  check '[ -e "$OUT/a" ] && [ ! -e "$OUT/b" ] && [ ! -e "$OUT/c" ]'
  check 'sa find "step c" | grep -q "^0003-c"'
  check_eq "$(git -C "$SYSAUDIT_DIR" status --porcelain)" "" "everything committed ($layout)"
done

# --- migrate: flat -> YYYY/YYYY-MM-DD, same status, history kept --------------------------------------------
fresh migrate
sa apply 1 >/dev/null; sa apply 2 >/dev/null
flatten
# Step c was created on another day: its first journal entry decides where it is filed.
awk -F'\t' -v OFS='\t' 'NR>1 && $3=="0003-c" {$1="2025-02-03_04:05:06"} {print}' "$SYSAUDIT_DIR/journal.tsv" > "$TMP/j" \
  && cat "$TMP/j" > "$SYSAUDIT_DIR/journal.tsv" && git -C "$SYSAUDIT_DIR" commit -qam "test: older step c"
before="$(sa status)"; jsum="$(sha256sum < "$SYSAUDIT_DIR/journal.tsv")"
sa changelog >/dev/null; cl_before="$(cat "$SYSAUDIT_DIR/CHANGELOG.md")"
check 'sa migrate | grep -q "3 changeset folders moved"'
check '[ -d "$SYSAUDIT_DIR/$MONTH/0001-a" ] && [ -d "$SYSAUDIT_DIR/2025/2025-02-03/0003-c" ] && [ ! -e "$SYSAUDIT_DIR/0001-a" ]'
check_eq "$(sa status)" "$before" "status unchanged by migrate"
check_eq "$(sha256sum < "$SYSAUDIT_DIR/journal.tsv")" "$jsum" "journal unchanged by migrate"
sa changelog >/dev/null
check_eq "$(cat "$SYSAUDIT_DIR/CHANGELOG.md")" "$cl_before" "changelog unchanged by migrate"
check_eq "$(git -C "$SYSAUDIT_DIR" status --porcelain)" "" "migrate commits"
check '[ "$(git -C "$SYSAUDIT_DIR" log --follow --format=%s -- "$MONTH/0001-a/step.conf" | grep -c "new 0001-a")" = 1 ]'
check_eq "$(git -C "$SYSAUDIT_DIR" log -1 --format=%s)" "sysaudit: migrate 3 step folders into YYYY/YYYY-MM-DD/" "commit subject"
check 'sa migrate | grep -q "nothing to do"'
# New steps continue the numbering and go to today's folder.
check_eq "$(sa new d)" "$SYSAUDIT_DIR/$MONTH/0004-d" "new after migrate"
sa undo 2 >/dev/null && sa apply 2 >/dev/null
check_eq "$(sa status | awk '$1=="0002-b" {print $2, $5}')" "applied ok" "apply/undo after migrate"

# --- amend, then a failed apply: apply runs again --------------------------------------------------
fresh amend-fail
sa apply 1 >/dev/null
sa amend 1 "test" >/dev/null
d="$SYSAUDIT_DIR/$MONTH/0001-a"; cp "$d/up.sh" "$TMP/up.ok"; echo 'exit 1' >> "$d/up.sh"
check '! sa apply 1 >/dev/null 2>&1'
cp "$TMP/up.ok" "$d/up.sh"; rm -f "$OUT/a"
check 'sa apply 1 | grep -q "0001-a: applied"'
check '[ -e "$OUT/a" ]'
check 'sa apply 1 | grep -q "already applied"'
check_eq "$(sa status | awk '$1=="0001-a" {print $2, $5}')" "applied ok" "after amend + fail + apply"
# amend + seal: the contents are recorded, apply does not run up.sh again.
sa amend 1 "test seal" >/dev/null; echo '# comment' >> "$d/up.sh"; sa seal 1 >/dev/null; rm -f "$OUT/a"
check 'sa apply 1 | grep -q "already applied"'
check '[ ! -e "$OUT/a" ]'
check_eq "$(sa status | awk '$1=="0001-a" {print $2, $5}')" "applied ok" "after amend + seal"

# --- rewind follows the order steps were applied in, not their numbers ---------------------------
fresh rewind-order
sa apply 1 >/dev/null; sa apply 3 >/dev/null; sa apply 2 >/dev/null   # b (0002) ran after c (0003)
check_eq "$(sa rewind 3 --yes 2>&1 | grep -c '^  000')" "1" "rewind 3 lists one step"
check '[ -e "$OUT/a" ] && [ ! -e "$OUT/b" ] && [ -e "$OUT/c" ]'
check '{ sa rewind 2 --yes 2>&1 || true; } | grep -q "0002-b is not applied"'
sa apply 2 >/dev/null
check 'sa rewind 1 --yes | grep -A2 "in this order" | sed -n 2,3p | tr "\n" " " | grep -q "0002-b.*0003-c"'
check '[ -e "$OUT/a" ] && [ ! -e "$OUT/b" ] && [ ! -e "$OUT/c" ]'

# --- an older step: undo refuses it, revert takes it back with a step on top -----------------------
fresh overlap
# a writes $HOME/... in full, c the ~ form; parentheses and a trailing / do not count.
sed -i "s|^touches=.*|touches=\"$HOME/.config/x.conf (key a, in ~/.config/z), /etc/y.d/\"|" "$(sa path 1)/step.conf"
sed -i 's|^touches=.*|touches="~/.config/x.conf, ~/.local/share/other"|' "$(sa path 3)/step.conf"
sed -i 's|^touches=.*|touches="~/.config/z"|' "$(sa path 2)/step.conf"
sa apply 1 >/dev/null; sa apply 3 >/dev/null
out="$(sa undo 1 2>&1)"
check 'printf "%s\n" "$out" | grep -q "0001-a is not the newest applied changeset: 1 applied after it, the newest 0003"'
check 'printf "%s\n" "$out" | grep -q "sysaudit revert 0001 \"<why>\""'
check '[ -e "$OUT/a" ]'
check '{ sa undo 1 --overlap-ok 2>&1 || true; } | grep -q "sysaudit revert 0001"'
check '{ sa undo 3 --nope 2>&1 || true; } | grep -q usage'
check '{ sa revert 1 2>&1 || true; } | grep -q usage'                        # no why
check '{ sa revert 3 "x" 2>&1 || true; } | grep -q "is the newest applied changeset: take it back with sysaudit undo 0003"'
check '{ sa revert 2 "x" 2>&1 || true; } | grep -q "0002-b is not applied"'
# Later steps naming the same files stop it.
out="$(sa revert 1 "test" 2>&1)"
check_eq "$(printf '%s\n' "$out" | sed -n 2p)" "  0003-c   ~/.config/x.conf" "overlap listed"
check 'printf "%s\n" "$out" | grep -q -- "sysaudit revert 0001 \"test\" --overlap-ok"'
check 'printf "%s\n" "$out" | grep -q "is the first changeset applied"'
check '! sa show 4 >/dev/null 2>&1'                                         # nothing created
check '[ -e "$OUT/a" ]'
# --overlap-ok: a step on top that runs a's down.sh; a stays applied in the journal, shown as reverted.
check 'sa revert 1 "test" --overlap-ok | grep -q "0004-revert-a: applied"'
check '[ ! -e "$OUT/a" ] && [ -e "$OUT/c" ]'
d4="$(sa path 4)"
check_eq "$(sed -n 's/^reverts="\(.*\)"$/\1/p' "$d4/step.conf")" "0001" "revert step: reverts="
check 'grep -q "^why=\"test\"$" "$d4/step.conf" && grep -q "^sudo=no$" "$d4/step.conf"'
check 'grep -q "Reverts 0001 (step a)" "$d4/README.md"'
check_eq "$(sa status | awk '$1=="0001-a" {print $2, $NF}')" "reverted 0004" "status: reverted ->"
check_eq "$(sa history 4 | awk '$2=="0001-a" {print $3, $NF}')" "reverted 0004" "history: reverted ->"
check 'sa show 1 | grep -q "reverted by: 0004-revert-a"'
check 'sa show 4 | grep -q "^reverts:    0001"'
check '{ sa revert 1 "again" --overlap-ok 2>&1 || true; } | grep -q "applied changesets build on it"'
# Undoing the revert step (now the newest) runs a's up.sh: a is back.
check 'sa undo 4 | grep -q "0004-revert-a: reverted"'
check '[ -e "$OUT/a" ]'
check_eq "$(cat "$OUT/a.data")" "$SYSAUDIT_DIR" "a's up.sh ran with SYSAUDIT_DATA"
check_eq "$(sa status | awk '$1=="0001-a" {print $2}')" "applied" "status: no longer reverted"
# A later step that requires it blocks the revert.
sa apply 2 >/dev/null
check '{ sa revert 1 "x" --overlap-ok 2>&1 || true; } | grep -A1 "applied changesets build on it" | grep -q "0002-b"'
check_eq "$(git -C "$SYSAUDIT_DIR" status --porcelain)" "" "revert committed"

# --- replay follows the order steps took effect: a step, then the revert step on top -------------
fresh replay-revert
sa apply 1 >/dev/null; sa apply 3 >/dev/null
sa revert 1 'lid "odd" after $HOME' >/dev/null                 # step.conf is sourced: quotes and $ stay text
check_eq "$(sa show 4 | sed -n 's/^why: *//p')" 'lid "odd" after $HOME' "revert why kept as text"
# The same journal on a new machine: every row from another host, nothing applied here yet.
awk -F'\t' -v OFS='\t' 'NR>1 {$2="old-host"} {print}' "$SYSAUDIT_DIR/journal.tsv" > "$TMP/j" && cat "$TMP/j" > "$SYSAUDIT_DIR/journal.tsv"
rm -f "$OUT"/*
check 'sa replay | grep -q "replay: done"'
check '[ ! -e "$OUT/a" ] && [ -e "$OUT/c" ]'                               # a, c, then a taken back
check_eq "$(awk -F'\t' -v h="$(hostname)" '$2==h && $4=="up" {print $3}' "$SYSAUDIT_DIR/journal.tsv" | tr '\n' ' ')" \
  "0001-a 0003-c 0004-revert-a " "replay order"

# --- amend only the newest applied step; an older one gets a superseding step ---------------------
fresh amend-order
sa apply 1 >/dev/null; sa apply 3 >/dev/null
out="$(sa amend 1 "change it" 2>&1)"
check 'printf "%s\n" "$out" | grep -q "0001-a is not the newest applied changeset: 1 applied after it (newest: 0003-c)"'
check 'printf "%s\n" "$out" | grep -q -- "sysaudit new <name> --supersedes 0001"'
check_eq "$(awk -F'\t' '$4=="amend"' "$SYSAUDIT_DIR/journal.tsv" | wc -l)" "0" "refused amend not journaled"
check 'sa amend 3 "newest" | grep -q "open for editing"'
sa seal 3 >/dev/null
check '{ sa new z --supersedes 2 2>&1 || true; } | grep -q "0002-b is not applied"'
check '{ sa new z --supersede 1 2>&1 || true; } | grep -q usage'
d4="$(sa new a2 --supersedes 1)"
check_eq "$(sed -n 's/^supersedes="\([^"]*\)".*/\1/p' "$d4/step.conf")" "0001" "new --supersedes fills step.conf"
check 'grep -q "Supersedes 0001 (step a)" "$d4/README.md"'
printf 'touch "$OUT/a2"\n' >> "$d4/up.sh"; printf 'rm -f "$OUT/a2"\n' >> "$d4/down.sh"
sa apply 4 >/dev/null
check '[ -e "$OUT/a2" ]'
check 'sa show 1 | grep -q "superseded by: 0004-a2"'
check 'sa show 4 | grep -q "supersedes: 0001"'
check_eq "$(sa status | awk '$1=="0001-a" {print $2, $NF}')" "superseded 0004" "status: superseded"
check_eq "$(sa history 4 | awk '$2=="0001-a" {print $3, $NF}')" "superseded 0004" "history: superseded"
check '{ sa undo 1 2>&1 || true; } | grep -q "0001-a is not the newest applied changeset"'
check '{ sa revert 1 "x" 2>&1 || true; } | grep -A1 "applied changesets build on it" | grep -q "0004-a2"'
check 'sa undo 4 | grep -q "0004-a2: reverted"'           # the newest: back to a's version
check_eq "$(sa status | awk '$1=="0001-a" {print $2}')" "applied" "status: no longer superseded"
sa undo 3 >/dev/null; sa undo 1 >/dev/null                # newest first
check '{ sa apply 4 2>&1 || true; } | grep -q "requires 0001-a, which is not applied"'
check 'sa amend 1 "not applied now" | grep -q "open for editing"'   # applying it again puts it last

# --- CHECK: status hashes all steps at once; the result must match show's per-step hash ----------
fresh check-column
sa apply 1 >/dev/null; sa apply 3 >/dev/null
d="$SYSAUDIT_DIR/$MONTH/0003-c"
sa amend 3 "test files" >/dev/null
mkdir -p "$d/sub"; echo x > "$d/sub/README.md"; echo y > "$d/a file with spaces"; sa seal 3 >/dev/null
check_eq "$(sa status | awk '$1 ~ /^000/ {print $1, $5}' | tr '\n' ' ')" "0001-a ok 0002-b draft 0003-c ok " "check: ok"
echo "# notes" >> "$d/README.md"   # the top README.md is not hashed
check_eq "$(sa status | awk '$1=="0003-c" {print $5}')" "ok" "check: README.md edit is free"
echo z >> "$d/sub/README.md"       # one in a subfolder is
check_eq "$(sa status | awk '$1=="0003-c" {print $5}')" "CHANGED" "check: status sees an edit"
check_eq "$(sa show 3 | sed -n 's/.*check: //p')" "CHANGED" "check: show agrees"
check_eq "$(sa history 3 | awk '$2=="0003-c" {print $4}')" "CHANGED" "check: history agrees"

# --- mixed layout (half-migrated) and a step in both places ---------------------------------------
fresh mixed
flatten
git -C "$SYSAUDIT_DIR" mv 0002-b "$SYSAUDIT_DIR/0002-b-tmp" && mkdir -p "$SYSAUDIT_DIR/2026/2026-01-02" \
  && git -C "$SYSAUDIT_DIR" mv 0002-b-tmp "$SYSAUDIT_DIR/2026/2026-01-02/0002-b" && git -C "$SYSAUDIT_DIR" commit -qm mix
check_eq "$(sa status | awk '$1 ~ /^000/ {print $1}' | tr '\n' ' ')" "0001-a 0002-b 0003-c " "mixed status order"
sa apply 1 >/dev/null; sa apply 2 >/dev/null
check '[ -e "$OUT/b" ]'
check_eq "$(sa new d)" "$SYSAUDIT_DIR/$MONTH/0004-d" "new in mixed layout"
cp -r "$SYSAUDIT_DIR/0001-a" "$SYSAUDIT_DIR/2026/2026-01-02/0001-a"
check '{ sa migrate 2>&1 || true; } | grep -q "exists both"'
rm -rf "$SYSAUDIT_DIR/2026/2026-01-02/0001-a"

# --- the short-lived YYYY/MM/ layout is read, and migrate refiles it ------------------------------
fresh month-layout
sa apply 1 >/dev/null
flatten
mkdir -p "$SYSAUDIT_DIR/2026/11"
for n in 0001-a 0002-b 0003-c; do git -C "$SYSAUDIT_DIR" mv "$n" "$SYSAUDIT_DIR/2026/11/$n"; done
git -C "$SYSAUDIT_DIR" commit -qm "YYYY/MM layout"
before="$(sa status)"
check 'sa show 2 | grep -q "2026/11/0002-b"'
check 'sa migrate | grep -q "3 changeset folders moved"'
check '[ -d "$SYSAUDIT_DIR/$MONTH/0002-b" ] && [ ! -e "$SYSAUDIT_DIR/2026/11" ]'
check_eq "$(sa status)" "$before" "status unchanged by migrate from YYYY/MM"
check_eq "$(git -C "$SYSAUDIT_DIR" status --porcelain)" "" "migrate from YYYY/MM commits"

# --- data folder without git ----------------------------------------------------------------------
CUR=nogit
export SYSAUDIT_DIR="$TMP/nogit/data" OUT="$TMP/nogit/out"; mkdir -p "$OUT"
sa init "$SYSAUDIT_DIR" --no-git >/dev/null
d="$(sa new x)"; mv "$d" "$SYSAUDIT_DIR/"
check 'sa migrate | grep -q "1 changeset folders moved"'
check '[ -d "$SYSAUDIT_DIR/$MONTH/0001-x" ]'

# --- init without a folder: gibraltar-records next to the tool's folder -------------------------
CUR=init-default
mkdir -p "$TMP/initdef/gibraltar" && cp "$TOOL" "$TMP/initdef/gibraltar/sysaudit"
( unset SYSAUDIT_DIR; export XDG_CONFIG_HOME="$TMP/initdef/config"
  # no terminal (an agent): stop and say what to ask the user
  check '"$TMP/initdef/gibraltar/sysaudit" init </dev/null 2>&1 | grep -q "Ask the user.*suggest $TMP/initdef/gibraltar-records"'
  check '[ ! -e "$TMP/initdef/gibraltar-records" ]'
  # in a terminal: Enter accepts the suggested folder
  printf '\n' | script -qec "\"$TMP/initdef/gibraltar/sysaudit\" init --no-git" /dev/null >/dev/null
  check_eq "$("$TMP/initdef/gibraltar/sysaudit" where)" "$TMP/initdef/gibraltar-records" "default dir"
  check '[ -f "$TMP/initdef/gibraltar-records/journal.tsv" ]'
  check '! "$TMP/initdef/gibraltar/sysaudit" init a b 2>/dev/null'
  echo "$PASS $FAIL" > "$TMP/initdef/counts" )
read -r PASS FAIL < "$TMP/initdef/counts"

# --- history, path, open, current step ------------------------------------------------------------
fresh history
sa apply 1 >/dev/null
# Step a was created on another day: history crosses day folders, newest step first.
mkdir -p "$SYSAUDIT_DIR/2025/2025-02-03" && git -C "$SYSAUDIT_DIR" mv "$MONTH/0001-a" "$SYSAUDIT_DIR/2025/2025-02-03/0001-a" \
  && git -C "$SYSAUDIT_DIR" commit -qm "a on another day"
check_eq "$(sa history | awk 'NR>1 {print $1, $2, $3, $4}' | tr '\n' ' ')" \
  "${MONTH#*/} 0003-c pending draft ${MONTH#*/} 0002-b pending draft 2025-02-03 0001-a applied ok " "history"
check_eq "$(sa history 1 | awk 'NR>1 {print $2}')" "0003-c" "history 1"
check '{ sa history x 2>&1 || true; } | grep -q usage'
check_eq "$(sa path 1)" "$SYSAUDIT_DIR/2025/2025-02-03/0001-a" "path 1"
check_eq "$(sa path)" "$SYSAUDIT_DIR/$MONTH/0003-c" "path: newest step"
check_eq "$(sa show | head -1)" "== 0003-c: step c" "show: current step"
# A Claude session's own draft is its current step, even when it is not the newest.
CLAUDE_CODE_SESSION_ID=me sa new d >/dev/null; sa new e >/dev/null
check_eq "$(CLAUDE_CODE_SESSION_ID=me sa path)" "$SYSAUDIT_DIR/$MONTH/0004-d" "path: own draft"
check_eq "$(CLAUDE_CODE_SESSION_ID=other sa path)" "$SYSAUDIT_DIR/$MONTH/0005-e" "path: other session"
CLAUDE_CODE_SESSION_ID=me sa apply 4 >/dev/null
check_eq "$(CLAUDE_CODE_SESSION_ID=me sa path)" "$SYSAUDIT_DIR/$MONTH/0005-e" "path: own step applied"
CLAUDE_CODE_SESSION_ID=me sa undo 4 >/dev/null; CLAUDE_CODE_SESSION_ID=me sa amend 1 "test" >/dev/null
check_eq "$(CLAUDE_CODE_SESSION_ID=me sa path)" "$SYSAUDIT_DIR/2025/2025-02-03/0001-a" "path: own amended step"
# open: runs the opener detached on the folder, prints the folder.
printf '#!/bin/sh\necho "$1" > "%s"\n' "$OUT/opened" > "$TMP/opener"; chmod +x "$TMP/opener"
check_eq "$(SYSAUDIT_OPEN="$TMP/opener" sa open 2)" "$SYSAUDIT_DIR/$MONTH/0002-b" "open prints the folder"
for _ in 1 2 3 4 5 6 7 8 9 10; do [ -s "$OUT/opened" ] && break; sleep 0.1; done
check_eq "$(cat "$OUT/opened" 2>/dev/null)" "$SYSAUDIT_DIR/$MONTH/0002-b" "open ran the opener"
check '{ SYSAUDIT_OPEN=no-such-opener sa open 2>&1 || true; } | grep -q "not found"'

# --- skills ---------------------------------------------------------------------------------------
CUR=skills
export CLAUDE_CONFIG_DIR="$TMP/claude"
check 'sa skills install | grep -q "^/gib: "'
check_eq "$(readlink -f "$CLAUDE_CONFIG_DIR/skills/gib")" "$(readlink -f "$ROOT/claude/skills/gib")" "gib link"
check '[ -f "$CLAUDE_CONFIG_DIR/skills/gibraltar/SKILL.md" ]'
check 'sa skills install | grep -q "^/gibraltar: "'                       # twice is fine
check 'sa skills status | grep -q "/gib: installed"'
mkdir -p "$TMP/other-skill"; rm "$CLAUDE_CONFIG_DIR/skills/gibraltar"; ln -s "$TMP/other-skill" "$CLAUDE_CONFIG_DIR/skills/gibraltar"
check 'sa skills install 2>&1 | grep -q "gibraltar exists and is not"'
check_eq "$(readlink "$CLAUDE_CONFIG_DIR/skills/gibraltar")" "$TMP/other-skill" "someone else's skill kept"
sa skills uninstall >/dev/null 2>&1
check '[ ! -e "$CLAUDE_CONFIG_DIR/skills/gib" ] && [ -L "$CLAUDE_CONFIG_DIR/skills/gibraltar" ]'
check 'sa skills uninstall 2>&1 | grep -q "/gib: not installed"'
unset CLAUDE_CONFIG_DIR

# OpenCode: command files in $XDG_CONFIG_HOME/opencode/commands that run the gib skill
OC="$XDG_CONFIG_HOME/opencode/commands"
check 'sa skills install opencode | grep -q "^/gib (OpenCode): "'
check '[ -f "$OC/gib.md" ] && [ -f "$OC/gibraltar.md" ]'
check 'grep -qx "# /gib" "$OC/gibraltar.md"'                               # the skill's text, both names
check 'grep -qF "Arguments: \`\$ARGUMENTS\`" "$OC/gib.md"'                  # OpenCode fills it in
check '! grep -q "^name: gib" "$OC/gib.md" && ! grep -q "<!--" "$OC/gib.md"' # no skill frontmatter, no visible marker
check 'head -1 "$OC/gib.md" | grep -qx -- "---"'
check 'sed -n 2p "$OC/gib.md" | grep -q "^# gibraltar: written by"'          # marker: a YAML comment
check 'sed -n 3p "$OC/gib.md" | grep -q "^description: \".*\"$"'          # quoted: it has a ": " in it
check 'sa skills install opencode >/dev/null'                                # twice is fine
check 'sa skills status opencode | grep -q "/gib (OpenCode): installed ("'
echo "one more line" >> "$OC/gib.md"
check 'sa skills status opencode | grep -q "/gib (OpenCode): installed, outdated"'
printf '%s\n' '<!-- gibraltar: written by `sysaudit skills install opencode` -->' 'Read SKILL.md' > "$OC/gib.md"
check 'sa skills install opencode >/dev/null && grep -qx "# /gib" "$OC/gib.md"'  # the first format is replaced
echo "my own" > "$OC/gibraltar.md"
check 'sa skills install opencode 2>&1 | grep -q "gibraltar.md exists and is not"'
check_eq "$(cat "$OC/gibraltar.md")" "my own" "someone else's command kept"
sa skills uninstall opencode >/dev/null 2>&1
check '[ ! -e "$OC/gib.md" ] && [ -f "$OC/gibraltar.md" ]'
check 'sa skills uninstall opencode 2>&1 | grep -q "/gib (OpenCode): not installed"'
check '! sa skills install vscode 2>/dev/null'
rm -f "$OC/gibraltar.md"

# --- rules and the Claude Code adapter ------------------------------------------------------------
CUR=rules
unset SYSAUDIT_RULES_FILE
export CLAUDE_CONFIG_DIR="$TMP/claude-g"
RF="$XDG_CONFIG_HOME/agents/AGENTS.md"
mkdir -p "$CLAUDE_CONFIG_DIR"
printf '# My rules\n\nKeep this.\n' > "$CLAUDE_CONFIG_DIR/CLAUDE.md"
printf '{"model": "x"}\n' > "$CLAUDE_CONFIG_DIR/settings.json"
check 'sa guard status | grep -q "^import: not installed"'
check 'sa guard status | grep -q "^rules:  not installed"'
# an older install: the full rules between the markers in CLAUDE.md
printf '\n<!-- sysaudit:begin -->\n## System changes: sysaudit\n- old rules\n<!-- sysaudit:end -->\n' >> "$CLAUDE_CONFIG_DIR/CLAUDE.md"
check 'sa guard status | grep -q "^import: installed (old format"'
sa guard install >/dev/null
check 'sa guard status | grep -q "^hook:   installed"'
check 'sa guard status | grep -qF "import: installed (imports $RF)"'
check 'sa guard status | grep -qF "rules:  installed ($RF)"'
check 'grep -qxF "@$RF" "$CLAUDE_CONFIG_DIR/CLAUDE.md"'
check '! grep -q "old rules" "$CLAUDE_CONFIG_DIR/CLAUDE.md"'
check 'grep -q "Keep this." "$CLAUDE_CONFIG_DIR/CLAUDE.md"'
check 'grep -q "^## System changes: sysaudit" "$RF"'
check 'grep -qF "$ROOT/claude/guard.py" "$RF"'                                # {TOOL} filled in
check '! grep -q "{TOOL}" "$RF"'
check_eq "$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["model"])' "$CLAUDE_CONFIG_DIR/settings.json")" "x" "other settings kept"
cp "$CLAUDE_CONFIG_DIR/CLAUDE.md" "$TMP/md1"; cp "$CLAUDE_CONFIG_DIR/settings.json" "$TMP/s1"; cp "$RF" "$TMP/rf1"
sa guard install >/dev/null                                                   # twice: nothing changes
check 'cmp -s "$TMP/md1" "$CLAUDE_CONFIG_DIR/CLAUDE.md" && cmp -s "$TMP/s1" "$CLAUDE_CONFIG_DIR/settings.json" && cmp -s "$TMP/rf1" "$RF"'
check_eq "$(grep -c guard.py "$CLAUDE_CONFIG_DIR/settings.json")" "1" "one hook"
check 'sa guard install codex 2>&1 | grep -q "no guard for"'
sa guard uninstall >/dev/null
check 'sa guard status | grep -q "^hook:   not installed"'
check 'sa guard status | grep -q "^import: not installed"'
check_eq "$(cat "$CLAUDE_CONFIG_DIR/CLAUDE.md")" "$(printf '# My rules\n\nKeep this.')" "user text kept"
check 'grep -q "^## System changes: sysaudit" "$RF"'                         # shared rules kept
# the rules command on its own, with a file argument (an agent that reads its own file)
printf 'Mine.\n' > "$TMP/other-agent.md"
sa rules install "$TMP/other-agent.md" >/dev/null
check 'sa rules status "$TMP/other-agent.md" | grep -q "^rules:  installed"'
check 'head -1 "$TMP/other-agent.md" | grep -qx "Mine."'
sa rules uninstall "$TMP/other-agent.md" >/dev/null
check_eq "$(cat "$TMP/other-agent.md")" "Mine." "rules removed, the rest kept"
check 'sa rules status | grep -q "^rules:  installed"'                        # default file untouched
unset CLAUDE_CONFIG_DIR

# --- OpenCode adapter (per project) ---------------------------------------------------------------
CUR=opencode
PRJ="$TMP/oc-project"; PLUG="$PRJ/.opencode/plugins/gibraltar.js"; mkdir -p "$PRJ"
check 'sa guard status opencode "$PRJ" | grep -q "^plugin: not installed"'
check '(cd "$PRJ" && sa guard install opencode) | grep -q "guard installed for OpenCode"'   # default: current folder
check 'cmp -s "$PLUG" "$ROOT/opencode/gibraltar.js"'
check 'sa guard status opencode "$PRJ" | grep -q "^plugin: installed ("'
echo "// edited" >> "$PLUG"
check 'sa guard status opencode "$PRJ" | grep -q "older copy"'
sa guard install opencode "$PRJ" >/dev/null
check 'cmp -s "$PLUG" "$ROOT/opencode/gibraltar.js"'                          # replaced by the install
sa guard uninstall opencode "$PRJ" >/dev/null
check '[ ! -e "$PLUG" ]'
echo "export default {}" > "$PLUG"                                             # someone else's file
check '! sa guard install opencode "$PRJ" 2>/dev/null'
check 'grep -qx "export default {}" "$PLUG"'
check 'sa guard uninstall opencode "$PRJ" | grep -q "left alone"'
rm "$PLUG"
# The plugin itself, with a fake OpenCode context: finds the guard through a gibraltar command on PATH.
if command -v node >/dev/null; then
  mkdir -p "$TMP/oc-bin"; ln -sf "$TOOL" "$TMP/oc-bin/gibraltar"; cp "$ROOT/opencode/gibraltar.js" "$TMP/oc-plugin.mjs"
  cat > "$TMP/oc-run.mjs" <<'EOF'
const plugin = (await import(process.argv[2])).default
const hooks = {}
await plugin.setup({ location: { directory: process.argv[3] }, tool: { hook: async (n, f) => { hooks[n] = f } } })
try { await hooks["execute.before"]({ tool: process.argv[4], input: JSON.parse(process.argv[5]), sessionID: "oc1" }); console.log("allow") }
catch (e) { console.log("deny " + e.message) }
EOF
  ocg() { PATH="$TMP/oc-bin:$PATH" node "$TMP/oc-run.mjs" "$TMP/oc-plugin.mjs" "$PRJ" "$@"; }
  check_eq "$(ocg bash '{"command":"ls -la"}')" "allow" "opencode: ls passes"
  check 'ocg bash "{\"command\":\"sudo apt install cowsay\"}" | grep -q "^deny sysaudit guard"'
  check 'ocg write "{\"filePath\":\"$HOME/.bashrc\",\"content\":\"x\"}" | grep -q "^deny"'
  check_eq "$(ocg write "{\"filePath\":\"$PRJ/notes.md\",\"content\":\"x\"}")" "allow" "opencode: repo file passes"
  check_eq "$(ocg read "{\"filePath\":\"$HOME/.bashrc\"}")" "allow" "opencode: read is not checked"
  check_eq "$(SYSAUDIT_GUARD=off ocg bash '{"command":"sudo apt install cowsay"}')" "allow" "opencode: guard off"
else
  echo "note: node not found; the OpenCode plugin itself was not tested"
fi

# --- guard ----------------------------------------------------------------------------------------
# guard <expect allow|deny> <tool> <json tool_input> [session]
guard() {
  local want="$1" tool="$2" input="$3" sid="${4:-me}" out got
  out="$(printf '{"tool_name":"%s","tool_input":%s,"session_id":"%s","cwd":"%s"}' "$tool" "$input" "$sid" "$SYSAUDIT_DIR" \
    | python3 -I "$GUARD")"
  got=allow; grep -q '"deny"' <<<"$out" && got=deny
  check_eq "$got" "$want" "guard $tool $input"
}
j() { python3 -c 'import json,sys; print(json.dumps(sys.argv[1]))' "$1"; }

for layout in dated flat month; do
  fresh "guard-$layout"
  sa apply 1 >/dev/null                                         # 0001-a applied: locked
  CLAUDE_CODE_SESSION_ID=other sa new e >/dev/null              # 0004-e: another session's draft
  G=""
  [ "$layout" = dated ] && G="$MONTH/"
  if [ "$layout" != dated ]; then flatten; fi
  if [ "$layout" = month ]; then
    G="2026/11/"; mkdir -p "$SYSAUDIT_DIR/$G"
    for n in 0001-a 0002-b 0003-c 0004-e; do git -C "$SYSAUDIT_DIR" mv "$n" "$SYSAUDIT_DIR/$G$n"; done
    git -C "$SYSAUDIT_DIR" commit -qm "YYYY/MM layout"
  fi
  A="$SYSAUDIT_DIR/${G}0001-a" E="$SYSAUDIT_DIR/${G}0004-e" C="$SYSAUDIT_DIR/${G}0003-c"
  guard deny  Edit "{\"file_path\":$(j "$A/up.sh")}"
  guard deny  Edit "{\"file_path\":$(j "$A/step.conf")}"
  guard allow Edit "{\"file_path\":$(j "$A/README.md")}"
  guard allow Edit "{\"file_path\":$(j "$C/up.sh")}"            # own draft (user's)
  guard deny  Edit "{\"file_path\":$(j "$E/up.sh")}"            # other session's draft
  guard allow Edit "{\"file_path\":$(j "$E/up.sh")}" other      # ... is fine for that session
  guard deny  Edit "{\"file_path\":$(j "$SYSAUDIT_DIR/journal.tsv")}"
  guard deny  Bash "{\"command\":$(j "echo x >> $A/down.sh")}"
  guard deny  Bash "{\"command\":$(j "rm -rf $A")}"
  guard allow Bash "{\"command\":$(j "cat $A/step.conf")}"
  guard deny  Bash "{\"command\":$(j "sysaudit apply 4")}"
  guard allow Bash "{\"command\":$(j "sysaudit apply 3")}"
  guard allow Bash "{\"command\":$(j "sysaudit migrate")}"
  guard deny  Bash "{\"command\":$(j "git -C $SYSAUDIT_DIR mv ${A#"$SYSAUDIT_DIR"/} elsewhere")}"
  if [ "$layout" = month ]; then
    guard deny  Bash "{\"command\":$(j "rm -rf $SYSAUDIT_DIR/2026/11")}"
  fi
  if [ "$layout" = dated ]; then
    guard deny  Bash "{\"command\":$(j "rm -rf $SYSAUDIT_DIR/${MONTH%/*}")}"
    guard deny  Bash "{\"command\":$(j "rm -rf $SYSAUDIT_DIR/$MONTH")}"
    guard deny  Bash "{\"command\":$(j "mv $SYSAUDIT_DIR/$MONTH /tmp/x")}"
    guard allow Edit "{\"file_path\":$(j "$SYSAUDIT_DIR/$MONTH/notes.txt")}"
    # A folder with only own drafts in it may go.
    mkdir -p "$SYSAUDIT_DIR/1999/1999-01-01"; mv "$C" "$SYSAUDIT_DIR/1999/1999-01-01/"
    guard allow Bash "{\"command\":$(j "rm -rf $SYSAUDIT_DIR/1999")}"
  fi
done

# --- daily ids (ids=daily): YYYY-MM-DD/NN-name next to the global ones ----------------------------
TODAY="$(date +%F)" MD="$(date +%m-%d)"
fresh daily
sa apply 1 >/dev/null; sa apply 2 >/dev/null; sa apply 3 >/dev/null
echo "ids=daily" >> "$SYSAUDIT_DIR/sysaudit.conf"
check_eq "$(sa new x 2>"$TMP/new.err")" "$SYSAUDIT_DIR/$MONTH/01-x" "daily new"
check 'grep -q "id: $TODAY/01" "$TMP/new.err"'
dy="$(sa new y 2>/dev/null)"
check_eq "$dy" "$SYSAUDIT_DIR/$MONTH/02-y" "daily new continues the day's count"
dx="$SYSAUDIT_DIR/$MONTH/01-x"
for n in x y; do d="$SYSAUDIT_DIR/$MONTH/0$([ $n = x ] && echo 1 || echo 2)-$n"
  sed -i "s/^title=\"\"/title=\"step $n\"/" "$d/step.conf"
  printf 'touch "$OUT/%s"\n' "$n" >> "$d/up.sh"; printf 'rm -f "$OUT/%s"\n' "$n" >> "$d/down.sh"
done
for q in "$TODAY/1" "$TODAY/01" "$MD/1" "$TODAY/01-x" x; do
  check_eq "$(sa show "$q" | head -1)" "== $TODAY/01-x: step x" "daily show $q"
done
check '{ sa show 1 2>&1 || true; } | grep -q "1 matches several changesets: 0001-a $TODAY/01-x"'
check_eq "$(sa show 0001 | head -1)" "== 0001-a: step a" "4 digits: a global id"
check_eq "$(sa show 2 2>&1 | head -1)" "sysaudit: 2 matches several changesets: 0002-b $TODAY/02-y (give the full id, e.g. 0002)" "2: both kinds"
check '{ sa show "$MD/9" 2>&1 || true; } | grep -q "no such changeset"'
# requires= needs the full daily id.
sed -i "s|^requires=\"\"|requires=\"$MD/1\"|" "$dy/step.conf"
check '{ sa apply "$TODAY/2" 2>&1 || true; } | grep -q "write a daily id in full"'
sed -i "s|^requires=\"$MD/1\"|requires=\"$TODAY/01\"|" "$dy/step.conf"
check '{ sa apply "$TODAY/2" 2>&1 || true; } | grep -q "requires $TODAY/01-x"'
sa apply "$MD/1" >/dev/null; sa apply "$TODAY/2" >/dev/null
check '[ -e "$OUT/x" ] && [ -e "$OUT/y" ]'
check_eq "$(sa status | awk '$1 ~ /^(000|20)/ {print $1, $2}' | tr '\n' ' ')" \
  "0001-a applied 0002-b applied 0003-c applied $TODAY/01-x applied $TODAY/02-y applied " "daily status order"
check_eq "$(sa history 2 | awk 'NR>1 {print $2}' | tr '\n' ' ')" "$TODAY/02-y $TODAY/01-x " "daily history"
check '{ sa undo x 2>&1 || true; } | grep -q "$TODAY/01-x is not the newest applied changeset: 1 applied after it, the newest $TODAY/02"'
check '{ sa revert x "t" 2>&1 || true; } | grep -A1 "applied changesets build on it" | grep -q "$TODAY/02-y"'
check 'sa amend y "test" | grep -q "sysaudit apply $TODAY/02 "'
sa seal y >/dev/null
check_eq "$(sa path)" "$dy" "current step: newest daily"
# The same name on another day: the name alone is ambiguous, the day decides.
mkdir -p "$SYSAUDIT_DIR/2025/2025-01-01" && cp -r "$dx" "$SYSAUDIT_DIR/2025/2025-01-01/01-x"
check '{ sa show x 2>&1 || true; } | grep -q "matches several changesets"'
check_eq "$(sa show 01-01/1 | head -1)" "== 2025-01-01/01-x: step x" "other day"
rm -rf "$SYSAUDIT_DIR/2025"
# rewind from a global step back over daily ones.
sa rewind 3 --yes >/dev/null
check '[ ! -e "$OUT/x" ] && [ ! -e "$OUT/y" ] && [ -e "$OUT/c" ]'
check_eq "$(git -C "$SYSAUDIT_DIR" status --porcelain -- "$MONTH" journal.tsv)" "" "daily steps committed"
sed -i 's/^ids=daily/ids=weekly/' "$SYSAUDIT_DIR/sysaudit.conf"
check '{ sa new z 2>&1 || true; } | grep -q "use global or daily"'
sed -i 's/^ids=weekly/ids=daily/' "$SYSAUDIT_DIR/sysaudit.conf"
# guard: daily steps are protected like global ones.
sa apply x >/dev/null
CLAUDE_CODE_SESSION_ID=other sa new z >/dev/null 2>&1                          # 03-z: another session's draft
dz="$SYSAUDIT_DIR/$MONTH/03-z"
guard deny  Edit "{\"file_path\":$(j "$dx/up.sh")}"
guard allow Edit "{\"file_path\":$(j "$dx/README.md")}"
guard deny  Edit "{\"file_path\":$(j "$dy/up.sh")}"                             # applied once, then undone: locked
guard deny  Edit "{\"file_path\":$(j "$dz/up.sh")}"
guard allow Edit "{\"file_path\":$(j "$dz/up.sh")}" other
guard deny  Bash "{\"command\":$(j "sysaudit apply $MD/3")}"
guard allow Bash "{\"command\":$(j "sysaudit apply 3")}"                       # 0003-c or 03-z: sysaudit refuses
guard deny  Bash "{\"command\":$(j "gib apply $TODAY/03-z")}"
guard allow Bash "{\"command\":$(j "gib apply $MD/3")}" other
guard deny  Bash "{\"command\":$(j "bash $dx/up.sh")}"
guard deny  Bash "{\"command\":$(j "rm -rf $dx")}"
# Claude Code config folders: ~/.claude and a second profile (~/.claude-<name>); memory stays writable.
guard deny  Write "{\"file_path\":$(j "$HOME/.claude/settings.json")}"
guard deny  Write "{\"file_path\":$(j "$HOME/.claude-fw/settings.json")}"
guard deny  Edit  "{\"file_path\":$(j "$HOME/.claude-fw/CLAUDE.md")}"
guard deny  Write "{\"file_path\":$(j "$HOME/.claude-fw/skills/x/SKILL.md")}"
guard allow Write "{\"file_path\":$(j "$HOME/.claude-fw/projects/p/memory/note.md")}"
guard allow Write "{\"file_path\":$(j "$HOME/.claude/projects/p/memory/note.md")}"
guard deny  Bash  "{\"command\":$(j "echo x >> ~/.claude-fw/settings.json")}"
guard allow Bash  "{\"command\":$(j "cat ~/.claude-fw/settings.json")}"

echo "passed: $PASS, failed: $FAIL"
[ "$FAIL" = 0 ]
