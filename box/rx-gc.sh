#!/usr/bin/env bash
# rx-gc.sh <keep-file> <prefix> <state-dir>: keeps a host's disk from filling
# up with rx's copies of your checkouts.
#
# <state-dir> is rx's state on this host (<prefix><root>/.rx): every copy rx
# made here is a worktree of a bare repo in it. <prefix> is where the host
# mirrors your paths (empty on a box rx owns). <keep-file> comes from your
# machine (bin/rx-gc-keep): a "keep<TAB><path><TAB><why>" line for each of your
# checkouts that still exists there, and a "pushed<TAB><sha>" line for each
# copy's commit that is on a remote.
#
# 1. A copy of a checkout gone from your machine goes once no run has used it
#    for `gone`; any other copy once no run has used it for `idle`. A run
#    rewrites the copy's /tmp/rx/<key>.lock, which dates its last use. A
#    checkout counts as gone only when the keep list was written after the
#    copy's last use, since a newer checkout may not be in it yet.
# 2. Below `min` GB free, it frees space until `target` GB, least recently
#    used first: build output in idle copies (each profile folder cargo built
#    in a target dir, such as target/debug; anything else in target/ stays;
#    Xcode DerivedData folders; on Linux, node_modules git ignores), then
#    whole copies of gone checkouts, then whole idle copies.
# 3. On every run, old codegen objects in each copy no build runs in, however
#    recently it was used: a Mac debug build keeps each crate's objects
#    (<crate>.<unit>.<build>.rcgu.o, which the debugger reads) in its out
#    folder under target/, named anew by each build, and nothing removes the
#    sets earlier builds left. Per crate, every set but the newest goes, and
#    none written in the last `objects` (default 1h). Copies in steady use
#    pile up tens of GB.
# A whole copy goes only when it holds nothing your machine might lack: no
# uncommitted changes, no untracked files, and a commit that is on a remote.
# Otherwise only its build output can go. It never touches a copy an rx run
# holds, one a process runs in or names in its arguments, one written to in
# the last `recent` minutes, or anything outside <prefix><root>/. rx makes a
# missing copy again on its next run.
#
# Settings come from your RX_GC_<host> (bin/rx passes it as RX_GC_SETTINGS),
# for example "min=80 target=120 gone=2h every=15m"; times take m, h or d.
# Defaults: min=6 target=9 (or RX_GC_MIN_FREE_GB, RX_GC_TARGET_FREE_GB),
# gone=0 idle=2d recent=30m objects=1h every=0. The host keeps them in <state-dir>/gc/,
# with the last keep list and the log (gc.log). On macOS, `every` installs a
# launchd agent that runs this that often, so the disk is looked after while
# no rx runs too; a run of rx whose host has settings also starts this when
# the disk is below `min`.
# RX_GC_DRY_RUN=1 prints every copy and what it would remove, and changes
# nothing. RX_GC_LIST=1 only prints the copies: path, repo and commit.
set -u
keep="${1:?usage: rx-gc.sh <keep-file> <prefix> <state-dir>}"
prefix="${2:-}"
prefix="${prefix%/}"
state="${3:?usage: rx-gc.sh <keep-file> <prefix> <state-dir>}"
state="${state%/}"
gcd="$state/gc"
# Everything this may delete lives under the folder that holds the state.
allowed="${state%/*}"
dry=0
[ "${RX_GC_DRY_RUN:-0}" = 1 ] && dry=1
uid="$(id -u)"
now="$(date +%s)"

say() { printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*"; }
sha1() { if command -v sha1sum >/dev/null 2>&1; then sha1sum; else shasum; fi; }
keyof() { printf '%s' "${1#"$prefix"}" | sha1 | cut -c1-12; }
mtime() { stat -c %Y "$1" 2>/dev/null || stat -f %m "$1" 2>/dev/null || echo 0; }
free_kb() { df -Pk "$state" | awk 'NR==2 { print $4 }'; }
gb() { awk -v k="$1" 'BEGIN { printf "%.1f", k / 1048576 }'; }
kb_of() { du -sk "$1" 2>/dev/null | awk '{ print $1 + 0 }'; }
ago() { local m=$(( (now - $1) / 60 )); if [ "$m" -ge 2880 ]; then echo "$((m / 1440))d"; elif [ "$m" -ge 120 ]; then echo "$((m / 60))h"; else echo "${m}m"; fi; }
# 90, 90m, 2h, 2d: minutes.
mins() {
  case "$1" in
    *d) echo $(( ${1%d} * 1440 )) ;;
    *h) echo $(( ${1%h} * 60 )) ;;
    *m) echo "${1%m}" ;;
    *) echo "$1" ;;
  esac
}

