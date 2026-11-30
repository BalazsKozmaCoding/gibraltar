#!/usr/bin/env bash
# Timing benchmark for sysaudit on a synthetic data folder of realistic size. Nothing outside a
# temporary folder is touched; the step scripts only write marker files there.
#
#   tests/bench.sh [steps]      (default 130 steps, about half with requires=, ~450 journal rows)
#
# Prints the wall-clock time of status, undo of the newest applied step, apply, and rewind.
set -euo pipefail

ROOT="$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd)"
TOOL="$ROOT/sysaudit"
N="${1:-130}"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

export XDG_RUNTIME_DIR="$TMP/run" XDG_CONFIG_HOME="$TMP/config"
export GIT_AUTHOR_NAME=bench GIT_AUTHOR_EMAIL=bench@example.invalid
export GIT_COMMITTER_NAME=bench GIT_COMMITTER_EMAIL=bench@example.invalid
unset CLAUDE_CODE_SESSION_ID CLAUDE_CODE_HOST_SESSION_ID
export SYSAUDIT_DIR="$TMP/data" OUT="$TMP/out"
mkdir -p "$XDG_RUNTIME_DIR" "$XDG_CONFIG_HOME" "$OUT" "$SYSAUDIT_DIR"
H="$(hostname)"

hash_of() { (cd "$1" && find . -type f ! -path ./README.md -print0 | LC_ALL=C sort -z | xargs -0r sha256sum | sha256sum | cut -c1-16); }

# Steps: daily ids, 8 per day; every second step requires an earlier one; a few share a touches= file.
echo "ids=daily" > "$SYSAUDIT_DIR/sysaudit.conf"
J="$SYSAUDIT_DIR/journal.tsv"
printf 'time\thost\tstep\taction\tresult\tby\tsession\tdesktop_session\tnote\tcwd\thash\n' > "$J"
names=()
RANDOM=7
for ((i = 0; i < N; i++)); do
  day="$(date -d "2026-01-01 +$((i / 8)) days" +%F)"
  name="$day/$(printf '%02d' $((i % 8 + 1)))-step$i"
  d="$SYSAUDIT_DIR/${day:0:4}/$name"; mkdir -p "$d"
  req=""; [ $((i % 2)) = 1 ] && req="${names[RANDOM % i]}"; req="${req%%-step*}"
  cat > "$d/step.conf" <<EOF
title="synthetic step $i"
why="benchmark"
touches="~/.config/bench-$((i % 40)).conf"
requires="$req"
reversible=yes
sudo=no
manual=no
EOF
  printf '#!/usr/bin/env bash\ntouch "$OUT/%s"\n' "$i" > "$d/up.sh"
  printf '#!/usr/bin/env bash\nrm -f "$OUT/%s"\n' "$i" > "$d/down.sh"
  echo "# $name" > "$d/README.md"
  names+=("$name")
  h="$(hash_of "$d")"; t="${day}_10:00:00"
  printf '%s\t%s\t%s\tnew\tok\tuser\t-\t-\tstep created\t/tmp\t%s\n' "$t" "$H" "$name" "$h" >> "$J"
  printf '%s\t%s\t%s\tup\tok\tuser\t-\t-\t\t/tmp\t%s\n' "$t" "$H" "$name" "$h" >> "$J"
  if [ $((i % 3)) = 0 ]; then   # amended and applied again
    printf '%s\t%s\t%s\tamend\tok\tuser\t-\t-\tbench\t/tmp\t%s\n' "$t" "$H" "$name" "$h" >> "$J"
    printf '%s\t%s\t%s\tup\tok\tuser\t-\t-\t\t/tmp\t%s\n' "$t" "$H" "$name" "$h" >> "$J"
  fi
done
git -C "$SYSAUDIT_DIR" init -q && git -C "$SYSAUDIT_DIR" add -A && git -C "$SYSAUDIT_DIR" commit -qm bench
last="${names[N-1]}"; last="${last%%-step*}"

t() { # label command...
  local s e; s="$(date +%s.%N)"
  "$@" >/dev/null 2>"$TMP/err" || { echo "$1 failed:"; cat "$TMP/err"; }
  e="$(date +%s.%N)"
  LC_NUMERIC=C printf '%-34s %6.2f s\n' "$LABEL" "$(echo "$e - $s" | bc)"
}
echo "$N steps, $(($(wc -l < "$J") - 1)) journal rows"
LABEL="status"                 t "$TOOL" status
LABEL="undo newest ($last)"    t "$TOOL" undo "$last"
LABEL="apply it again"         t "$TOOL" apply "$last"
LABEL="rewind (undoes 2 steps)"   t "$TOOL" rewind "${names[N-3]%%-step*}" --yes
