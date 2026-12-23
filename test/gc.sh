#!/usr/bin/env bash
# Tests for the disk cleanup: bin/rx-gc-keep (your machine's side) and
# box/rx-gc.sh (the host's), in a throwaway folder. Runs on macOS and Linux;
# needs git and flock (on a Mac: brew install flock). From the repo root:
#   bash test/gc.sh            or, on a box:   rx -- bash test/gc.sh
set -u
here="$(cd "$(dirname "$0")/.." && pwd)"
tmp="${TMPDIR:-/tmp}"
T="$(cd "$(mktemp -d "${tmp%/}/rx-gc-test.XXXXXX")" && pwd -P)"
pids=()
locks=()
cleanup() {
  for p in "${pids[@]}"; do kill "$p" 2>/dev/null; done
  wait 2>/dev/null
  for l in "${locks[@]}"; do rm -f "$l"; done
  rm -rf "$T"
}
trap cleanup EXIT
fails=0
ok() { printf 'ok   %s\n' "$1"; }
no() { printf 'FAIL %s\n' "$1"; fails=$((fails + 1)); }
check() { if eval "$2"; then ok "$1"; else no "$1"; fi; }
g() { git -c user.email=t@t -c user.name=t -c commit.gpgsign=false "$@"; }
sha1() { if command -v sha1sum >/dev/null 2>&1; then sha1sum; else shasum; fi; }
command -v flock >/dev/null || { echo "flock is missing"; exit 2; }

# A remote, and your machine's main checkout of it with one pushed commit.
mac="$T/mac/Dev"
mkdir -p "$mac"
g init -q --bare "$T/remote.git"
g clone -q "$T/remote.git" "$mac/proj" 2>/dev/null
echo one > "$mac/proj/a"
g -C "$mac/proj" add a && g -C "$mac/proj" commit -qm one && g -C "$mac/proj" push -q origin HEAD:main 2>/dev/null
g -C "$mac/proj" fetch -q origin
pushed="$(g -C "$mac/proj" rev-parse HEAD)"
echo two > "$mac/proj/a"
g -C "$mac/proj" commit -qam two
local_only="$(g -C "$mac/proj" rev-parse HEAD)"
# A merged pull request whose branch is gone: the remote keeps its head under
# refs/pull/, and this machine no longer has a branch holding it.
g -C "$mac/proj" checkout -q -b gone-branch "$pushed"
echo pr1 > "$mac/proj/c"; g -C "$mac/proj" add c; g -C "$mac/proj" commit -qm pr1
in_pr="$(g -C "$mac/proj" rev-parse HEAD)"
echo pr2 >> "$mac/proj/c"; g -C "$mac/proj" commit -qam pr2
g -C "$mac/proj" push -q origin HEAD:refs/pull/7/head 2>/dev/null
g -C "$mac/proj" checkout -q -
g -C "$mac/proj" branch -q -D gone-branch

echo "== rx-gc-keep"
# Clones as clove lays them out: proj.clove/<name>/proj.
mkdir -p "$mac/proj.clove/mounted/proj" "$mac/proj.clove/unmounted"
P="$T/host"
printf '%s\t%s\t%s\n' \
  "$P$mac/proj.clove/mounted/proj" proj "$pushed" \
  "$P$mac/proj.clove/unmounted/proj" proj "$local_only" \
  "$P$mac/proj.clove/removed/proj" proj "$pushed" \
  "$P$mac/proj-worktrees/gone" proj "$pushed" \
  "$P$mac/proj.clove/merged/proj" proj "$in_pr" > "$T/listing"
: > "$T/ran-from"
"$here/bin/rx-gc-keep" "$P" "$T/ran-from" "$mac" < "$T/listing" > "$T/keep-out"
check "a checkout that exists is kept" "grep -qxF \"keep	$mac/proj.clove/mounted/proj	here\" '$T/keep-out'"
check "an unmounted clove clone counts as there" "grep -qxF \"keep	$mac/proj.clove/unmounted/proj	clove clone, unmounted\" '$T/keep-out'"
check "a removed clove clone is gone" "! grep -qF '$mac/proj.clove/removed/' '$T/keep-out'"
check "a removed worktree is gone" "! grep -qF '$mac/proj-worktrees/gone' '$T/keep-out'"
check "a commit on a remote branch is pushed" "grep -qxF \"pushed	$pushed\" '$T/keep-out'"
check "a local-only commit is not" "! grep -qxF \"pushed	$local_only\" '$T/keep-out'"
check "a commit under a pull request's head is pushed, its branch gone" "grep -qxF \"pushed	$in_pr\" '$T/keep-out'"