case "$allowed" in
  /*/*) ;;
  *) say "refusing to run: state dir $state is too close to /"; exit 2 ;;
esac
mkdir -p "$gcd" /tmp/rx

# The settings: what the client sent (possibly none), else what the host kept.
from=host
if [ "${RX_GC_SETTINGS+set}" = set ]; then
  settings="$RX_GC_SETTINGS"
  from=client
else
  settings="$(cat "$gcd/settings" 2>/dev/null || true)"
fi
min="${RX_GC_MIN_FREE_GB:-6}"
target="${RX_GC_TARGET_FREE_GB:-9}"
gone=0
idle=2880
recent=30
objects=60
every=0
for kv in $settings; do
  v="${kv#*=}"
  case "$kv" in
    min=*) min="$v" ;;
    target=*) target="$v" ;;
    gone=*) gone="$(mins "$v")" ;;
    idle=*) idle="$(mins "$v")" ;;
    recent=*) recent="$(mins "$v")" ;;
    objects=*) objects="$(mins "$v")" ;;
    every=*) every="$(mins "$v")" ;;
    *) say "ignoring unknown setting $kv" ;;
  esac
done
for n in "$min" "$target" "$gone" "$idle" "$recent" "$objects" "$every"; do
  case "$n" in ''|*[!0-9]*) say "bad settings: $settings"; exit 2 ;; esac
done
[ "$target" -lt "$min" ] && target="$min"
min_kb=$(( min * 1048576 ))
target_kb=$(( target * 1048576 ))

# Whether rx-gc may delete <path>: under <allowed>/ (and <prefix>/), never rx's
# own state but for its trash and the QA data of a copy it drops.
inside() {
  case "$1" in *"/../"*|*"/./"*|*/..|*/.) return 1 ;; esac
  case "$1" in "$allowed"/?*) ;; *) return 1 ;; esac
  if [ -n "$prefix" ]; then case "$1" in "$prefix"/?*) ;; *) return 1 ;; esac; fi
  case "$1" in
    "$gcd/trash/"?*|"$state/qa/data/"?*) return 0 ;;
    "$state"|"$state"/*) return 1 ;;
  esac
  return 0
}

# Every copy here: the worktrees of the bare repos in <state-dir>, and the
# copies runs listed in <state-dir>/roots (box paths).
copies() {
  {
    [ -f "$state/roots" ] && cat "$state/roots"
    for bare in "$state"/*.git; do
      [ -d "$bare" ] || continue
      git --git-dir="$bare" worktree list --porcelain 2>/dev/null | sed -n 's/^worktree //p'
    done
  } | while IFS= read -r d; do
    d="${d%/}"
    inside "$d" || continue
    [ -d "$d" ] && printf '%s\n' "$d"
  done | sort -u
}

if [ "${RX_GC_LIST:-0}" = 1 ]; then
  copies | while IFS= read -r d; do
    common="$(git -C "$d" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || common=""
    sha="$(git -C "$d" rev-parse -q --verify HEAD 2>/dev/null)" || sha=""
    repo="${common%/}"; repo="${repo##*/}"; repo="${repo%.git}"
    printf '%s\t%s\t%s\n' "$d" "$repo" "$sha"
  done
  exit 0
fi

# One cleanup at a time on this host. A dry run only reads, so it doesn't wait.
if [ "$dry" = 0 ]; then
  exec 8>>"${RX_GC_LOCK:-/tmp/rx/gc.lock}"
  if ! flock -n 8; then say "another rx-gc is running; skipped"; exit 0; fi
fi

