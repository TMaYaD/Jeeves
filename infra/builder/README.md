# infra/builder — provision a Jeeves Android build machine

An Ansible playbook that turns any Ubuntu/Debian x86_64 machine — a VM, a
cloud instance, a spare box — into a machine that builds and tests the Jeeves
Flutter app, plus `jeeves-build`, the one entry point for running a build on
it. Use it when your own machine cannot run the Android toolchain, or should
not carry the load.

It knows nothing about any particular machine: no host names, addresses,
users, networks or hypervisors. Those belong to whoever runs it, in their own
inventory. Keep it that way — machine-specific setup does not go in this repo.

## Requirements

- Target: Ubuntu or Debian on x86_64, reachable by SSH as a user with sudo.
  About 15 GB of disk for the toolchain and caches; 8 GB RAM or more is
  comfortable.
- Controller: `ansible-core` (2.15+), run from a checkout of this repo — the
  playbook reads the Flutter version from `app/.fvmrc` and checks the SDK
  platforms against `compileSdk` in `app/android/app/build.gradle.kts`, so the
  machine always matches what CI builds.

## Provision

```sh
cat > ~/builder.ini <<'EOF'   # your inventory, outside the repo
[builder]
my-builder ansible_host=<address> ansible_user=<user>
EOF
ansible-playbook -i ~/builder.ini infra/builder/playbook.yml
```

A first run takes 20–30 minutes (Android SDK, NDK, Flutter). Re-running is
safe and changes nothing when the machine is already up to date; re-run it
after `app/.fvmrc` or `compileSdk` move.

What it installs, for the connecting user: Temurin JDK 17 (apt), the Android
SDK in `~/Android/sdk` (cmdline-tools pinned to 19.0 — see the defaults file
for why), Flutter in `~/flutter`, a toolchain env file sourced by both login
and non-interactive SSH shells, Gradle daemon heaps sized to the machine's
RAM, swap if the machine has none, and `/usr/local/bin/jeeves-build`.

Every `builder_*` default in `roles/jeeves_builder/defaults/main.yml` can be
overridden from your inventory (e.g. `builder_swapfile_size=""`,
`builder_gradle_xmx_gb=4`).

## Build

From a checkout, ship a source tree and run one command, as one locked step:

```sh
# a commit
git -C "$(git rev-parse --show-toplevel)" archive --format=tar HEAD \
  | ssh <builder> "jeeves-build -- 'flutter pub get && dart run build_runner build && flutter test test/path_test.dart'"

# the working tree, uncommitted and untracked files included (index untouched)
top=$(git rev-parse --show-toplevel) && idx=$(mktemp -u) \
  && GIT_INDEX_FILE=$idx git -C "$top" read-tree HEAD \
  && GIT_INDEX_FILE=$idx git -C "$top" add -A \
  && tree=$(GIT_INDEX_FILE=$idx git -C "$top" write-tree) && rm -f "$idx" \
  && git -C "$top" archive --format=tar "$tree" \
  | ssh <builder> "jeeves-build -- 'flutter pub get && dart run build_runner build && flutter analyze'"
```

Quote the command twice, as above. `ssh` joins its arguments into one string
and the remote shell parses it again, so one layer of quotes is lost on the
way: with only `'…'`, a compound command such as `a && b` runs just `a`
under `jeeves-build`, and `b` runs afterwards in the login directory, outside
the lock.

Generated code is git-ignored, so it is never in the source sent and a sync
removes it: every command starts with `build_runner`.

The full suite is `make test-all`, which runs the test files in bundles
(`tools/bundle_tests.py`). It needs two at once (`flutter test` alone runs one
on a 2-CPU machine) and more than the default time limit:

```sh
git -C "$(git rev-parse --show-toplevel)" archive --format=tar HEAD \
  | ssh <builder> "jeeves-build --timeout-minutes 45 -- 'flutter pub get && dart run build_runner build && JEEVES_TEST_CONCURRENCY=2 make -C .. test-all'"
```

On a 2-CPU, 8 GB machine the test run takes about 15 minutes, against about 6
on CI's 4 CPUs, and leaves more than 4 GB of memory free. That is the smallest
machine it has been timed on, so treat it as the minimum. Plain `flutter test`
takes about twice as long, because it compiles and starts every test file
separately ([#1426](https://github.com/TMaYaD/Jeeves/pull/1426) has the
measurements).

The command's `TMPDIR` is a directory in RAM, removed when the call ends, so
write anything you want to keep somewhere else.

`jeeves-build` holds one lock for sync *and* build, so concurrent callers
queue instead of overwriting each other's source mid-build. It keeps a pool of
up to six warm working copies under `~/jeeves-trees/`, each with its own
`build/`, `.dart_tool/` and generated code (`~/.gradle` and the pub cache are
shared). A sync goes into the copy that already differs least from the source
sent, so a repeat build of a branch finds its caches warm instead of
regenerating another branch's code (a cold APK build is many times slower than a
warm one). A source unlike every copy gets a new copy cloned from the nearest.
The least recently used copy is removed when the pool is full, when a copy has
been idle for 14 days, or when the disk has under 15 GB free. If a clone would
still not fit with 4 GB to spare, the nearest copy is reused instead: the build
runs, and that copy's warm output now belongs to the new source. Callers never
name a copy. The command runs in that copy's `app/` through a login shell, and the
build stops if the caller's SSH session ends, so an abandoned build cannot hold
the machine.

`jeeves-build --no-sync -- '<command>'` skips the sync and runs the command
against the copy used last, which is the copy of the last caller. On a machine
others share, that can be another caller's branch, so a green run may not have
tested the code you sent. Send your tree with every call — the
`git archive … | ssh <builder> "jeeves-build -- '…'"` form above — even when
nothing changed. That stays warm: the sync compares file contents, so unchanged
files keep their mtimes, and `.git`, `build/`, `.dart_tool/` and `.gradle/` are
never deleted; the only cost is sending the tar stream. Use `--no-sync` only
when you know nobody else uses the machine.

To keep the disk from filling with leftovers, each call also removes the
connecting user's entries in `/tmp` with nothing newer than two days inside
(sockets and the directories of long-lived daemons stay), and the Dart analysis
cache once it passes 3 GB (the next analysis rebuilds it). A call under another
`JEEVES_BUILD_LOCK` leaves both alone. Gradle caches are
never touched. When the command ends, processes still in its process group are
killed, so a stray test process cannot linger; daemons that start their own
session (Gradle, Kotlin) stay warm.

Exit codes: the command's own; `64` usage; `65` not a Jeeves tree; `75` lock
wait timed out (nothing ran — retry); `124` the build ran past its time limit
and was stopped with all its child processes (30 minutes from getting the
lock, waiting not counted, upload included; `--timeout-minutes N` raises it, at most 120). `ssh` itself exits `255` when the
machine is unreachable. `jeeves-build --help` has the details.

The commands to run are the project's own — the same ones CI runs, e.g.
`flutter pub get && dart run build_runner build --delete-conflicting-outputs && flutter test`.
CI stays the test of record.

## Test

`.github/workflows/builder-ci.yml` provisions a bare `ubuntu:24.04`
container as a non-default user, re-runs to check idempotence, and pushes
this repo through `jeeves-build`. `tests/selftest.sh` exercises
`jeeves-build` (lock, sync, warm-output preservation, exit codes, disconnect
handling) against a real builder:

```sh
BUILDER_SSH=<builder> bash infra/builder/tests/selftest.sh \
  infra/builder/roles/jeeves_builder/files/jeeves-build .
```
