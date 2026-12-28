#!/usr/bin/env bash
# Self-test for jeeves-build against an isolated tree and lock on a builder.
# Leaves the builder's real checkout and lock alone; uses cheap commands only.
#
#   BUILDER_SSH=<ssh destination> selftest.sh <jeeves-build script> <jeeves repo dir>
#
# Extra ssh options (port, key) can go in BUILDER_SSH_OPTS.
set -u
SCRIPT=$1; REPO=$2
: "${BUILDER_SSH:?set BUILDER_SSH to the builder (an ssh destination or alias)}"
read -r -a _opts <<< "${BUILDER_SSH_OPTS:-}"
SSH=(ssh -o BatchMode=yes "${_opts[@]}" "$BUILDER_SSH")
vm() { "${SSH[@]}" "$@"; }
vm 'rm -rf ~/jb-selftest && mkdir -p ~/jb-selftest && cat > ~/jb-selftest/jeeves-build && chmod +x ~/jb-selftest/jeeves-build' < "$SCRIPT"

# Start a caller and kill its ssh client outright, as when an agent run is
# killed mid-build. The ssh process itself is backgrounded (not a function
# wrapping it), so $! is the real client.
# Checks first that the caller really holds the lock, so a later "lock
# released" pass cannot be vacuous.
kill_caller_during() {
  "${SSH[@]}" "$1" </dev/null >/dev/null 2>&1 &
  local client=$!
  sleep 3
  vm "$JB --no-sync --wait 1 -- true" </dev/null >/dev/null 2>&1
  check "  (caller holds the lock before it is killed)" 75 $?
  kill -9 "$client"
  wait "$client" 2>/dev/null
}
JB='env JEEVES_BUILD_TREE=$HOME/jb-selftest/tree JEEVES_BUILD_LOCK=$HOME/jb-selftest/lock JEEVES_BUILD_STAGE=$HOME/jb-selftest/stage $HOME/jb-selftest/jeeves-build'
SCRATCH_OTHER=$(mktemp -d)
cd "$REPO"
pass=0; fail=0
check() { if [ "$2" = "$3" ]; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1 (want $2, got $3)"; fail=$((fail+1)); fi; }

vm "$JB --no-sync" </dev/null >/dev/null 2>&1;            check "no command -> 64" 64 $?
vm "$JB --no-sync -- true" </dev/null >/dev/null 2>&1;     check "--no-sync before any tree -> 65" 65 $?
git archive --format=tar HEAD | vm "$JB -- 'test -f pubspec.yaml'" >/dev/null 2>&1; check "first sync + command -> 0" 0 $?

vm 'mkdir -p ~/jb-selftest/tree/app/build ~/jb-selftest/tree/app/.dart_tool && touch ~/jb-selftest/tree/app/build/WARM ~/jb-selftest/tree/app/.dart_tool/WARM' </dev/null
before=$(vm 'stat -c %Y ~/jb-selftest/tree/app/pubspec.yaml' </dev/null)
sleep 2
git archive --format=tar HEAD | vm "$JB -- 'test -f build/WARM && test -f .dart_tool/WARM'" >/dev/null 2>&1; check "resync keeps build/ and .dart_tool/" 0 $?
after=$(vm 'stat -c %Y ~/jb-selftest/tree/app/pubspec.yaml' </dev/null)
check "unchanged file keeps its mtime" "$before" "$after"

# A file removed from the source must disappear from the tree.
vm 'touch ~/jb-selftest/tree/app/STALE_FROM_OLD_BRANCH' </dev/null
git archive --format=tar HEAD | vm "$JB -- 'test ! -e STALE_FROM_OLD_BRANCH'" >/dev/null 2>&1; check "stale files are deleted" 0 $?

vm "$JB --no-sync -- 'exit 3'" </dev/null >/dev/null 2>&1; check "exit code passthrough" 3 $?
tar -cf - -C /etc hosts | vm "$JB -- true" >/dev/null 2>&1;  check "non-Jeeves stream -> 65" 65 $?

# Lock: a holder blocks a second caller...
vm "$JB --no-sync -- 'sleep 8'" </dev/null >/dev/null 2>&1 &
sleep 3
vm "$JB --no-sync --wait 2 -- true" </dev/null >/dev/null 2>&1; check "second caller waits, then 75" 75 $?
wait
# ...but a daemon left behind by a build must not keep the lock.
vm "$JB --no-sync -- 'setsid -f sleep 73 >/dev/null 2>&1; sleep 1'" </dev/null >/dev/null 2>&1
check "  (the daemon outlives its build)" 1 "$(vm 'pgrep -u "$USER" -f "^sleep 73$" | wc -l' </dev/null | tr -d ' ')"
vm "$JB --no-sync --wait 2 -- true" </dev/null >/dev/null 2>&1; check "leftover daemon does not hold the lock" 0 $?
vm 'pkill -u "$USER" -f "^sleep 73$"' </dev/null
# ...and a caller killed mid-build releases it and stops its build.
kill_caller_during "$JB --no-sync -- 'sleep 30'"
vm "$JB --no-sync --wait 15 -- true" </dev/null >/dev/null 2>&1; check "killed caller releases the lock" 0 $?
left=$(vm 'pgrep -u "$USER" -f "^sleep 30$" | wc -l' </dev/null | tr -d ' ')
check "killed caller's build is stopped" 0 "$left"

# Callers that wrap the command in a shell (cd && ...) must get the same protection.
kill_caller_during "cd /tmp && $JB --no-sync -- 'sleep 31'"
vm "$JB --no-sync --wait 15 -- true" </dev/null >/dev/null 2>&1; check "killed caller via wrapper shell releases the lock" 0 $?

# A real exit status still comes back through the job wait.
vm "$JB --no-sync -- 'exit 7'" </dev/null >/dev/null 2>&1; check "exit code passthrough via job" 7 $?

# Time limit: a build past the limit is stopped with its children, the lock
# is free afterwards, and the exit code is 124.
TJB='env JEEVES_BUILD_TIMEOUT_SECONDS=4 JEEVES_BUILD_TREE=$HOME/jb-selftest/tree JEEVES_BUILD_LOCK=$HOME/jb-selftest/lock JEEVES_BUILD_STAGE=$HOME/jb-selftest/stage $HOME/jb-selftest/jeeves-build'
vm "$TJB --no-sync -- 'sleep 41 & sleep 42; true'" </dev/null >/dev/null 2>&1; check "time limit -> 124" 124 $?
sleep 1
vm "$JB --no-sync --wait 5 -- true" </dev/null >/dev/null 2>&1; check "time limit releases the lock" 0 $?
check "time limit stops the build's children" 0 "$(vm 'pgrep -u "$USER" -f "^sleep 4[12]$" | wc -l' </dev/null | tr -d ' ')"
vm "$JB --no-sync --timeout-minutes 0 -- true" </dev/null >/dev/null 2>&1; check "--timeout-minutes 0 -> 64" 64 $?
vm "$JB --no-sync --timeout-minutes 121 -- true" </dev/null >/dev/null 2>&1; check "--timeout-minutes 121 -> 64" 64 $?
vm "$JB --no-sync --timeout-minutes 5 -- 'exit 3'" </dev/null >/dev/null 2>&1; check "--timeout-minutes accepted, exit passthrough" 3 $?

# Warm-tree pool: a source goes to the copy it differs least from, a source
# unlike every copy gets a new one, and the least recently used copy goes first.
POOLJB='env JEEVES_BUILD_POOL=$HOME/jb-selftest/pool JEEVES_BUILD_LOCK=$HOME/jb-selftest/lock JEEVES_BUILD_STAGE=$HOME/jb-selftest/stage JEEVES_BUILD_MAX_TREES=2 JEEVES_BUILD_MIN_FREE_KB=0 JEEVES_BUILD_NEW_TREE_MIN_CHANGES=5 $HOME/jb-selftest/jeeves-build'
vm 'rm -rf ~/jb-selftest/pool' </dev/null
git archive --format=tar HEAD | vm "$POOLJB -- 'mkdir -p build && touch build/marker_a'" >/dev/null 2>&1
git archive --format=tar HEAD | vm "$POOLJB -- 'test -f build/marker_a'" >/dev/null 2>&1; check "pool: same source returns to its copy" 0 $?
# A different source: HEAD plus enough extra files to pass the new-copy threshold.
mkdir -p "$SCRATCH_OTHER" && git archive --format=tar HEAD | tar -xf - -C "$SCRATCH_OTHER" && for i in 1 2 3 4 5 6 7 8; do echo "$i" > "$SCRATCH_OTHER/app/selftest_extra_$i.txt"; done
tar -cf - -C "$SCRATCH_OTHER" . | vm "$POOLJB -- 'test -f selftest_extra_1.txt'" >/dev/null 2>&1; check "pool: unlike source gets its own copy" 0 $?
check "pool: two copies on disk" 2 "$(vm 'ls -d ~/jb-selftest/pool/*/ | wc -l' </dev/null | tr -d ' ')"
git archive --format=tar HEAD | vm "$POOLJB -- 'test -f build/marker_a && test ! -f selftest_extra_1.txt'" >/dev/null 2>&1; check "pool: first source finds its copy again" 0 $?
# A third unlike source evicts the least recently used copy (the extra-files one).
rm -f "$SCRATCH_OTHER"/app/selftest_extra_*.txt; for i in 1 2 3 4 5 6 7 8; do echo "$i" > "$SCRATCH_OTHER/app/selftest_third_$i.txt"; done
tar -cf - -C "$SCRATCH_OTHER" . | vm "$POOLJB -- 'test -f selftest_third_1.txt'" >/dev/null 2>&1; check "pool: third unlike source runs" 0 $?
check "pool: pool stays at its cap" 2 "$(vm 'ls -d ~/jb-selftest/pool/*/ | wc -l' </dev/null | tr -d ' ')"
git archive --format=tar HEAD | vm "$POOLJB -- 'test -f build/marker_a && test ! -f selftest_third_1.txt'" >/dev/null 2>&1; check "pool: recently used copy survived eviction" 0 $?
rm -rf "$SCRATCH_OTHER"

# --no-sync with no usage directory yet is "no tree" (65), not a silent crash.
vm 'rm -rf ~/jb-selftest/pool-empty' </dev/null
vm "env JEEVES_BUILD_POOL=\$HOME/jb-selftest/pool-empty JEEVES_BUILD_LOCK=\$HOME/jb-selftest/lock \$HOME/jb-selftest/jeeves-build --no-sync -- true" </dev/null >/dev/null 2>&1; check "no usage dir: --no-sync -> 65" 65 $?
# A zero-padded limit is decimal.
vm "$JB --no-sync --timeout-minutes 08 -- 'exit 3'" </dev/null >/dev/null 2>&1; check "--timeout-minutes 08 is decimal" 3 $?
# A caller that stalls mid-upload is cut off by the time limit and frees the lock.
( echo -n x; sleep 30 ) | vm "$TJB -- true" >/dev/null 2>&1; check "stalled upload -> 124" 124 $?
vm "$JB --no-sync --wait 5 -- true" </dev/null >/dev/null 2>&1; check "stalled upload releases the lock" 0 $?
# A broken archive is not a time-limit stop: it must not exit 124.
echo "not a tar archive" | vm "$TJB -- true" >/dev/null 2>&1; rc=$?
if [ "$rc" -ne 0 ] && [ "$rc" -ne 124 ]; then check "broken archive is not 124" 1 1; else check "broken archive is not 124" 1 0; fi
# A build that ends on its own, whatever the watchdog is doing, returns its own code.
vm "$JB --no-sync -- 'sleep 0; exit 5'" </dev/null >/dev/null 2>&1; check "quick build exit passthrough" 5 $?

# Stalled preparation: a copy or sync that hangs is cut off by the time limit
# too, the lock is free afterwards, and a half-made tree does not stay behind.
# The shims stand in for a slow disk; they sit first on PATH for this call only.
vm 'rm -rf ~/jb-selftest/shim ~/jb-selftest/pool-stall && mkdir -p ~/jb-selftest/shim && printf "#!/bin/sh\nexec sleep 61\n" > ~/jb-selftest/shim/rsync && chmod +x ~/jb-selftest/shim/rsync' </dev/null
STALLJB='env PATH=$HOME/jb-selftest/shim:$PATH JEEVES_BUILD_TIMEOUT_SECONDS=4 JEEVES_BUILD_POOL=$HOME/jb-selftest/pool-stall JEEVES_BUILD_LOCK=$HOME/jb-selftest/lock JEEVES_BUILD_STAGE=$HOME/jb-selftest/stage JEEVES_BUILD_MIN_FREE_KB=0 $HOME/jb-selftest/jeeves-build'
git archive --format=tar HEAD | vm "$STALLJB -- true" >/dev/null 2>&1; check "stalled sync -> 124" 124 $?
vm "$JB --no-sync --wait 5 -- true" </dev/null >/dev/null 2>&1; check "stalled sync releases the lock" 0 $?
check "stalled sync is stopped" 0 "$(vm 'pgrep -u "$USER" -f "^sleep 61$" | wc -l' </dev/null | tr -d ' ')"
# A copy that fails (disk full) must not leave its half-made tree in the pool.
vm 'rm -rf ~/jb-selftest/shim ~/jb-selftest/pool-cp && mkdir -p ~/jb-selftest/shim && printf "#!/bin/sh\nmkdir -p \"\$3\"; touch \"\$3/partial\"; exit 1\n" > ~/jb-selftest/shim/cp && chmod +x ~/jb-selftest/shim/cp' </dev/null
CPJB='env PATH=$HOME/jb-selftest/shim:$PATH JEEVES_BUILD_POOL=$HOME/jb-selftest/pool-cp JEEVES_BUILD_LOCK=$HOME/jb-selftest/lock JEEVES_BUILD_STAGE=$HOME/jb-selftest/stage JEEVES_BUILD_MIN_FREE_KB=0 JEEVES_BUILD_NEW_TREE_MIN_CHANGES=1 $HOME/jb-selftest/jeeves-build'
git archive --format=tar HEAD | vm "env JEEVES_BUILD_POOL=\$HOME/jb-selftest/pool-cp JEEVES_BUILD_LOCK=\$HOME/jb-selftest/lock JEEVES_BUILD_STAGE=\$HOME/jb-selftest/stage JEEVES_BUILD_MIN_FREE_KB=0 \$HOME/jb-selftest/jeeves-build -- true" >/dev/null 2>&1
trees_before=$(vm 'ls -d ~/jb-selftest/pool-cp/*/ | wc -l' </dev/null | tr -d ' ')
SCRATCH_CP=$(mktemp -d); git archive --format=tar HEAD | tar -xf - -C "$SCRATCH_CP"; echo x > "$SCRATCH_CP/app/selftest_cp_extra.txt"
tar -cf - -C "$SCRATCH_CP" . | vm "$CPJB -- true" >/dev/null 2>&1; check "failed copy -> nonzero" 1 $?
check "failed copy leaves no half-made tree" "$trees_before" "$(vm 'ls -d ~/jb-selftest/pool-cp/*/ | wc -l' </dev/null | tr -d ' ')"
rm -rf "$SCRATCH_CP"
# A caller that leaves while a TERM-resistant helper has escaped the build's
# process group: the helper is gone before the next build gets the lock.
vm 'printf "#!/bin/bash\nsetsid bash -c \"trap '"''"' TERM; exec sleep 51\" &\nsleep 30\n" > ~/jb-selftest/escape.sh; printf "#!/bin/bash\n! pgrep -u \"\$USER\" -f \"^sleep 51\\$\"\n" > ~/jb-selftest/escaped_gone.sh' </dev/null
kill_caller_during "$JB --no-sync -- 'bash \$HOME/jb-selftest/escape.sh'"
vm "$JB --no-sync --wait 30 -- 'bash \$HOME/jb-selftest/escaped_gone.sh'" </dev/null >/dev/null 2>&1; check "escaped TERM-resistant helper is gone before the next build" 0 $?

# Temporary files go to RAM: the command gets its own TMPDIR there, gone again
# once the build ends or is stopped. Without enough room it stays on disk.
RAMJB="env JEEVES_BUILD_TMP_BASE=\$HOME/jb-selftest/ram JEEVES_BUILD_TMP_MIN_FREE_KB=0 ${JB#env }"
vm 'rm -rf ~/jb-selftest/ram && mkdir -p ~/jb-selftest/ram' </dev/null
ram_dirs() { vm 'ls ~/jb-selftest/ram | wc -l' </dev/null | tr -d ' '; }
vm "$RAMJB --no-sync -- 'case \$TMPDIR in \$HOME/jb-selftest/ram/jeeves-build.*) touch \$TMPDIR/x ;; *) false ;; esac'" </dev/null >/dev/null 2>&1; check "command gets a TMPDIR under the RAM base" 0 $?
check "its TMPDIR is removed afterwards" 0 "$(ram_dirs)"
vm "env JEEVES_BUILD_TIMEOUT_SECONDS=4 ${RAMJB#env } --no-sync -- 'sleep 43'" </dev/null >/dev/null 2>&1; check "stopped build -> 124" 124 $?
check "a stopped build's TMPDIR is removed" 0 "$(ram_dirs)"
vm "env TMPDIR=/var/tmp JEEVES_BUILD_TMP_MIN_FREE_KB=999999999999 JEEVES_BUILD_TMP_BASE=\$HOME/jb-selftest/ram ${JB#env } --no-sync -- 'test \"\$TMPDIR\" = /var/tmp'" </dev/null >/dev/null 2>&1; check "too little room: TMPDIR left alone" 0 $?
vm "env TMPDIR=/var/tmp JEEVES_BUILD_TMP_BASE= ${JB#env } --no-sync -- 'test \"\$TMPDIR\" = /var/tmp'" </dev/null >/dev/null 2>&1; check "empty base: TMPDIR left alone" 0 $?

# No room for a clone: an unlike source takes over the nearest copy (its warm
# output included) and runs, rather than failing part-way through the copy.
ROOMJB="env JEEVES_BUILD_CLONE_SPARE_KB=999999999999 ${POOLJB#env }"
vm 'rm -rf ~/jb-selftest/pool' </dev/null
git archive --format=tar HEAD | vm "$POOLJB -- 'mkdir -p build && touch build/marker_room'" >/dev/null 2>&1
SCRATCH_ROOM=$(mktemp -d); git archive --format=tar HEAD | tar -xf - -C "$SCRATCH_ROOM"
for i in 1 2 3 4 5 6 7 8; do echo "$i" > "$SCRATCH_ROOM/app/selftest_room_$i.txt"; done
tar -cf - -C "$SCRATCH_ROOM" . | vm "$ROOMJB -- 'test -f selftest_room_1.txt && test -f build/marker_room'" >/dev/null 2>&1; check "no room to clone: the nearest copy is reused" 0 $?
check "no room to clone: no second copy" 1 "$(vm 'ls -d ~/jb-selftest/pool/*/ | wc -l' </dev/null | tr -d ' ')"
rm -rf "$SCRATCH_ROOM"

# Disk upkeep: old scratch entries go, recent ones stay, and the analysis cache
# goes once it is over its limit.
TIDYJB="env JEEVES_BUILD_SCRATCH_DIR=\$HOME/jb-selftest/scratch JEEVES_BUILD_ANALYSIS_CACHE=\$HOME/jb-selftest/analysis ${JB#env }"
vm 'rm -rf ~/jb-selftest/scratch ~/jb-selftest/analysis && mkdir -p ~/jb-selftest/scratch/old_dir ~/jb-selftest/scratch/new_dir ~/jb-selftest/analysis && touch -d "5 days ago" ~/jb-selftest/scratch/old_dir && head -c 65536 /dev/zero > ~/jb-selftest/analysis/blob' </dev/null
# Old directories that must stay: one with a recent file deep inside, one holding
# a socket, and a daemon's. Each is aged after its contents are made.
vm 'cd ~/jb-selftest/scratch && mkdir -p live_dir/sub sock_dir hsperfdata_x && touch live_dir/sub/active.db && python3 -c "import socket; socket.socket(socket.AF_UNIX).bind(\"sock_dir/s\")" && touch -d "5 days ago" sock_dir/s sock_dir hsperfdata_x live_dir/sub live_dir' </dev/null
vm "$TIDYJB --no-sync -- true" </dev/null >/dev/null 2>&1
vm 'test ! -e ~/jb-selftest/scratch/old_dir' </dev/null; check "old scratch entry is removed" 0 $?
vm 'test -d ~/jb-selftest/scratch/new_dir' </dev/null; check "recent scratch entry is kept" 0 $?
vm 'test -f ~/jb-selftest/scratch/live_dir/sub/active.db' </dev/null; check "old directory with a recent file inside is kept" 0 $?
vm 'test -S ~/jb-selftest/scratch/sock_dir/s' </dev/null; check "old directory holding a socket is kept" 0 $?
vm 'test -d ~/jb-selftest/scratch/hsperfdata_x' </dev/null; check "old daemon directory is kept" 0 $?
vm 'test -f ~/jb-selftest/analysis/blob' </dev/null; check "analysis cache under its limit is kept" 0 $?
vm "env JEEVES_BUILD_ANALYSIS_CACHE_MAX_KB=16 ${TIDYJB#env } --no-sync -- true" </dev/null >/dev/null 2>&1
vm 'test ! -e ~/jb-selftest/analysis' </dev/null; check "analysis cache over its limit is removed" 0 $?
# Under a lock of its own and naming no directory, a call leaves the default
# analysis cache alone (a made-up HOME stands in for the builder's).
vm 'mkdir -p ~/jb-selftest/home/.dartServer/.analysis-driver && head -c 65536 /dev/zero > ~/jb-selftest/home/.dartServer/.analysis-driver/blob' </dev/null
vm "env -u JEEVES_BUILD_ANALYSIS_CACHE JEEVES_BUILD_SCRATCH_DIR= JEEVES_BUILD_ANALYSIS_CACHE_MAX_KB=16 JEEVES_BUILD_TREE=\$HOME/jb-selftest/tree JEEVES_BUILD_LOCK=\$HOME/jb-selftest/lock JEEVES_BUILD_STAGE=\$HOME/jb-selftest/stage HOME=\$HOME/jb-selftest/home \$HOME/jb-selftest/jeeves-build --no-sync -- true" </dev/null >/dev/null 2>&1; check "  (build under its own lock runs)" 0 $?
vm 'test -f ~/jb-selftest/home/.dartServer/.analysis-driver/blob' </dev/null; check "another lock: default analysis cache is left alone" 0 $?

# A process the command leaves in its own process group is stopped with it; one
# that starts its own session (as the Gradle daemon does) lives on.
vm "$JB --no-sync -- 'sleep 71 >/dev/null 2>&1 & setsid -f sleep 72 >/dev/null 2>&1; sleep 1'" </dev/null >/dev/null 2>&1
check "leftover process is stopped when the command ends" 0 "$(vm 'pgrep -u "$USER" -f "^sleep 71$" | wc -l' </dev/null | tr -d ' ')"
check "a daemon in its own session survives" 1 "$(vm 'pgrep -u "$USER" -f "^sleep 72$" | wc -l' </dev/null | tr -d ' ')"
vm 'pkill -u "$USER" -f "^sleep 72$"' </dev/null

echo "passed=$pass failed=$fail"