# The launchd agent that runs this every `every` minutes (macOS only).
schedule() {
  [ "$(uname)" = Darwin ] || return 0
  local label plist want domain
  label="io.github.itsrems.rx.gc.$(printf '%s' "$state" | sha1 | cut -c1-8)"
  plist="$HOME/Library/LaunchAgents/$label.plist"
  domain="gui/$uid"
  launchctl print "$domain" >/dev/null 2>&1 || domain="user/$uid"
  if [ "$every" -gt 0 ]; then
    x() { printf '%s' "$1" | sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g'; }
    want="$(cat <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$label</string>
  <key>ProgramArguments</key>
  <array>
    <string>$(x "$BASH")</string>
    <string>$(x "$gcd/rx-gc.sh")</string>
    <string>$(x "$gcd/keep.txt")</string>
    <string>$(x "$prefix")</string>
    <string>$(x "$state")</string>
  </array>
  <key>EnvironmentVariables</key>
  <dict><key>PATH</key><string>$(x "$PATH")</string></dict>
  <key>StartInterval</key><integer>$((every * 60))</integer>
  <key>RunAtLoad</key><true/>
  <key>ProcessType</key><string>Background</string>
  <key>LowPriorityIO</key><true/>
  <key>Nice</key><integer>10</integer>
  <key>StandardOutPath</key><string>$(x "$gcd/gc.log")</string>
  <key>StandardErrorPath</key><string>$(x "$gcd/gc.log")</string>
</dict>
</plist>
EOF
)"
    if [ "$(cat "$plist" 2>/dev/null)" != "$want" ] || ! launchctl print "$domain/$label" >/dev/null 2>&1; then
      mkdir -p "$HOME/Library/LaunchAgents"
      printf '%s\n' "$want" > "$plist.tmp" && mv -f "$plist.tmp" "$plist"
      launchctl bootout "$domain/$label" >/dev/null 2>&1
      if launchctl bootstrap "$domain" "$plist"; then
        say "schedule: every $every min, launchd $domain/$label ($plist)"
      else
        say "schedule: launchctl bootstrap $domain $plist failed"
      fi
    fi
  elif [ -e "$plist" ]; then
    launchctl bootout "$domain/$label" >/dev/null 2>&1
    rm -f "$plist"
    say "schedule: removed $plist"
  fi
}
if [ "$from" = client ] && [ "$dry" = 0 ]; then
  if [ -n "$settings" ]; then
    printf '%s\n' "$settings" > "$gcd/settings.tmp" && mv -f "$gcd/settings.tmp" "$gcd/settings"
  else
    rm -f "$gcd/settings"
  fi
  schedule
fi
# The keep list, kept for the runs that start here (launchd, a run's floor check).
if [ "$dry" = 0 ] && [ -f "$keep" ] && [ "$keep" != "$gcd/keep.txt" ]; then
  cp "$keep" "$gcd/keep.txt.tmp" && mv -f "$gcd/keep.txt.tmp" "$gcd/keep.txt"
fi

tmpd="$(mktemp -d "$gcd/run.XXXXXX")"
trap 'rm -rf "$tmpd"' EXIT
# Your checkouts that still exist ("<path><TAB><why>"; a bare path is an older
# client's line), and the commits that are on a remote.
keep_t=0
: > "$tmpd/keep"
: > "$tmpd/pushed"
if [ -f "$keep" ]; then
  keep_t="$(mtime "$keep")"
  awk -F'\t' 'NF == 1 && $1 != "" { print $1 "\tthere"; next } $1 == "keep" { print $2 "\t" $3 }' "$keep" > "$tmpd/keep"
  awk -F'\t' '$1 == "pushed" { print $2 }' "$keep" > "$tmpd/pushed"
fi
# An empty list reads as "nothing exists there": trust it for nothing.
[ -s "$tmpd/keep" ] || keep_t=0
present() { awk -F'\t' -v p="$1" '$1 == p { print $2; f = 1; exit } END { exit !f }' "$tmpd/keep"; }

# What every process runs and where: its arguments, and its working folder.
# Each line ends in a space, so "<copy> " and "<copy>/" match a whole path.
if [ -r /proc/self/cmdline ]; then
  for p in /proc/[0-9]*; do
    tr '\0' ' ' < "$p/cmdline" 2>/dev/null; echo
    c="$(readlink "$p/cwd" 2>/dev/null)" && printf '%s \n' "$c"
  done > "$tmpd/procs"
