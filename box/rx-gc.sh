#!/usr/bin/env bash
# rx-gc.sh <keep-file> <prefix> <state-dir>: deletes this box's copies of
# checkouts that no longer exist on your machine, and copies no rx run used
# for two days. <keep-file> lists your machine's checkouts rx has run from, one
# path a line; <state-dir>/roots lists the copies this box holds. A run
# rewrites its /tmp/rx/<key>.lock, which dates the copy's last use; a copy with
# no lock yet (the box restarted) gets one now, so its two days start today.
# A copy's node_modules holds tens of thousands of files, so stale copies run a
# disk out of inodes as well as bytes. A copy an rx run holds right now is left
# alone; rx makes a missing copy again on its next run.
# Then, under disk pressure, it drops the least recently used copies no run
# holds (a VM without a volume has a small disk).
# <prefix> is where the host mirrors your paths (empty on dedicated boxes).
set -u
keep="$1"
prefix="${2:-}"
state="${3:?state dir}"
min_free_gb="${RX_GC_MIN_FREE_GB:-6}"
target_free_gb="${RX_GC_TARGET_FREE_GB:-9}"
sha1() { if command -v sha1sum >/dev/null 2>&1; then sha1sum; else shasum; fi; }
keyof() { printf '%s' "${1#"$prefix"}" | sha1 | cut -c1-12; }
# Every copy rx made here (the box side of <state-dir>/roots), as box paths.
copies() {
  [ -f "$state/roots" ] || return 0
  while IFS= read -r d; do
    d="$prefix$d"
    [ -d "$d" ] && printf '%s\n' "$d"
  done < "$state/roots"
}
# Removes a copy and its QA stack's data, unless an rx run holds its lock.
drop() {
  local d="$1" key lock
  key="$(keyof "$d")"
  lock="/tmp/rx/$key.lock"
  (
    flock -n 9 || exit 0
    rm -rf -- "$d" && echo "removed $d${2:+ ($2)}"
    # Its QA stack's data (box/stack-services keeps one set per checkout).
    qd="$state/qa/data/$key"
    [ -d "$qd" ] && rm -rf -- "$qd" && echo "removed $qd"
    case "$d" in *.clove/*/*) rmdir -- "$(dirname "$d")" 2>/dev/null ;; esac
  ) 9>>"$lock"
}
free_gb() { df -Pk "$state" | awk 'NR==2 { print int($4 / 1048576) }'; }

mkdir -p /tmp/rx
while IFS= read -r d; do
  mac="${d#"$prefix"}"
  lock="/tmp/rx/$(keyof "$d").lock"
  if grep -qxF -- "$mac" "$keep"; then
    [ -e "$lock" ] || { touch "$lock"; continue; }
    [ -n "$(find "$lock" -mmin +2880 2>/dev/null)" ] || continue
  fi
  drop "$d"
done < <(copies)

if [ "$(free_gb)" -lt "$min_free_gb" ]; then
  echo "disk pressure: $(free_gb) GB free, dropping least recently used copies until $target_free_gb GB"
  # Oldest lock first; a copy without a lock sorts first (epoch 0).
  while IFS=' ' read -r _ d; do
    [ "$(free_gb)" -ge "$target_free_gb" ] && break
    drop "$d" "disk pressure"
  done < <(copies | while IFS= read -r d; do
    printf '%s %s\n' "$(stat -c %Y "/tmp/rx/$(keyof "$d").lock" 2>/dev/null || echo 0)" "$d"
  done | sort -n)
  echo "free now: $(free_gb) GB"
fi

for bare in "$state"/*.git; do
  [ -d "$bare" ] && git --git-dir="$bare" worktree prune
done
# Forget copies that are gone.
if [ -f "$state/roots" ]; then
  while IFS= read -r d; do [ -d "$prefix$d" ] && printf '%s\n' "$d"; done < "$state/roots" > "$state/roots.new"
  mv -f "$state/roots.new" "$state/roots"
fi
df -i "$state" 2>/dev/null | tail -1
