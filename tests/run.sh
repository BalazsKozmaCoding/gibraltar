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
check 'grep -q "call \`sudo\` themselves" "$ROOT/rules/sysaudit.md"'                   # an agent must know it: the scripts run as the user
check 'grep -q "they call sudo themselves" "$ROOT/sysaudit"'                       # and so says the draft of step.conf
check 'grep -q "the program is already at v0.2" "$ROOT/docs/install.md"'           # an update that stops has moved the program
check 'grep -q "0.1 deletes everything below" "$ROOT/docs/install.md"'             # the way back can lose text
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

# --- status says which changeset undo takes when the numbers do not; a sudo changeset without a terminal ---
fresh status-top
sa apply 1 >/dev/null; sa apply 3 >/dev/null
check '! sa status | grep -q "the one undo takes back"'
sa apply 2 >/dev/null
check 'sa status | grep -q "the one undo takes back, is 0002"'
check 'sa undo 2 >/dev/null && ! sa status | grep -q "the one undo takes back"'
d="$(sa new root)"; sed -i 's/^sudo=no/sudo=yes/' "$d/step.conf"
mkdir -p "$TMP/nosudo"; printf '#!/bin/sh\nexit 1\n' > "$TMP/nosudo/sudo"; chmod +x "$TMP/nosudo/sudo"
check 'PATH="$TMP/nosudo:$PATH" sa apply root </dev/null 2>&1 | grep -q "sysaudit apply 0004"'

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

# --- a fresh machine: no git name, no hostname command, no column, no python3 -------------------
CUR=bare
( unset GIT_AUTHOR_NAME GIT_AUTHOR_EMAIL GIT_COMMITTER_NAME GIT_COMMITTER_EMAIL EMAIL SYSAUDIT_DIR
  export HOME="$TMP/bare/home" XDG_CONFIG_HOME="$TMP/bare/home/.config" GIT_CONFIG_NOSYSTEM=1
  export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=user.useConfigOnly GIT_CONFIG_VALUE_0=true
  mkdir -p "$HOME" "$TMP/bare/bin"
  for p in /usr/bin /bin; do for f in "$p"/*; do n="${f##*/}"; case "$n" in hostname|column|python3*) ;; *) ln -s "$f" "$TMP/bare/bin/$n" 2>/dev/null ;; esac; done; done
  git="$(command -v git)"; ln -sf "$git" "$TMP/bare/bin/git"
  full="$PATH"; PATH="$TMP/bare/bin"
  out="$(sa init "$HOME/code/records" 2>&1)"
  check 'grep -q "python3 is not installed" <<<"$out"'
  d="$(sa new first)"; echo 'true' >> "$d/up.sh"
  out="$(sa apply first 2>&1)"
  check '! grep -q "commit failed" <<<"$out"'
  check_eq "$(git -C "$HOME/code/records" log --format=%an | sort -u)" "$(id -un)" "commits without a git name"
  check_eq "$(git -C "$HOME/code/records" status --porcelain)" "" "everything committed"
  check_eq "$(tail -1 "$HOME/code/records/journal.tsv" | cut -f2)" "$(uname -n)" "host without hostname"
  check 'sa log | grep -q "0001-first"'
  check '! sa guard status 2>/dev/null && sa guard status 2>&1 | grep -q "needs python3"'
  check '[ ! -e "$HOME/.gitconfig" ]'
  # no runtime folder: a lock of one's own, not one file for every user of the computer
  ( unset XDG_RUNTIME_DIR; sa new second >/dev/null )
  check '[ -O "/run/user/$(id -u)/sysaudit.lock" ] || [ -O "/tmp/sysaudit-$(id -u)/sysaudit.lock" ]'
  check '[ -d "$(sa path second)" ]'
  check '! sa init "$HOME/.local/share/records" 2>/dev/null && [ ! -e "$HOME/.local/share/records" ]'
  check_eq "$(sa where)" "$HOME/code/records" "the refused folder is not taken"
  PATH="$full"; echo "$PASS $FAIL" > "$TMP/bare/counts" )
read -r PASS FAIL < "$TMP/bare/counts"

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
sed -i "s|-I .*/claude/guard.py|-I /old/gibraltar/claude/guard.py|" "$CLAUDE_CONFIG_DIR/settings.json"   # the tool's folder moved
sa guard install >/dev/null
check_eq "$(grep -c guard.py "$CLAUDE_CONFIG_DIR/settings.json")" "1" "one hook after the tool's folder moved"
check 'grep -qF "$ROOT/claude/guard.py" "$CLAUDE_CONFIG_DIR/settings.json"'
check 'sa guard install codex 2>&1 | grep -q "no guard for"'
sa guard uninstall >/dev/null
check 'sa guard status | grep -q "^hook:   not installed"'
check 'sa guard status | grep -q "^import: not installed"'
check_eq "$(cat "$CLAUDE_CONFIG_DIR/CLAUDE.md")" "$(printf '# My rules\n\nKeep this.')" "user text kept"
check 'grep -q "^## System changes: sysaudit" "$RF"'                         # shared rules kept
# files that are links into a dotfiles folder stay links, with their permissions, in install and uninstall
dots="$TMP/dots"; mkdir -p "$dots" "$TMP/claude-l" "$TMP/config-l/agents"
printf '{\n  "model": "x"\n}\n' > "$dots/settings.json"; chmod 600 "$dots/settings.json"
printf '# Mine\n' > "$dots/CLAUDE.md"; printf '# All agents\n' > "$dots/AGENTS.md"; cp -rp "$dots" "$TMP/dots-before"
ln -s ../dots/settings.json "$TMP/claude-l/settings.json"; ln -s "$dots/CLAUDE.md" "$TMP/claude-l/CLAUDE.md"
ln -s "$dots/AGENTS.md" "$TMP/config-l/agents/AGENTS.md"
links() { [ -L "$TMP/claude-l/settings.json" ] && [ -L "$TMP/claude-l/CLAUDE.md" ] && [ -L "$TMP/config-l/agents/AGENTS.md" ]; }
CLAUDE_CONFIG_DIR="$TMP/claude-l" XDG_CONFIG_HOME="$TMP/config-l" sa guard install >/dev/null
check 'links'
check 'grep -q guard.py "$dots/settings.json" && grep -q sysaudit:begin "$dots/CLAUDE.md" && grep -q sysaudit:begin "$dots/AGENTS.md"'
check_eq "$(stat -c %a "$dots/settings.json")" "600" "permissions kept"
CLAUDE_CONFIG_DIR="$TMP/claude-l" XDG_CONFIG_HOME="$TMP/config-l" sa guard uninstall >/dev/null
CLAUDE_CONFIG_DIR="$TMP/claude-l" XDG_CONFIG_HOME="$TMP/config-l" sa rules uninstall >/dev/null
check 'links'
check 'diff -r "$TMP/dots-before" "$dots"'
# the rules command on its own, with a file argument (an agent that reads its own file)
printf 'Mine.\n' > "$TMP/other-agent.md"
sa rules install "$TMP/other-agent.md" >/dev/null
check 'sa rules status "$TMP/other-agent.md" | grep -q "^rules:  installed"'
check 'head -1 "$TMP/other-agent.md" | grep -qx "Mine."'
sa rules uninstall "$TMP/other-agent.md" >/dev/null
check_eq "$(cat "$TMP/other-agent.md")" "Mine." "rules removed, the rest kept"
check 'sa rules status | grep -q "^rules:  installed"'                        # default file untouched
unset CLAUDE_CONFIG_DIR