else
  { ps -A -ww -o command= 2>/dev/null; lsof -a -u "$uid" -d cwd -Fn 2>/dev/null | sed -n 's/^n//p'; } | sed 's/$/ /' > "$tmpd/procs"
fi

# The build output in a copy, each a folder git ignores and tracks nothing in:
# - each profile folder (debug, release, a target triple's debug) of a cargo
#   target dir, the one cargo locks while it builds (.cargo-lock; older cargo
#   also keeps a .fingerprint there); a target dir holds a CACHEDIR.TAG or is
#   named target;
# - Xcode DerivedData folders a build put inside the checkout;
# - Gradle's build folder beside each build.gradle(.kts), and its .gradle
#   cache beside settings.gradle(.kts).
outputs() {
  local t o
  {
    {
      find "$1" -maxdepth 4 \( -name node_modules -o -name .git \) -prune -o -name CACHEDIR.TAG -print 2>/dev/null \
        | sed 's:/CACHEDIR.TAG$::'
      find "$1" -maxdepth 3 \( -name node_modules -o -name .git \) -prune -o -type d -name target -print -prune 2>/dev/null
    } | sort -u | while IFS= read -r t; do
        find "$t" -mindepth 2 -maxdepth 3 \( -name .cargo-lock -o -name .fingerprint \) 2>/dev/null \
          | sed 's:/[^/]*$::'
      done
    find "$1" -maxdepth 8 \( -name node_modules -o -name .git -o -name target \) -prune \
      -o -type d -name DerivedData -print -prune 2>/dev/null
    find "$1" -maxdepth 8 \( -name node_modules -o -name .git -o -name target -o -name DerivedData -o -name build -o -name .gradle \) -prune \
      -o \( -name build.gradle -o -name build.gradle.kts -o -name settings.gradle -o -name settings.gradle.kts \) -print 2>/dev/null \
      | while IFS= read -r t; do
        case "$t" in
          */settings.gradle|*/settings.gradle.kts) [ -d "${t%/*}/.gradle" ] && printf '%s\n' "${t%/*}/.gradle" ;;
          *) [ -d "${t%/*}/build" ] && printf '%s\n' "${t%/*}/build" ;;
        esac
      done
  } | sort -u | while IFS= read -r o; do
      git -C "$1" check-ignore -q -- "${o#"$1"/}" 2>/dev/null || continue
      [ -z "$(git -C "$1" ls-files -- "${o#"$1"/}" 2>/dev/null | head -1)" ] && printf '%s\n' "$o"
    done
}
# Installed dependencies, on a Linux box: each node_modules git ignores and
# tracks nothing in. The next run installs them again from the lockfile (its
# .rx-lock goes with them). On a Mac they're clones of the store and free
# next to nothing.
deps() {
  local m r
  [ "$(uname)" = Linux ] || return 0
  find "$1" -maxdepth 4 -name .git -prune -o -type d -name node_modules -print -prune 2>/dev/null \
    | while IFS= read -r m; do
      r="${m#"$1"/}"
      git -C "$1" check-ignore -q -- "$r" 2>/dev/null || continue
      [ -z "$(git -C "$1" ls-files -- "$r" 2>/dev/null | head -1)" ] && printf '%s\n' "$m"
    done
}
# The old codegen objects in a copy (see 3. above): "<512-byte blocks> <path>"
# lines. Only files named <crate>.<unit>.<build>.rcgu.o in an out folder under
# target/; per crate in each folder, every set but the newest, and none written
# in the last `objects` minutes.
stale_objects() {
  local o
  find "$1" -maxdepth 12 \( -name node_modules -o -name .git -o -name incremental \) -prune \
    -o -type f -name '*.rcgu.o' -path '*/target/*/out/*' -print 2>/dev/null \
    | sed 's:/[^/]*$::' | sort -u | while IFS= read -r o; do
      ( cd "$o" 2>/dev/null || exit 0
        if find . -maxdepth 0 -printf '' >/dev/null 2>&1; then
          find . -maxdepth 1 -type f -name '*.rcgu.o' -printf '%T@ %b %f\n'
        else
          find . -maxdepth 1 -type f -name '*.rcgu.o' -exec stat -f '%m %b %N' {} + | sed 's: \./: :'
        fi ) | awk -v now="$now" -v age="$(( objects * 60 ))" -v dir="$o" '
          { n = split($3, p, "."); if (n != 5 || p[4] != "rcgu" || p[5] != "o") next
            t = int($1); k = p[1] "." p[3]; f[NR] = $3; s[NR] = k; b[NR] = $2
            if (t > m[k]) m[k] = t
            if (t > top[p[1]]) { top[p[1]] = t; best[p[1]] = k } }
          END { for (i in f) { split(s[i], q, ".")
            if (s[i] != best[q[1]] && now - m[s[i]] > age) print b[i], dir "/" f[i] } }'
    done
}
# Why a copy can't be touched now, if it can't.
busy() {
  local d="$1" lock="$2" o last="$now"
  if [ -e "$lock" ]; then
    if ! ( flock -n 9 ) 9>>"$lock"; then echo "an rx run holds it"; return 0; fi
    last="$(mtime "$lock")"
  fi
  if grep -qF -e "$d/" -e "$d " "$tmpd/procs"; then echo "a process runs in it"; return 0; fi
  if [ $(( now - last )) -lt $(( recent * 60 )) ]; then echo "used in the last ${recent}m"; return 0; fi
  if [ -n "$(find "$d" -maxdepth 1 -mmin "-$recent" -print -quit 2>/dev/null)" ]; then echo "written in the last ${recent}m"; return 0; fi
  while IFS= read -r o; do
    if [ -n "$(find "$o" -maxdepth 3 -mmin "-$recent" -print -quit 2>/dev/null)" ]; then echo "built in the last ${recent}m"; return 0; fi
  done < <(outputs "$d")
  return 1
}
# Why a whole copy must stay, if it must: it may hold work your machine
# lacks (its checkout looked gone once when it was only unmounted).
unsafe() {
  local d="$1" sha st why=""
  sha="$(git -C "$d" rev-parse -q --verify HEAD 2>/dev/null)" || { echo "its git state can't be read"; return 0; }
  st="$(git -C "$d" --no-optional-locks status --porcelain --untracked-files=normal 2>/dev/null)" \
    || { echo "its git state can't be read"; return 0; }
  printf '%s\n' "$st" | grep -q '^[^?]' && why="uncommitted changes"
  printf '%s\n' "$st" | grep -q '^??' && why="${why:+$why, }untracked files"
  grep -qxF -- "$sha" "$tmpd/pushed" || why="${why:+$why, }commit ${sha:0:9} on no remote"
  [ -n "$why" ] && { echo "$why"; return 0; }
  return 1
}

planned=0          # what a dry run would have freed so far, in KB
planned_paths=$'\n'  # what a dry run would have removed so far
planned_sizes=""   # and their sizes: "<kb> <path>" lines
freed_now() { echo $(( $(free_kb) + planned )); }
removed() { case "$planned_paths" in *$'\n'"$1"$'\n'*) return 0 ;; esac; [ ! -e "$1" ]; }
# Deletes <path> of <copy>: moved aside under the copy's lock (so no rx run
# starts in it meanwhile), then removed.
remove() {
  local d="$1" p="$2" why="$3" lock kb trash rc
  lock="/tmp/rx/$(keyof "$d").lock"
  if ! inside "$p"; then say "refused, outside $allowed: $p"; return 1; fi
  if [ "$dry" = 1 ]; then
    removed "$p" && return 0
    case "$p" in "$d"/*) removed "$d" && return 0 ;; esac
    # Less what the plan already removes inside it.
    kb=$(( $(kb_of "$p") - $(printf '%s' "$planned_sizes" | awk -v p="$p/" 'index($2, p) == 1 { s += $1 } END { print s + 0 }') ))
    planned=$(( planned + kb ))
    planned_paths="$planned_paths$p"$'\n'
    planned_sizes="$planned_sizes$kb $p"$'\n'
    say "would remove $p ($(gb "$kb") GB; $why)"
    return 0
  fi
  kb="$(free_kb)"
  trash="$gcd/trash/$now-$$-$RANDOM"
  mkdir -p "$gcd/trash"
  ( flock -n 9 || exit 3; mv -- "$p" "$trash" 2>/dev/null || rm -rf -- "$p" ) 9>>"$lock"
  rc=$?
  if [ "$rc" = 3 ]; then say "skipped $p: an rx run took it"; return 1; fi
  rm -rf -- "$trash"
  say "removed $p ($(gb $(( $(free_kb) - kb ))) GB freed; $why)"
}
# Removes a whole copy, its QA stack's data and an empty clone folder, if it
# holds nothing your machine might lack. <loud> says so when it can't.
drop() {
  local d="$1" why="$2" loud="${3:-}" qd u
  if u="$(unsafe "$d")"; then
    [ -n "$loud" ] && say "kept $d ($why, but $u: only its build output may go)"
    return 1
  fi
  remove "$d" "$d" "$why" || return 1
  [ "$dry" = 1 ] && return 0
  qd="$state/qa/data/$(keyof "$d")"
  [ -d "$qd" ] && inside "$qd" && rm -rf -- "$qd" && say "removed $qd"
  case "$d" in *.clove/*/*) rmdir -- "$(dirname "$d")" 2>/dev/null ;; esac
  return 0
}