echo "== rx-gc.sh"
# The host: a bare repo with one copy per case, all last used 3 hours ago.
state="$P$mac/.rx"
base="$P$mac/proj.clove"
mkdir -p "$state"
g clone -q --bare "$mac/proj" "$state/proj.git"
old="$(date -v-3H +%Y%m%d%H%M 2>/dev/null || date -d '-3 hours' +%Y%m%d%H%M)"
lockof() { printf '/tmp/rx/%s.lock' "$(printf '%s' "${1#"$P"}" | sha1 | cut -c1-12)"; }
mkdir -p /tmp/rx
cases="idle busy-proc busy-lock busy-built gone-clean used-now gone-dirty gone-untracked gone-unpushed unmounted"
for c in $cases; do
  d="$base/$c/proj"
  sha="$pushed"; [ "$c" = gone-unpushed ] && sha="$local_only"
  g --git-dir="$state/proj.git" worktree add -q --detach "$d" "$sha" 2>/dev/null
  t="$d/native/target"
  mkdir -p "$t/debug/deps" "$t/webrtc"
  # Cargo tags a target dir it made (a pre-made one stays untagged).
  [ "$c" = idle ] || : > "$t/CACHEDIR.TAG"
  echo lib > "$t/webrtc/libwebrtc.a"
  echo obj > "$t/debug/deps/libx.rlib"
  # Cargo's own layout: a lock in each profile folder (since 1.9x, its
  # fingerprints live under build/), and a .fingerprint there before.
  : > "$t/debug/.cargo-lock"
  case "$c" in idle|gone-dirty) mkdir -p "$t/debug/.fingerprint"; rm -f "$t/debug/.cargo-lock" ;; esac
  # target/, node_modules/, Xcode's and Gradle's output are what a repo ignores.
  printf 'native/target/\nnode_modules/\nDerivedData/\nbuild/\n.gradle/\n' >> "$(g -C "$d" rev-parse --git-path info/exclude)"
  # (The Gradle scripts stand in for tracked ones: excluded so the copy reads clean.)
  printf 'mobile/android/app/build.gradle.kts\nmobile/android/settings.gradle.kts\n' >> "$(g -C "$d" rev-parse --git-path info/exclude)"
  mkdir -p "$d/mobile/ios/build/DerivedData/Build" "$d/mobile/android/app/build/outputs" "$d/mobile/android/.gradle/8.14"
  echo x > "$d/mobile/ios/build/DerivedData/Build/x"; echo x > "$d/mobile/android/app/build/outputs/x"
  echo x > "$d/mobile/android/.gradle/8.14/x"
  : > "$d/mobile/android/app/build.gradle.kts"; : > "$d/mobile/android/settings.gradle.kts"
  mkdir -p "$d/node_modules/dep" "$d/web/node_modules/dep"
  echo dep > "$d/node_modules/dep/index.js"; echo dep > "$d/web/node_modules/dep/index.js"
  find "$d" -exec touch -t "$old" {} + 2>/dev/null
  l="$(lockof "$d")"; locks+=("$l"); : > "$l"; touch -t "$old" "$l"
done
echo changed > "$base/gone-dirty/proj/a"
# A build folder the repo tracks is source, not output.
mkdir -p "$base/gone-dirty/proj/tools/build"
echo tracked > "$base/gone-dirty/proj/tools/build/b.sh"; : > "$base/gone-dirty/proj/tools/build.gradle"
g -C "$base/gone-dirty/proj" add -f tools/build/b.sh tools/build.gradle
touch -t "$old" "$base/gone-dirty/proj/tools/build/b.sh" "$base/gone-dirty/proj/tools/build" "$base/gone-dirty/proj/tools/build.gradle" "$base/gone-dirty/proj/tools"
# A node_modules the repo tracks is source, not output.
mkdir -p "$base/gone-dirty/proj/vendor/node_modules"
echo vendored > "$base/gone-dirty/proj/vendor/node_modules/v.js"
g -C "$base/gone-dirty/proj" add -f vendor/node_modules/v.js
touch -t "$old" "$base/gone-dirty/proj/vendor/node_modules/v.js" "$base/gone-dirty/proj/vendor/node_modules" "$base/gone-dirty/proj/vendor"
echo new > "$base/gone-untracked/proj/b"
touch -t "$old" "$base/gone-dirty/proj/a" "$base/gone-untracked/proj/b" "$base/gone-dirty/proj" "$base/gone-untracked/proj"
# Old codegen objects (<crate>.<unit>.<build>.rcgu.o) in out folders under
# target/: for crate app, set aaa is old, bbb is from 40 minutes ago and ccc
# (the newest) from 10; crate lib has one old set. Only aaa may go, and only
# where no build runs. Objects elsewhere stay whatever their age.
stamp() { date -v-"$1"M +%Y%m%d%H%M 2>/dev/null || date -d "-$1 minutes" +%Y%m%d%H%M; }
for c in busy-proc busy-lock busy-built used-now; do
  o="$base/$c/proj/native/target/debug/build/app/h1/out"; l="$base/$c/proj/native/target/debug/build/lib/h2/out"
  mkdir -p "$o" "$l" "$base/$c/proj/src/out"
  for f in app.u1.aaa.rcgu.o app.u2.aaa.rcgu.o app keep.o; do echo x > "$o/$f"; touch -t "$old" "$o/$f"; done
  echo x > "$o/app.u1.bbb.rcgu.o"; touch -t "$(stamp 40)" "$o/app.u1.bbb.rcgu.o"
  for f in app.u1.ccc.rcgu.o app.u2.ccc.rcgu.o; do echo x > "$o/$f"; touch -t "$(stamp 10)" "$o/$f"; done
  echo x > "$l/lib.u1.zzz.rcgu.o"; touch -t "$old" "$l/lib.u1.zzz.rcgu.o"
  echo x > "$base/$c/proj/native/target/debug/deps/old.u1.aaa.rcgu.o"; touch -t "$old" "$base/$c/proj/native/target/debug/deps/old.u1.aaa.rcgu.o"
  echo x > "$base/$c/proj/src/out/x.u1.aaa.rcgu.o"; touch -t "$old" "$base/$c/proj/src/out/x.u1.aaa.rcgu.o"
  echo x > "$base/$c/proj/src/out/x.u1.bbb.rcgu.o"
done
( cd "$base/busy-proc/proj" && exec sleep 300 ) & pids+=($!)
flock "$(lockof "$base/busy-lock/proj")" sleep 300 & pids+=($!)
touch "$base/busy-built/proj/native/target/debug/deps/libx.rlib"
touch "$(lockof "$base/used-now/proj")"
sleep 1
{
  for c in idle busy-proc busy-lock busy-built used-now; do printf 'keep\t%s\there\n' "$mac/proj.clove/$c/proj"; done
  printf 'keep\t%s\tclove clone, unmounted\n' "$mac/proj.clove/unmounted/proj"
  printf 'pushed\t%s\n' "$pushed"
} > "$T/keep.txt"
export RX_GC_LOCK="$T/gc.lock"
# A floor no disk reaches: everything it may remove goes.
settings="min=999999 target=999999 gone=2h"
gone() { [ ! -e "$base/$1/proj" ]; }
whole() { [ -f "$base/$1/proj/a" ] && [ -f "$base/$1/proj/native/target/webrtc/libwebrtc.a" ]; }
built() { [ -d "$base/$1/proj/native/target/debug" ]; }
RX_GC_DRY_RUN=1 RX_GC_SETTINGS="$settings" bash "$here/box/rx-gc.sh" "$T/keep.txt" "$P" "$state" > "$T/dry.out" 2>&1
check "dry run: an unmounted clone shows as on your machine" "grep -q 'unmounted/proj: .*on your machine: clove clone, unmounted' '$T/dry.out'"
check "dry run: uncommitted changes protect the copy" "grep -q 'gone-dirty/proj: .*whole copy protected: uncommitted changes' '$T/dry.out'"
check "dry run: untracked files protect the copy" "grep -q 'gone-untracked/proj: .*whole copy protected: untracked files' '$T/dry.out'"
check "dry run: an unpushed commit protects the copy" "grep -q 'gone-unpushed/proj: .*whole copy protected: commit ${local_only:0:9} on no remote' '$T/dry.out'"
check "dry run changes nothing" "built idle && [ -d '$base/gone-clean/proj' ]"
check "dry run: lists old object sets" "grep -q 'would remove 1 old object sets in .*used-now/proj' '$T/dry.out'"
check "dry run: keeps old object sets" "[ -f '$base/used-now/proj/native/target/debug/build/app/h1/out/app.u1.aaa.rcgu.o' ]"
# First with room to spare: only copies of gone checkouts can go.
RX_GC_SETTINGS="min=0 target=0 gone=2h" bash "$here/box/rx-gc.sh" "$T/keep.txt" "$P" "$state" > "$T/run1.out" 2>&1
check "a clean, pushed copy of a gone checkout goes" "gone gone-clean"
check "an unmounted clone's copy stays: its checkout is there" "whole unmounted && built unmounted"
for c in gone-dirty gone-untracked gone-unpushed; do
  check "$c: kept whole though its checkout is gone" "whole $c && built $c"
done
objs() { local o="$base/$1/proj/native/target/debug/build"; [ -f "$o/app/h1/out/app.u1.aaa.rcgu.o" ] || [ -f "$o/app/h1/out/app.u2.aaa.rcgu.o" ]; }
kept_objs() {
  local d="$base/$1/proj" o="$base/$1/proj/native/target/debug/build"
  [ -f "$o/app/h1/out/app.u1.bbb.rcgu.o" ] && [ -f "$o/app/h1/out/app.u1.ccc.rcgu.o" ] && [ -f "$o/app/h1/out/app.u2.ccc.rcgu.o" ] \
    && [ -f "$o/app/h1/out/app" ] && [ -f "$o/app/h1/out/keep.o" ] && [ -f "$o/lib/h2/out/lib.u1.zzz.rcgu.o" ] \
    && [ -f "$d/native/target/debug/deps/old.u1.aaa.rcgu.o" ] && [ -f "$d/src/out/x.u1.aaa.rcgu.o" ]
}
for c in busy-built used-now; do
  check "$c: old object sets go though the copy was just used" "! objs $c"
  check "$c: the newest set, recent sets, other files and objects outside target/**/out stay" "kept_objs $c"
done
for c in busy-proc busy-lock; do
  check "$c: old object sets stay while a build may run" "objs $c && kept_objs $c"
done
# `objects` sets how old a set must be: 15 minutes drops the 40-minute set
# bbb where a build may not run, and never the newest set ccc, nor a set where
# one does.
RX_GC_SETTINGS="min=0 target=0 gone=2h objects=15m" bash "$here/box/rx-gc.sh" "$T/keep.txt" "$P" "$state" > "$T/run1b.out" 2>&1
for c in busy-built used-now; do
  check "$c: objects=15m also removes the 40-minute set" "[ ! -f '$base/$c/proj/native/target/debug/build/app/h1/out/app.u1.bbb.rcgu.o' ] && [ -f '$base/$c/proj/native/target/debug/build/app/h1/out/app.u1.ccc.rcgu.o' ]"
done
for c in busy-proc busy-lock; do
  check "$c: objects=15m leaves everything while a build may run" "objs $c && [ -f '$base/$c/proj/native/target/debug/build/app/h1/out/app.u1.bbb.rcgu.o' ]"
done
check "the log counts the sets it removed" "grep -q 'removed 1 old object sets in .*used-now/proj' '$T/run1.out'"
check "the log says why a copy stayed" "grep -q 'kept .*gone-dirty/proj (gone from your machine.*uncommitted changes: only its build output may go)' '$T/run1.out'"
# Then under a floor no disk reaches: everything it may remove goes.
RX_GC_SETTINGS="$settings" bash "$here/box/rx-gc.sh" "$T/keep.txt" "$P" "$state" > "$T/run2.out" 2>&1
check "an idle clean copy goes under the floor" "gone idle && gone unmounted"
for c in busy-proc busy-lock busy-built used-now; do
  check "$c: untouched" "whole $c && built $c"
done
for c in gone-dirty gone-untracked gone-unpushed; do
  check "$c: source kept, build output removed" "whole $c && ! built $c"
done
deps() { [ -d "$base/$1/proj/node_modules" ] || [ -d "$base/$1/proj/web/node_modules" ]; }
if [ "$(uname)" = Linux ]; then
  for c in gone-dirty gone-untracked gone-unpushed; do
    check "$c: node_modules removed on Linux" "! deps $c"
  done
else
  for c in gone-dirty gone-untracked gone-unpushed; do
    check "$c: node_modules kept on macOS" "deps $c"
  done
fi
for c in busy-proc busy-lock busy-built used-now; do
  check "$c: node_modules untouched" "deps $c"
done
check "a tracked node_modules stays" "grep -qx vendored '$base/gone-dirty/proj/vendor/node_modules/v.js'"
check "a tracked build folder stays" "grep -qx tracked '$base/gone-dirty/proj/tools/build/b.sh'"
for c in gone-dirty gone-untracked gone-unpushed; do
  check "$c: DerivedData, Gradle build and .gradle removed" "[ ! -e '$base/'$c'/proj/mobile/ios/build/DerivedData' ] && [ ! -e '$base/'$c'/proj/mobile/android/app/build' ] && [ ! -e '$base/'$c'/proj/mobile/android/.gradle' ]"
done
for c in busy-proc busy-lock busy-built used-now; do
  check "$c: DerivedData and Gradle output untouched" "[ -e '$base/'$c'/proj/mobile/ios/build/DerivedData' ] && [ -e '$base/'$c'/proj/mobile/android/app/build' ]"
done
check "git state intact" "[ -n \"\$(git -C '$base/gone-dirty/proj' rev-parse HEAD)\" ] && git -C '$base/gone-dirty/proj' status --porcelain | grep -q ' a\$'"
check "uncommitted change still there" "grep -qx changed '$base/gone-dirty/proj/a'"
check "untracked file still there" "grep -qx new '$base/gone-untracked/proj/b'"
check "nothing outside the state's folder" "[ -d '$mac/proj/.git' ] && [ -d '$T/remote.git' ]"

# A real cargo build keeps working after its old object sets are cleared: a
# copy no run holds, with a build script's out folder holding stale sets.
[ -d "$HOME/.cargo/bin" ] && PATH="$HOME/.cargo/bin:$PATH"
# A rustup shim with no default toolchain: use any installed one.
if ! cargo --version >/dev/null 2>&1 && command -v rustup >/dev/null 2>&1; then
  tc="$(rustup toolchain list 2>/dev/null | awk 'NR == 1 { print $1 }')"
  [ -n "$tc" ] && export RUSTUP_TOOLCHAIN="$tc"
fi
if ! cargo --version >/dev/null 2>&1; then
  echo "skip a real cargo build: cargo is missing"
else
  d="$base/rebuild/proj"
  g --git-dir="$state/proj.git" worktree add -q --detach "$d" "$pushed" 2>/dev/null
  printf 'native/\n' >> "$(g -C "$d" rev-parse --git-path info/exclude)"
  mkdir -p "$d/native/src"
  printf '[package]\nname = "demo"\nversion = "0.1.0"\nedition = "2021"\nbuild = "build.rs"\n' > "$d/native/Cargo.toml"
  echo 'fn main() { println!("cargo:rerun-if-changed=build.rs"); }' > "$d/native/build.rs"
  echo 'fn main() { println!("hi"); }' > "$d/native/src/main.rs"
  ( cd "$d/native" && cargo build -q --offline >/dev/null 2>&1 )
  out="$(ls -d "$d"/native/target/debug/build/demo-*/out 2>/dev/null | head -1)"
  check "cargo built the demo crate" "[ -n '$out' ] && [ -x '$d/native/target/debug/demo' ]"
  if [ -n "$out" ]; then
    for f in demo.u1.aaa.rcgu.o demo.u1.bbb.rcgu.o; do echo x > "$out/$f"; touch -t "$old" "$out/$f"; done
    echo x > "$out/demo.u1.ccc.rcgu.o"
    l="$(lockof "$d")"; locks+=("$l"); : > "$l"; touch -t "$old" "$l"
    sleep 1
    { printf 'keep\t%s\there\n' "$mac/proj.clove/rebuild/proj"; printf 'pushed\t%s\n' "$pushed"; } > "$T/keep2.txt"
    RX_GC_SETTINGS="min=0 target=0 objects=10m" bash "$here/box/rx-gc.sh" "$T/keep2.txt" "$P" "$state" > "$T/run3.out" 2>&1
    check "an idle copy's old object sets go, the newest stays" "[ ! -f '$out/demo.u1.aaa.rcgu.o' ] && [ ! -f '$out/demo.u1.bbb.rcgu.o' ] && [ -f '$out/demo.u1.ccc.rcgu.o' ]"
    check "the copy still builds, with nothing to recompile" "( cd '$d/native' && cargo build --offline 2>&1 | grep -q 'Finished' && ! cargo build --offline -v 2>&1 | grep -q Compiling )"
    echo '// edit' >> "$d/native/src/main.rs"
    check "and rebuilds after an edit" "( cd '$d/native' && cargo build -q --offline && [ -x target/debug/demo ] )"
  fi
fi

if [ "$fails" -gt 0 ]; then
  echo "$fails failed"; for f in dry run1 run2; do echo "--- $f"; cat "$T/$f.out"; done; exit 1
fi
echo "all passed"