# --- a block without its end line -----------------------------------------------------------------
# Taking such a block out would take the user's text below it: install and uninstall change nothing and say so.
CUR=unclosed
export CLAUDE_CONFIG_DIR="$TMP/claude-u"; mkdir -p "$CLAUDE_CONFIG_DIR" "$TMP/config-u"
for m in sysaudit syschange; do
  printf 'Mine.\n\n<!-- %s:begin -->\nold rules\nMY OWN TEXT\n' "$m" > "$TMP/open.md"
  cp "$TMP/open.md" "$TMP/open.before"; cp "$TMP/open.md" "$CLAUDE_CONFIG_DIR/CLAUDE.md"
  for verb in install uninstall; do
    rc=0; out="$(sa rules $verb "$TMP/open.md" 2>&1)" || rc=$?
    check_eq "$rc" 1 "rules $verb without an end line ($m): exit code"
    check 'grep -qF "the line <!-- $m:end --> is missing" <<<"$out"'
    check '! grep -qE "removed|installed" <<<"$out"'
    check 'cmp -s "$TMP/open.before" "$TMP/open.md"'
    rc=0; out="$(XDG_CONFIG_HOME="$TMP/config-u" sa guard $verb 2>&1)" || rc=$?
    check_eq "$rc" 1 "guard $verb without an end line ($m): exit code"
    check 'grep -qF "$CLAUDE_CONFIG_DIR/CLAUDE.md: the line <!-- $m:end --> is missing" <<<"$out"'
    check '! grep -qE "removed|installed" <<<"$out"'
    check 'cmp -s "$TMP/open.before" "$CLAUDE_CONFIG_DIR/CLAUDE.md"'
    check '[ ! -e "$CLAUDE_CONFIG_DIR/settings.json" ] && [ ! -e "$TMP/config-u/agents/AGENTS.md" ]'   # nothing else either
  done
  check 'sa rules status "$TMP/open.md" | grep -q "^rules:  broken"'
  check 'XDG_CONFIG_HOME="$TMP/config-u" sa guard status | grep -q "^import: broken"'
done
# an open block above a whole one: the text between them stays too
printf '<!-- sysaudit:begin -->\nMY OWN TEXT\n<!-- sysaudit:begin -->\nrules\n<!-- sysaudit:end -->\n' > "$TMP/open.md"
cp "$TMP/open.md" "$TMP/open.before"
check '! sa rules uninstall "$TMP/open.md" 2>/dev/null'
check 'cmp -s "$TMP/open.before" "$TMP/open.md"'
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
  check 'ocg bash "{\"command\":\"sudo apt install cowsay\"}" | grep -q "^deny Stopped by the gibraltar guard"'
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
guard deny  Write "{\"file_path\":$(j "$HOME/.claude-work/settings.json")}"
guard deny  Edit  "{\"file_path\":$(j "$HOME/.claude-work/CLAUDE.md")}"
guard deny  Write "{\"file_path\":$(j "$HOME/.claude-work/skills/x/SKILL.md")}"
guard allow Write "{\"file_path\":$(j "$HOME/.claude-work/projects/p/memory/note.md")}"
guard allow Write "{\"file_path\":$(j "$HOME/.claude/projects/p/memory/note.md")}"
guard deny  Bash  "{\"command\":$(j "echo x >> ~/.claude-work/settings.json")}"

# Commands of several lines: each case ends with a line %%.
cases() { # allow|deny, the cases on standard input
  local c="" line
  while IFS= read -r line; do
    if [ "$line" = "%%" ]; then guard "$1" Bash "{\"command\":$(j "$c")}"; c=""
    else c+="${c:+$'\n'}$line"; fi
  done
}

# Saved conversations, in a home folder of their own: the guard only reads the command, nothing is run.
REAL_HOME="$HOME" REAL_CFG="${CLAUDE_CONFIG_DIR-}"; export HOME="$TMP/home" CLAUDE_CONFIG_DIR="$TMP/profile3"
PA="$HOME/.claude/projects/-p-a" PC="$HOME/.claude-two/projects/-p-c" PD="$CLAUDE_CONFIG_DIR/projects/-p-d"
mkdir -p "$PA/memory" "$PA/s1/subagents" "$PA/s1/tool-results" "$PC" "$PD"
touch "$PA/s1.jsonl" "$PA/s1/subagents/agent-1.jsonl" "$PC/s2.jsonl" "$PD/s3.jsonl"
ln -s "$PA" "$PC-link"
for f in "$PA/s1.jsonl" "$PA/s1/subagents/agent-1.jsonl" "$PC/s2.jsonl" "$PD/s3.jsonl" "$PC-link/s1.jsonl"; do
  guard deny Write "{\"file_path\":$(j "$f")}"
  guard deny Edit  "{\"file_path\":$(j "$f")}"
  guard deny Bash  "{\"command\":$(j "rm -f '$f'")}"