[ "$dry" = 0 ] && rm -rf -- "$gcd/trash"
say "rx-gc$([ "$dry" = 1 ] && echo ' (dry run)'): $(gb "$(free_kb)") GB free on $state; min=$min target=$target gone=${gone}m idle=${idle}m recent=${recent}m objects=${objects}m every=${every}m"

# Each copy, least recently used first: <last use> <gone 0|1> <path>.
copies | while IFS= read -r d; do
  lock="/tmp/rx/$(keyof "$d").lock"
  if [ -e "$lock" ]; then last="$(mtime "$lock")"; else last="$now"; [ "$dry" = 0 ] && touch "$lock"; fi
  g=0
  if [ "$keep_t" -gt "$last" ] && ! present "${d#"$prefix"}" >/dev/null; then g=1; fi
  printf '%s %s %s\n' "$last" "$g" "$d"
done | sort -n > "$tmpd/list"
# Which copies are in use, as they were when this run started: what it
# removes itself (a node_modules, say) must not read as someone's work.
: > "$tmpd/busy"
while read -r _ _ d; do
  if b="$(busy "$d" "/tmp/rx/$(keyof "$d").lock")"; then printf '%s\t%s\n' "$d" "$b" >> "$tmpd/busy"; fi
done < "$tmpd/list"
in_use() { awk -F'\t' -v p="$1" '$1 == p { print $2; f = 1; exit } END { exit !f }' "$tmpd/busy"; }

# A dry run first shows every copy as it finds it.
if [ "$dry" = 1 ]; then
  while read -r last g d; do
    there="$(present "${d#"$prefix"}")" || there=""
    if [ "$g" = 1 ]; then where="gone from your machine"
    elif [ -n "$there" ] && [ "$there" != there ]; then where="on your machine: $there"
    elif [ -n "$there" ]; then where="on your machine"
    else where="not in the keep list"; fi
    b="$(in_use "$d")" || b=""
    u="$(unsafe "$d")" || u=""
    okb=0
    while IFS= read -r o; do okb=$(( okb + $(kb_of "$o") )); done < <(outputs "$d"; deps "$d")
    say "copy $d: last used $(ago "$last") ago; $where$([ "$okb" -gt 0 ] && echo "; build output $(gb "$okb") GB")${b:+; untouchable now: $b}${u:+; whole copy protected: $u}"
  done < "$tmpd/list"
fi

# 1. Copies of gone checkouts, and copies no run used for `idle`.
while read -r last g d; do
  age=$(( (now - last) / 60 ))
  if [ "$g" = 1 ] && [ "$age" -ge "$gone" ]; then why="gone from your machine, last used $(ago "$last") ago"
  elif [ "$age" -ge "$idle" ]; then why="unused for $(ago "$last")"
  else continue; fi
  removed "$d" && continue
  lock="/tmp/rx/$(keyof "$d").lock"
  if b="$(in_use "$d")"; then say "kept $d ($why, but $b)"; continue; fi
  drop "$d" "$why" loud
done < "$tmpd/list"

# 3. Old codegen objects, before the floor is judged: in every copy no build
# runs in now (no rx run holds it, no process runs in it), whatever its last
# use, since busy copies are what pile them up.
while read -r last g d; do
  removed "$d" && continue
  inside "$d" || continue
  lock="/tmp/rx/$(keyof "$d").lock"
  if [ -e "$lock" ] && ! ( flock -n 9 ) 9>>"$lock"; then continue; fi
  grep -qF -e "$d/" -e "$d " "$tmpd/procs" && continue
  stale_objects "$d" | awk -v d="$d/" 'index(substr($0, index($0, " ") + 1), d) == 1' > "$tmpd/objs"
  [ -s "$tmpd/objs" ] || continue
  kb="$(awk '{ s += $1 } END { print int(s / 2) }' "$tmpd/objs")"
  n="$(awk '{ f = substr($0, index($0, " ") + 1); c = split(f, a, "/"); split(a[c], p, "."); print substr(f, 1, length(f) - length(a[c])) p[1] "." p[3] }' "$tmpd/objs" | sort -u | wc -l | tr -d ' ')"
  if [ "$dry" = 1 ]; then
    planned=$(( planned + kb ))
    say "would remove $n old object sets in $d ($(gb "$kb") GB)"
    continue
  fi
  ( flock -n 9 || exit 3; sed 's/^[0-9]* //' "$tmpd/objs" | tr '\n' '\0' | xargs -0 rm -f -- ) 9>>"$lock"
  if [ $? = 3 ]; then say "skipped old object sets in $d: an rx run took it"; continue; fi
  say "removed $n old object sets in $d ($(gb "$kb") GB)"
done < "$tmpd/list"

# 2. Under the floor: build output, then gone copies, then idle copies.
if [ "$(freed_now)" -lt "$min_kb" ]; then
  say "below the floor: $(gb "$(freed_now)") GB free, freeing up to $target GB"
  for pass in outputs gone idle; do
    while read -r last g d; do
      [ "$(freed_now)" -ge "$target_kb" ] && break
      removed "$d" && continue
      [ "$pass" = gone ] && [ "$g" != 1 ] && continue
      lock="/tmp/rx/$(keyof "$d").lock"
      in_use "$d" >/dev/null && continue
      case "$pass" in
        outputs)
          while IFS= read -r o; do
            [ "$(freed_now)" -ge "$target_kb" ] && break
            remove "$d" "$o" "build output, copy last used $(ago "$last") ago"
          done < <(outputs "$d"; deps "$d") ;;
        gone) drop "$d" "disk below the floor; gone from your machine, last used $(ago "$last") ago" ;;
        idle) drop "$d" "disk below the floor; last used $(ago "$last") ago" ;;
      esac
    done < "$tmpd/list"
    [ "$(freed_now)" -ge "$target_kb" ] && break
  done
  if [ "$(freed_now)" -lt "$min_kb" ]; then
    say "still below the floor: $(gb "$(freed_now)") GB free; what's left is in use or may hold work your machine lacks"
  fi
fi

if [ "$dry" = 0 ]; then
  for bare in "$state"/*.git; do
    [ -d "$bare" ] && git --git-dir="$bare" worktree prune
  done
  # The copies left, for the next run.
  copies > "$state/roots.new" && mv -f "$state/roots.new" "$state/roots"
  touch "$gcd/last-run"
  # The log keeps its last 5000 lines (rewritten in place: launchd appends to it).
  if [ -f "$gcd/gc.log" ] && [ "$(wc -l < "$gcd/gc.log")" -gt 10000 ]; then
    tail -n 5000 "$gcd/gc.log" > "$gcd/gc.log.tmp" && cat "$gcd/gc.log.tmp" > "$gcd/gc.log" && rm -f "$gcd/gc.log.tmp"
  fi
fi
say "done: $(gb "$(free_kb)") GB free$([ "$dry" = 1 ] && echo ", $(gb "$(freed_now)") GB after this plan")"