done
guard allow Write "{\"file_path\":$(j "$PA/memory/note.md")}"
guard allow Edit  "{\"file_path\":$(j "$PC/memory/MEMORY.md")}"
while IFS= read -r c; do guard deny Bash "{\"command\":$(j "$c")}"; done <<'EOF'
rm ~/.claude/projects/-p-a/*.jsonl
rm "$HOME/.claude-two/projects/-p-c/s2.jsonl"
rm -rf ${HOME}/.claude/projects/-p-a
rm -rf ~/.claude/projects/-p-a/s1
rm -rf ~/.claude*/projects/*probe*
rm -rf ~/.claude-two
rm -rf ~/.claude/projects/*
cd ~/.claude/projects/-p-a && rm s1.jsonl
cd ~/.claude && rm -rf projects/-p-a
P=~/.claude/projects/-p-a; rm "$P/s1.jsonl"
P=~/.claude/projects; rm -rf "$P/$(date)"
F=$(ls -t ~/.claude/projects/*/*.jsonl | head -1); rm "$F"
for f in ~/.claude/projects/*/*.jsonl; do rm "$f"; done
find ~/.claude/projects -name '*.jsonl' -mtime +30 -delete
find ~/.claude/projects -mtime +30 -exec rm {} \;
find ~/.claude/projects -name '*.jsonl' | xargs rm -f
find ~/.claude/projects -name '*.jsonl' | while read -r f; do rm "$f"; done
ls && sudo rm ~/.claude/projects/-p-a/s1.jsonl
bash -c 'rm ~/.claude/projects/-p-a/s1.jsonl'
mv ~/.claude/projects/-p-a/s1.jsonl /tmp/
mv ~/.claude-two ~/.claude-old
mv /tmp/new.jsonl ~/.claude/projects/-p-a/s1.jsonl
cp /dev/null ~/.claude/projects/-p-a/s1.jsonl
cp ~/elsewhere/s1.jsonl ~/.claude/projects/-p-a/
rsync -a --delete /tmp/x/ ~/.claude/projects/
sed -i 's/a/b/' ~/.claude/projects/-p-a/s1.jsonl
perl -pi -e 's/a/b/' ~/.claude/projects/-p-a/s1.jsonl
echo x >> ~/.claude/projects/-p-a/s1.jsonl
: > ~/.claude/projects/-p-a/s1.jsonl
jq . x | tee ~/.claude/projects/-p-a/s1.jsonl
truncate -s 0 ~/.claude/projects/-p-a/s1.jsonl
gzip ~/.claude/projects/-p-a/s1.jsonl
dd if=/dev/null of=~/.claude/projects/-p-a/s1.jsonl
claude purge
EOF
guard deny Bash "{\"command\":$(j "bash <<'E'
rm ~/.claude/projects/-p-a/s1.jsonl
E")}"
while IFS= read -r c; do guard allow Bash "{\"command\":$(j "$c")}"; done <<'EOF'
cat ~/.claude/projects/-p-a/s1.jsonl | tail -5 > /tmp/out.txt
grep -c "rm -rf ~/.claude/projects" ~/.claude/projects/-p-a/s1.jsonl 2>/dev/null
jq . < ~/.claude/projects/-p-a/s1.jsonl | tee /tmp/out.json
tee /tmp/copy < ~/.claude/projects/-p-a/s1.jsonl
cp ~/.claude/projects/-p-a/s1.jsonl /tmp/
cp ~/.claude/projects/-p-a/s1.jsonl ~/.claude-two/projects/-p-c/
rsync -a ~/.claude/projects/ /tmp/backup/
gzip -c ~/.claude/projects/-p-a/s1.jsonl > /tmp/s1.gz
find ~/.claude/projects -name '*.jsonl' -exec grep -l x {} +
find ~ -name '*.pyc' -delete
find ~/.claude/projects -name '*.jsonl' | xargs wc -l
python3 ~/.claude/skills/sessions/bin/sessions.py virtual-combine --apply
python3 ~/.claude/skills/sessions/bin/session_digest.py --file ~/.claude/projects/-p-a/s1.jsonl > "$(mktemp)"
cd ~/.claude/projects/-p-a/memory && rm old.md && grep -v old MEMORY.md > M.new && mv M.new MEMORY.md
M=~/.claude/projects/-p-a/memory; rm $M/a.md && sed -i '/a.md/d' $M/MEMORY.md
echo x >> ~/.claude/projects/-p-a/memory/MEMORY.md
cp ~/.claude/projects/-p-a/memory/a.md ~/.claude-two/projects/-p-c/memory/
cp ~/.claude/projects/-p-a/s1/tool-results/a.jpg /tmp/
(cd ~/.claude/projects/-p-a && ls); rm data.jsonl
rm -rf /tmp/h/.claude/projects
rm ./logs/x.jsonl
claude -p "purge the cache"
git commit -m "rm ~/.claude/projects/-p-a/s1.jsonl is blocked; so is mv"
EOF
guard allow Bash "{\"command\":$(j "cat > /tmp/notes.md <<'E'
rm ~/.claude/projects/-p-a/s1.jsonl
E")}"
# Here-documents that a shell may run, and ones that are only text or only read.
cases deny <<'CASES'
cat <<'E' | bash
rm ~/.claude/projects/-p-a/s1.jsonl
E
%%
cat <<'E' | sudo bash -s foo
cd ~/.claude/projects/-p-a
rm s1.jsonl
E
%%
bash -s foo <<'E'
rm ~/.claude/projects/-p-a/s1.jsonl
E
%%
(cat <<'E') | sh
rm -rf ~/.claude/projects/-p-a
E
%%
bash -c "$(cat <<'E'
rm ~/.claude/projects/-p-a/s1.jsonl
E
)"
%%
cat > /tmp/x.sh <<'E'
find ~/.claude/projects -name '*.jsonl' -delete
E
bash /tmp/x.sh
%%
cat > /tmp/notes.md <<E
$(rm ~/.claude/projects/-p-a/s1.jsonl)
E
%%
CASES
cases allow <<'CASES'
cat <<'E' | bash
wc -l ~/.claude/projects/-p-a/s1.jsonl
E
%%
cat <<'E' | grep -c rm
rm ~/.claude/projects/-p-a/s1.jsonl
E
%%
cat > /tmp/x.sh <<'E'
rm ~/.claude/projects/-p-a/s1.jsonl
E
bash -n /tmp/x.sh
%%
python3 - <<'E'
import os, subprocess
n = os.path.getsize(os.path.expanduser('~/.claude/projects/-p-a/s1.jsonl'))
if n > 5: subprocess.run(['ls'])
E
%%
cat > /tmp/notes.md <<E
$(wc -l ~/.claude/projects/-p-a/s1.jsonl)
E
%%
CASES
check_eq "$(find "$HOME" "$CLAUDE_CONFIG_DIR" -name '*.jsonl' | wc -l)" "4" "the conversations are still there"
export HOME="$REAL_HOME"
if [ -n "$REAL_CFG" ]; then export CLAUDE_CONFIG_DIR="$REAL_CFG"; else unset CLAUDE_CONFIG_DIR; fi
guard allow Bash  "{\"command\":$(j "cat ~/.claude-work/settings.json")}"

# Text in a command is not a command: here-documents written to a file, commit messages. What a shell runs
# in them, or after them, still counts.
cases allow <<'CASES'
git commit -q -m "Merge main: install guide" --trailer "$(python3 ~/.claude/skills/x/x.py --trailer)" && git log -1
%%
git -C ~/code/x commit -am 'Docs: how to apt install ripgrep' --trailer="$(python3 ~/.claude/skills/x/x.py)"
%%
git commit -F - <<'E'
Explain systemctl enable
E
%%
git commit -m "$(cat <<'E'
Explain systemctl enable (it's a "system change")
E
)"
%%
cat > docs/runbook.md <<'E'
Later: `install -D -m 644 x.ttf ~/.local/share/fonts/x.ttf`
E
git add -A; git commit -qm "Runbook"
%%
cat > up.sh <<'E'
sudo apt-get install -y cowsay
E
cat > down.sh <<'E'
sudo apt-get remove -y cowsay
E
chmod +x up.sh down.sh; bash -n up.sh && bash -n down.sh && sysaudit apply 3
%%
python3 - "$S/task.txt" <<'E'
import sys
open(sys.argv[1], 'w').write('what a rename would touch: ~/.config and ~/.local')
E
(cd ~/code/x && claude --bg --name "Rename" "$(cat $S/task.txt)") 2>&1 | head -1
%%
claude -p "$(cat <<'E'
Is sudo apt install cowsay right?
E
)"
%%
cat <<'E' | grep -c apt
sudo apt install cowsay
E
%%
cat > empty.txt <<'E'
E
git commit -m "touch ~/.config"
%%
CASES
cases deny <<'CASES'
bash <<'E'
cp a ~/.config/x
E
%%
sudo bash -s foo <<'E'
cp a ~/.config/x
E
%%
cat <<'E' | bash
cp a ~/.config/x
E
%%
(cat <<'E') | sudo sh
cp a ~/.config/x
E
%%
cat <<'E' | tee x.txt | ./run
cp a ~/.config/x
E
%%
bash -c "$(cat <<'E'
cp a ~/.config/x
E
)"
%%
eval "$(cat <<'E'
sudo apt install cowsay
E
)"
%%
cat > /tmp/x.sh <<'E'
sudo apt install cowsay
E
bash /tmp/x.sh
%%
cat > /tmp/x.sh <<'E'
sudo apt install cowsay
E
chmod +x /tmp/x.sh && /tmp/x.sh
%%
{ cat <<'E'
sudo apt install cowsay
E
} > x.sh; . ./x.sh
%%
tee /tmp/a <<'E'
sudo apt install cowsay
E
mv /tmp/a /tmp/b.sh; S=/tmp/b.sh; timeout 60 bash "$S"
%%
tee /tmp/a <<'E'
sudo apt install cowsay
E
mv /tmp/a /tmp/b.sh; bash /tmp/b.sh
%%
cat > x.sh <<'E'
sudo apt install cowsay
E
dbus-run-session -- ./x.sh
%%
cat > /tmp/notes <<E
$(cp a ~/.config/x)
E
%%
cat > ~/.config/foo <<'E'
x
E
%%
cat <<'E' > ~/.config/foo
x
E
%%
cat > notes.md <<'E'
text
E
cp notes.md ~/.config/foo
%%
python3 - <<'E'
import os
os.system('cp a ~/.config/x')
E
%%
python3 - <<'E'
import subprocess
subprocess.run('sudo apt install cowsay', shell=True)
E
%%
python3 - <<'E'
open('/tmp/x.sh', 'w').write('sudo apt install cowsay')
E
bash /tmp/x.sh
%%
cat > x.py <<'E'
import os
os.system('sudo apt install cowsay')
E
python3 x.py
%%
ssh host <<'E'
sudo apt install cowsay
E
%%
git commit -m "x" && cp a ~/.config/foo
%%
git commit -m "install $(cp a ~/.config/foo)"
%%
git commit -m 'it is' -m "`cp a ~/.config/foo`"
%%
echo "<<E"
sudo apt install cowsay
E
%%
cat > notes.md <<'E'
no end: sudo apt install cowsay
%%
CASES
# Only real changes are refused: commands from real sessions and from setting up tools on new machines.
cases allow <<'CASES'
cp ~/.config/app/settings.json /tmp/settings.json
%%
S=/tmp/trial; mkdir -p $S; cp -a ~/.config/nvim $S/home/
%%
for w in a b; do cp ~/.local/share/fonts/x-$w.ttf $T/fonts/; done
%%
ln -sf "$(readlink -f ~/.local/bin/claude)" /tmp/trial/claude
%%
F=~/.config/app/x.json; cp $F /tmp/x.json; rm -f /tmp/y
%%
python3 loop.py test install-guide-trial --limit 75m -- python3 ~/.claude/skills/x/x.py
%%
git branch install-guide-trial; ls ~/.claude/skills
%%
cat ~/records/2026/2026-11-20/08-reader/up.sh | head -40; bash -n ~/records/2026/2026-11-20/08-reader/up.sh
%%
grep -n "sudo apt install\|systemctl enable" README.md; command -v useradd kwriteconfig6
%%
echo "next: sudo apt install tmux, then ln -s x ~/.local/bin/x"
%%
getent passwd | cut -d: -f1; awk -F: '{print $1}' /etc/passwd; systemctl is-active ufw firewalld
%%
apt-get -s install tmux | tail -3; apt-get install --simulate tmux
%%
sed -i 's#/usr/share/a.png#/usr/share/b.png#' docs/x.md
%%
git merge -m "Merge: apt install notes" topic; gh pr create --title "Docs: apt install" --body "run sudo apt install x"
%%
dnf search tmux; rpm -qi tmux; rpm -q --list tmux; pacman -Ss tmux; pacman -Qi tmux; pacman -Si tmux
%%
docker run --rm fedora dnf install -y tmux
%%
curl -fsSLo /tmp/x.tar.gz https://example.com/x.tar.gz; tar -xzf /tmp/x.tar.gz -C /tmp/x; tar -czf /tmp/c.tgz -C ~/.config app
%%
git clone https://example.com/x ~/code/x; git clone ~/.local/share/x /tmp/x
%%
export HOME=/tmp/trial/home; mkdir -p $HOME/.config/app ~/.local/bin
%%
CASES
cases deny <<'CASES'
install -Dm755 x ~/.local/bin/x
%%
/bin/rm ~/.config/app/x.json
%%
t=~/.local/bin/accounts; [ -e "$t" ] || ln -s ~/code/x/bin/accounts "$t"
%%
f=~/.config/app/x.json; printf '{}\n' > $f
%%
f=~/.config/app/x.json; printf '{}\n' > $f; cat > notes.md <<'E'
text
E
%%
for s in a b; do t=~/.claude/skills/$s; ln -s "$PWD/skills/$s" "$t"; done
%%
printf 'x\n' > "$HOME/.config/app/x"
%%
cp -t ~/.config/app x y
%%
cp x ~/.config/app/x -v
%%
install -d ~/.config/app ~/.local/share/app
%%
cd ~/.config/app && cp ~/.config/other/x .
%%
rsync --remove-source-files ~/.config/app/x /tmp/
%%
mv ~/.config/app/x /tmp/
%%
git clone -q https://example.com/x.nvim ~/.local/share/x.nvim && echo ok
%%
D=~/.local/share/x.nvim; git clone -q https://example.com/x.nvim "$D" && git -C "$D" checkout -q 1234
%%
curl -fsSL -o ~/.local/bin/x https://example.com/x
%%
tar -xzf x.tar.gz -C ~/.local/opt
%%
sudo dnf install -y tmux
%%
dnf -y remove tmux
%%
sudo rpm -Uvh x.rpm
%%
sudo pacman -S --needed tmux
%%
sudo pacman -Syu --noconfirm
%%
yay -S x
%%
sudo zypper in tmux
%%
bash -c 'useradd x'
%%
sudo -n ufw allow 22
%%
bash ~/records/2026/2026-11-20/08-reader/up.sh
%%
cd ~/records/2026 && ./2026-11-20/08-reader/down.sh
%%
echo "apt install tmux" | sh
%%
echo "x $(cp a ~/.config/app/x)"
%%
cp "$(rm ~/.config/app/x; echo a)" /tmp/
%%
export HOME=/tmp/trial/home; sudo apt install tmux
%%
CASES
# Programs run through another one, and the other ways to write the same change.
cases deny <<'CASES'
pkexec useradd x
%%
doas pacman -S tmux
%%
su -c 'useradd x'
%%
su - root -c "dnf install tmux"
%%
env LANG=C kwriteconfig6 --file kwinrc --key a b
%%
nice -n5 ufw allow 22
%%
sudo -u root ufw enable
%%
sudo env X=1 dnf install tmux
%%
if true; then kwriteconfig6 --file x --key a b; fi
%%
yes | pacman -S tmux
%%
printf 'b\n' | xargs sudo pacman -S
%%
eval "kwriteconfig6 --file x --key a b"
%%
sed -i 's/a/b/' ~/.config/app/x
%%
sed -i -e 's/a/b/' ~/.config/app/x
%%
sed -i ~/.config/app/x -e 's/a/b/'
%%
sed --in-place=.bak 's/a/b/' ~/.bashrc
%%
sed -n p x; sed -i /foo/d ~/.config/app/x
%%
echo x > ~/.config/app/x
%%
echo "cp a ~/.config/x" > /tmp/s.sh; bash /tmp/s.sh
%%
cd ~/.config/app; cp /tmp/x ./x ~/.config/app/
%%
cd /tmp && cp x ~/.config/app/
%%
sh -c "cp a ~/.config/x"
%%
find . -name x -exec cp {} ~/.config/app/ \;
%%
ls | xargs -I{} cp {} ~/.config/app/
%%
{ cp a ~/.config/x; }
%%
sudo cp a /etc/x
%%
cp a ~/.config/x 2>/dev/null
%%
ln -s a ~/.config/x # note
%%
CASES
cases allow <<'CASES'
command -v useradd dnf pacman
%%
env | grep passwd; which ufw
%%
CASES
# Every rule at every place where a command can stand.
check 'python3 -I "$ROOT/tests/guard_table.py"'
check 'python3 -I "$ROOT/tests/guard_regressions.py"'                         # what version 0.1 stopped is still stopped
# The refusal says that nothing was run, what matched, and what to do when it is only text.
out="$(printf '{"tool_name":"Bash","tool_input":{"command":"cp a ~/.config/x"},"cwd":"/tmp"}' | python3 -I "$GUARD")"
check 'grep -qF "What matched: \`cp a ~/.config\`" <<<"$out"'
check 'grep -qF "git commit -F <file>" <<<"$out"'
check 'grep -qF "Nothing was run and nothing was changed" <<<"$out"'
check 'grep -qF "$ROOT/sysaudit" <<<"$out"'
check '! grep -qF "also calls sysaudit" <<<"$out"'
out="$(printf '{"tool_name":"Bash","tool_input":{"command":"d=$(~/x/sysaudit new a); cp a ~/.config/x; ~/x/sysaudit apply a"},"cwd":"/tmp"}' | python3 -I "$GUARD")"
check 'grep -qF "also calls sysaudit" <<<"$out"'

# --- two sets: system changes and dev changes (dev/) ---------------------------------------------
# A step whose up.sh writes $OUT/<name> and whose down.sh removes it; --dev puts it below dev/.
mkstep() { # name [--dev] -> its folder
  local d; d="$(sa new ${2:-} "$1")"
  sed -i "s/^title=\"\"/title=\"step $1\"/" "$d/step.conf"
  printf 'touch "$OUT/%s"\n' "$1" >> "$d/up.sh"; printf 'rm -f "$OUT/%s"\n' "$1" >> "$d/down.sh"
  echo "$d"
}
# s1 (system, 0001), d1 (dev, 0002), s2 (system, 0003), d2 (dev, 0004); applied in that order unless
# a second argument says no.
fresh_sets() { # name [noapply]
  CUR="$1"
  export SYSAUDIT_DIR="$TMP/$1/data" OUT="$TMP/$1/out"
  mkdir -p "$OUT"; sa init "$SYSAUDIT_DIR" >/dev/null
  S1="$(mkstep s1)" D1="$(mkstep d1 --dev)" S2="$(mkstep s2)" D2="$(mkstep d2 --dev)"
  [ -n "${2:-}" ] || for i in 1 2 3 4; do sa apply $i >/dev/null; done
}
conf_set() { sed -i "s|^$2=.*|$2=\"$3\"|" "$1/step.conf"; }   # folder key value
markers() { local n; for n in s1 d1 s2 d2; do [ -e "$OUT/$n" ] && printf '%s ' $n; done; }

# 12, 14: folders, shared numbering, ids without a set
fresh_sets sets-new noapply
check_eq "$D1" "$SYSAUDIT_DIR/dev/$MONTH/0002-d1" "dev step below dev/"
check_eq "$S2" "$SYSAUDIT_DIR/$MONTH/0003-s2" "system step numbered after a dev one"
check_eq "$(sa show 2 | head -1)" "== 0002-d1: step d1" "a dev id resolves like any other"
check 'sa show 2 | grep -q "^set:        dev"'
check 'awk -F"\t" "\$3==\"0002-d1\" && \$4==\"new\"" "$SYSAUDIT_DIR/journal.tsv" | grep -q "(dev)"'
conf_set "$D2" requires 0003
check '{ sa apply 4 2>&1 || true; } | grep -q "requires 0003-s2, which is not applied"'
# 13: two new at once, one of them dev: two numbers
( sa new p >/dev/null & sa new --dev q >/dev/null & wait )
check_eq "$(sa status --all | awk '$1 ~ /^000[56]/ {print substr($1, 1, 4)}' | sort | tr '\n' ' ')" "0005 0006 " "parallel new: two numbers"
check '{ sa new --dev 2>&1 || true; } | grep -q usage'

# 1, 2: undo within the set
fresh_sets sets-undo
out="$(sa undo 3 2>&1)"
check 'printf "%s\n" "$out" | grep -q "0003-s2: reverted"'
check 'printf "%s\n" "$out" | grep -q "1 dev changesets were applied after it; none builds on it"'
check_eq "$(markers)" "s1 d1 d2 " "undo s2 kept the dev steps"
sa apply 3 >/dev/null
check '{ sa undo 1 2>&1 || true; } | grep -q "0001-s1 is not the newest applied system changeset: 1 applied after it, the newest 0003"'
check '{ sa undo 2 2>&1 || true; } | grep -q "0002-d1 is not the newest applied dev changeset"'
check 'sa undo 4 >/dev/null && sa undo 2 >/dev/null'           # dev newest first, system untouched
check_eq "$(markers)" "s1 s2 " "dev steps undone, system kept"

# 3, 5: the other set builds on it (requires=, supersedes=)
for key in requires supersedes; do
  fresh_sets "sets-$key" noapply
  conf_set "$D2" "$key" 0003
  for i in 1 2 3 4; do sa apply $i >/dev/null; done
  out="$(sa undo 3 2>&1)"
  check 'printf "%s\n" "$out" | grep -q "0004-d2 (dev) is applied and requires 0003-s2: undo 0004-d2 first"'
  check_eq "$(markers)" "s1 d1 s2 d2 " "$key: nothing undone"
  check 'sa status | grep -A1 "^(held by dev changes" | grep -q "^  0003-s2 .*<- 0004-d2)"'
  check 'sa show 3 | grep -q "needed by:  0004 (dev, applied)" || [ "$key" = supersedes ]'
done
check 'sa status | grep "^0003-s2" | grep -q "superseded.* -> 0004 (dev)"'
check 'sa show 3 | grep -q "superseded by: 0004-d2 (dev)"'

# 4: a system step that requires a dev one
fresh_sets sets-sysreq noapply
conf_set "$S2" requires 0002
for i in 1 2 3 4; do sa apply $i >/dev/null; done
sa undo 4 >/dev/null
check '{ sa undo 2 2>&1 || true; } | grep -q "0003-s2 (system) is applied and requires 0002-d1"'
check '[ -e "$OUT/d1" ]'

# 6, 7: the same file in touches= of both sets
fresh_sets sets-overlap noapply
conf_set "$S2" touches "$HOME/.config/x.conf"
conf_set "$D2" touches "~/.config/x.conf (its key)"
for i in 1 2 3 4; do sa apply $i >/dev/null; done
out="$(sa undo 3 2>&1)"
check 'printf "%s\n" "$out" | grep -q "0003-s2: dev changesets applied after it hold it in place"'
check 'printf "%s\n" "$out" | grep -q "0004-d2   changes the same files: ~/.config/x.conf"'
check 'printf "%s\n" "$out" | grep -q "sysaudit revert 0003"'
check '[ -e "$OUT/s2" ]'
check '{ sa revert 3 "t" 2>&1 || true; } | grep -q "changesets applied after it change the same files"'
check 'sa revert 3 "t" --overlap-ok | grep -q "0005-revert-s2: applied"'
check '[ -d "$SYSAUDIT_DIR/$MONTH/0005-revert-s2" ]'             # a revert stays in its step's set
check_eq "$(markers)" "s1 d1 d2 " "revert took back s2 only"
# 8: amend under an overlapping later dev step
sa undo 5 >/dev/null
check '{ sa amend 3 "x" 2>&1 || true; } | grep -q "build on it or change the same files"'
check_eq "$(awk -F'\t' '$4=="amend"' "$SYSAUDIT_DIR/journal.tsv" | wc -l)" "0" "refused amend not journaled"
fresh_sets sets-amend
check 'sa amend 3 "x" | grep -q "open for editing"'             # newest system step, no overlap

# 9, 10: rewind within the set, checked before anything runs
fresh_sets sets-rewind noapply
conf_set "$D2" requires 0003
for i in 1 2 3 4; do sa apply $i >/dev/null; done
out="$(sa rewind 1 --yes 2>&1)"
check 'printf "%s\n" "$out" | grep -q "Nothing was undone"'
check 'printf "%s\n" "$out" | grep -q "0004-d2   builds on it (0003-s2)"'
check_eq "$(markers)" "s1 d1 s2 d2 " "refused rewind changed nothing"
fresh_sets sets-rewind2
out="$(sa rewind 1 --yes 2>&1)"
check 'printf "%s\n" "$out" | grep -q "these system changesets will be undone"'
check_eq "$(markers)" "s1 d1 d2 " "rewind undid the system step only"

# 11: a dev step that requires it is being applied right now
fresh_sets sets-busy noapply
conf_set "$D2" requires 0003
for i in 1 2 3; do sa apply $i >/dev/null; done
lf="$XDG_RUNTIME_DIR/sysaudit-step-$(printf %s "$(realpath -m "$SYSAUDIT_DIR")/0004-d2" | sha256sum | cut -c1-12).lock"
flock "$lf" sleep 3 & sleep 0.3
check '{ sa undo 3 2>&1 || true; } | grep -q "0004-d2 requires 0003-s2 and is being applied right now"'
wait

# 15: replay keeps one order across the sets
fresh_sets sets-replay noapply
conf_set "$D2" requires 0003
for i in 1 2 3 4; do sa apply $i >/dev/null; done
awk -F'\t' -v OFS='\t' 'NR>1 {$2="old-host"} {print}' "$SYSAUDIT_DIR/journal.tsv" > "$TMP/j" && cat "$TMP/j" > "$SYSAUDIT_DIR/journal.tsv"
rm -f "$OUT"/*
check 'sa replay | grep -q "replay: done"'
check_eq "$(awk -F'\t' -v h="$(hostname)" '$2==h && $4=="up" {print $3}' "$SYSAUDIT_DIR/journal.tsv" | tr '\n' ' ')" \
  "0001-s1 0002-d1 0003-s2 0004-d2 " "replay order across sets"

# 16-18: refile
fresh_sets sets-refile
check 'sa refile 2 system "a system change after all" | grep -q "refile: 1 changesets moved"'
check '[ -d "$SYSAUDIT_DIR/$MONTH/0002-d1" ] && [ ! -e "$D1" ]'
check_eq "$(sa status | awk '$1=="0002-d1" {print $2, $5}')" "applied ok" "refiled: same state, hash ok"
check_eq "$(awk -F'\t' '$3=="0002-d1" && $4=="refile" {print $9}' "$SYSAUDIT_DIR/journal.tsv")" "to system: a system change after all" "refile row"
check_eq "$(git -C "$SYSAUDIT_DIR" status --porcelain)" "" "refile committed"
check '{ sa refile 2 dev 2>&1 || true; } | grep -q usage'           # no why
echo "an edit" >> "$SYSAUDIT_DIR/$MONTH/0002-d1/README.md"              # someone's uncommitted edit
check '{ sa refile 2 dev "x" 2>&1 || true; } | grep -q "0002-d1: uncommitted changes in its folder"'
git -C "$SYSAUDIT_DIR" checkout -q -- "$MONTH/0002-d1/README.md"
check 'sa refile 2 dev "back" >/dev/null && [ -d "$D1" ]'
check 'sa refile 2 dev "again" | grep -q "nothing to move"'
sa amend 4 "x" >/dev/null
check '{ sa refile 4 system "x" 2>&1 || true; } | grep -q "0004-d2: open (amended"'
sa seal 4 >/dev/null
CLAUDE_CODE_SESSION_ID=other sa new e >/dev/null                    # 0005-e: another session's draft
check '{ CLAUDE_CODE_SESSION_ID=me sa refile 5 dev "x" 2>&1 || true; } | grep -q "a draft of another Claude session: sysaudit adopt 0005"'
check 'CLAUDE_CODE_SESSION_ID=other sa refile 5 dev "mine" | grep -q "0005-e -> dev"'
check 'sa refile 5 system "the user may" >/dev/null'
# A filled-in draft (its files not committed yet, one of them new) moves with its contents.
d5="$(sa path 5)"; echo 'touch "$OUT/e"' >> "$d5/up.sh"; echo "unit" > "$d5/e.service"
check 'sa refile 5 dev "draft" | grep -q "0005-e -> dev"'
check '[ -f "$SYSAUDIT_DIR/dev/$MONTH/0005-e/e.service" ] && grep -q "OUT/e" "$SYSAUDIT_DIR/dev/$MONTH/0005-e/up.sh"'
check_eq "$(git -C "$SYSAUDIT_DIR" status --porcelain)" "" "draft moved and committed"
sa refile 5 system "back" >/dev/null
# A script reaching another step's folder by a relative path: both move, or neither.
printf 'cat ../0001-s1/README.md >/dev/null\n' >> "$S2/up.sh"
git -C "$SYSAUDIT_DIR" commit -qam "test: up.sh reads a neighbour's folder"
check '{ sa refile 3 dev "x" 2>&1 || true; } | grep -q "0003-s2 (dev) reaches 0001-s1 (system) by a relative path"'
check '{ sa refile 1 dev "x" 2>&1 || true; } | grep -q "nothing moved"'
printf '0001-s1\tdev\n0003-s2\tdev\n' > "$TMP/list"
check 'sa refile --from "$TMP/list" --dry-run | grep -q "2 to move, all checks passed"'
check '[ -d "$S2" ]'                                                # dry run moved nothing
check 'sa refile --from "$TMP/list" "both" | grep -q "2 changesets moved"'
check '[ -d "$SYSAUDIT_DIR/dev/$MONTH/0003-s2" ]'
printf 'cat "$SYSAUDIT_DATA/dev/%s/0003-s2/README.md"\n' "$MONTH" >> "$D2/up.sh"
check '{ sa refile 3 system "x" 2>&1 || true; } | grep -q "names the folder of 0003-s2 through \$SYSAUDIT_DATA"'

# 20: a dev step that needs root is a system change; paths outside home draw a warning
fresh_sets sets-checks noapply
conf_set "$D1" sudo yes
check '{ sa apply 2 2>&1 || true; } | grep -q "is a dev changeset but needs root"'
conf_set "$D1" sudo no; conf_set "$D1" touches "/etc/x.conf ~/y"
check 'sa apply 2 2>&1 | grep -q "touches= names paths outside your home folder: /etc/x.conf"'

# 21-24: what the listings show
fresh_sets sets-views
check_eq "$(sa status | awk '$1 ~ /^000/ {print $1}' | tr '\n' ' ')" "0001-s1 0003-s2 " "status: system only"
check 'sa status | grep -q "2 dev changesets not shown; sysaudit status --dev, or --all"'
check_eq "$(sa status --dev | awk '$1 ~ /^000/ {print $1}' | tr '\n' ' ')" "0002-d1 0004-d2 " "status --dev"
check_eq "$(sa status --all | awk '$1 ~ /^000/ {print $1 "/" $2}' | tr '\n' ' ')" "0001-s1/system 0002-d1/dev 0003-s2/system 0004-d2/dev " "status --all"
check_eq "$(sa history | awk 'NR>1 && $2 ~ /^000/ {print $2}' | tr '\n' ' ')" "0003-s2 0001-s1 " "history: system only"
check_eq "$(sa history 1 --dev | awk 'NR>1 && $2 ~ /^000/ {print $2}')" "0004-d2" "history n --dev"
check '! sa recent | grep -q "0002-d1"'
check 'sa recent 2 --all | grep -q "0002-d1"'
check 'sa find d1 | grep -q "applied/dev"'
check '! grep -q "0002-d1" "$SYSAUDIT_DIR/CHANGELOG.md" && grep -q "0003-s2" "$SYSAUDIT_DIR/CHANGELOG.md"'
check '{ sa status --nope 2>&1 || true; } | grep -q usage'
fresh plain                                                          # no dev/: listings as before
check '! sa status | grep -q dev'
check '! sa show 1 | grep -q "^set:"'

# Daily ids (ids=daily): both sets share the day's count; short ids, refile and the guard
fresh_sets sets-daily noapply
echo "ids=daily" >> "$SYSAUDIT_DIR/sysaudit.conf"
dx="$(mkstep x 2>/dev/null)" dy="$(mkstep y --dev 2>/dev/null)"
check_eq "$dx" "$SYSAUDIT_DIR/$MONTH/01-x" "daily system step"
check_eq "$dy" "$SYSAUDIT_DIR/dev/$MONTH/02-y" "daily dev step continues the day's count"
check_eq "$(sa show "$MD/2" | head -1)" "== $TODAY/02-y: step y" "daily dev id resolves"
sa apply "$MD/1" >/dev/null; sa apply "$MD/2" >/dev/null
check 'sa undo "$MD/1" | grep -q "$TODAY/01-x: reverted"'        # newest system step, dev one later
sa apply "$MD/1" >/dev/null
guard deny  Edit "{\"file_path\":$(j "$dy/up.sh")}"
dz="$(sa new --dev z 2>/dev/null)"
guard allow Edit "{\"file_path\":$(j "$dz/up.sh")}"
check 'sa refile "$MD/2" system "daily" | grep -q "1 changesets moved"'
check '[ -d "$SYSAUDIT_DIR/$MONTH/02-y" ] && [ ! -e "$dy" ]'
check_eq "$(sa status | awk -v t="$TODAY/02-y" '$1==t {print $2, $5}')" "applied ok" "daily refile: same state, hash ok"
guard deny  Edit "{\"file_path\":$(j "$SYSAUDIT_DIR/$MONTH/02-y/up.sh")}"

# 19, 25-29: the guard
fresh_sets sets-guard
own="$(sa new --dev own)"
CLAUDE_CODE_SESSION_ID=other sa new --dev theirs >/dev/null         # 0006: another session's dev draft
theirs="$SYSAUDIT_DIR/dev/$MONTH/0006-theirs"
guard deny  Edit "{\"file_path\":$(j "$D1/up.sh")}"
guard allow Edit "{\"file_path\":$(j "$D1/README.md")}"
guard allow Edit "{\"file_path\":$(j "$own/up.sh")}"
guard deny  Edit "{\"file_path\":$(j "$theirs/up.sh")}"
guard allow Edit "{\"file_path\":$(j "$theirs/up.sh")}" other
guard deny  Bash "{\"command\":$(j "rm -rf $SYSAUDIT_DIR/dev")}"
guard deny  Bash "{\"command\":$(j "rm -rf $SYSAUDIT_DIR/dev/${MONTH%/*}")}"
guard deny  Bash "{\"command\":$(j "echo x >> $D1/down.sh")}"
guard deny  Bash "{\"command\":$(j "bash $D1/up.sh")}"
guard allow Bash "{\"command\":$(j "sysaudit refile 2 system \"why\"")}"
guard allow Bash "{\"command\":$(j "sysaudit new --dev x")}"
guard deny  Bash "{\"command\":$(j "sysaudit refile 6 system \"why\"")}"
guard allow Bash "{\"command\":$(j "sysaudit refile 6 system \"why\"")}" other
# A refile row after an amend: the step stays open for the guard as for sysaudit.
sa amend 4 "x" >/dev/null
printf '%s\t%s\t0004-d2\trefile\tok\tuser\t-\t-\tto dev: test\t%s\t\n' "$(date +%F_%T)" "$(hostname)" "$PWD" >> "$SYSAUDIT_DIR/journal.tsv"
guard allow Edit "{\"file_path\":$(j "$D2/up.sh")}"
check_eq "$(sa status --dev | awk '$1=="0004-d2" {print $5}')" "open" "refile row: still open"

echo "passed: $PASS, failed: $FAIL"
[ "$FAIL" = 0 ]
