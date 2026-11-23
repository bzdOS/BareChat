#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_PUSH_BUILD
# purpose: Build and test the tip of the canon master without a session: source id,
#   missing cores in parallel, Android x86_64 release, the android_scenario on the
#   device, then one OK/FAIL verdict in the hub. task/* branches are not built.
# intent: Run by a systemd timer every minute. A master sha that has a verdict in the
#   journal is never run again; when master moved on during a build the next tick takes
#   the newest tip and skips the ones in between. The master directory keeps the last
#   verdict's run.log until the next verdict replaces it; task_* directories left from
#   the time branches were built are removed; the whole state is capped.
# context: Only CALLS scripts/build-core.sh, scripts/slot_run.sh,
#   scripts/build-android-release.sh and tool/android_scenario/scenario.py from
#   the checked-out tree; edits none. Does not touch the canon hooks.
# END_PUSH_BUILD
#
# Usage: push_build.sh                 one tick (what a timer runs)
#        push_build.sh --prune-dry-run   print the task_* directories a tick would remove (all of
#                                        them; with du -sh), remove nothing, write nothing;
#                                        needs only PB_CANON and PB_STATE
#        push_build.sh --branch-dry-run  print the branch-deletion rule's verdict and reason for
#                                        every task/* branch; deletes nothing; needs PB_CANON PB_STATE
#        push_build.sh --publish-dry-run print what the publish step would put out or queue
#                                        (see PB_PUBLISH_ROOT); writes nothing; needs PB_CANON PB_STATE
#        push_build.sh --phase-build <sha> <branch> <dir>   (internal, run inside the slot)
# Environment. Nothing local is built in: a missing required variable is a refusal.
#   Required: PB_CANON PB_STATE PB_BUILD_TREE PB_DEFAULT_TASK PB_HUB_CMD
#     PB_CANON         the repository whose master tip is built (its task/* branches are
#                      only looked at by the branch-deletion step)
#     PB_STATE         state directory (journal, per-branch dirs, lock)
#     PB_BUILD_TREE    a worktree of PB_CANON the builds run in, a directory of its
#                      own: the script creates it (detached) when it is missing and
#                      refuses when it is the tree the script runs from. The branch
#                      under test is checked out there and nowhere else; the tree the
#                      script was started from is never touched.
#     PB_DEFAULT_TASK  task id used when the commit message and branch name carry none
#     PB_HUB_CMD       command that receives the verdict text on stdin
#   Required for a real run (not when PB_PIPELINE_CMD is set):
#     PB_DEVICE PB_HOMESERVER PB_CONSOLE_BIN PB_SLOT_NAME ANDROID_HOME FLUTTER_ROOT
#   Optional: PB_KEEP_ONE_ROOT + PB_KEEP_ONE_ROLES (both set: a tick ends with keep_one.py --apply
#     --state $PB_STATE --live-from $PB_CANON; unset: "keep-one: off"; skipped while a branch ran
#     or PB_DEVICE_LOCK is held), PB_KEEP_ONE_TOOL (tests only),
#     PB_TASK_PREFIX (no default; a branch name ending in -p<digits> gives
#     <prefix><digits> as the task id), PB_DEVICE_LOCK (lock file path passed to the
#     scenario as SCENARIO_DEVICE_LOCK; the real run refuses without it), PB_LOCK_WAIT
#     (seconds to wait for the lock, default 1800),
#     PB_TASK_REGEX (ERE for a task id, else only the default is used),
#     PB_SHARED_STORE (read-only cache of built cores), PB_CORE_TARGET_BASE,
#     PB_EXTRA_PATH, BARECHAT_BUNDLE_STORE (else a directory under the branch dir),
#     PB_CEILING_KB PB_MIN_MEM_KB PB_MIN_SWAP_KB PB_MEMINFO,
#     PB_PIPELINE_CMD  replaces the whole pipeline: <cmd> <sha> <branch> <dir>, rc 0 = OK
#   Run status (journal and hub line): OK only when Android, Linux and Windows are all OK; any FAIL fails
#     the run and the hub line says "Failed: <platform>:<step>". PB_REQUIRED_PLATFORMS (default
#     android,linux,windows) lists the platforms that must pass: a required platform that is off fails
#     the run with step off/disabled. The journal row ends with platforms=<enabled set>; already_done
#     compares it, so a changed set of enabled platforms runs the same commit again. Old rows without
#     the field count as platforms=android; BASELINE rows match any set.
#   Optional: PB_LINUX=1 adds, after the Android verdict of the same sha, a Linux line (build.sh build,
#     spare_node.sh push, run, pull; see linux_step). Off by default; a Linux failure never changes Android.
#   Optional: PB_WINDOWS=1 adds a Windows line after the Linux one (guest ping, prune of the guest's own
#     old build directories, guest_release.py; see windows_step). Off by default; never reboots the guest.
#     PB_WIN_HOMESERVER (with PB_WINDOWS=1): homeserver URL as the guest reaches it; default PB_HOMESERVER;
#     a loopback address fails the step (step=homeserver).
#   Optional, after an OK verdict (each off until set; see after_ok): PB_DELETE_MERGED=1
#     (delete the branch when its tip is in the canon master), PB_TREES_ROOT + PB_TREES_ROLES
#     + PB_TREES_PROTECT (remove the branch's merged, clean, idle worktree), PB_BUNDLES_ROOT
#     + PB_BUNDLES_JOURNAL + PB_BUNDLES_PROTECT (keep one build per platform),
#     PB_CLEANUP_TOOL (tests only: replaces keep_one.py)
#   Optional: PB_PUBLISH_ROOT (a tick ends with the publish step: the tip M of the canon master
#     with an OK in the journal under any branch name gets android-<M8>-release in that root,
#     from the APK of the branch directory whose last run was M, else M is built as the branch
#     "master" and put out after OK; nothing is deleted, no link is touched; unset: "publish: off")
set -u
[ -z "${PB_EXTRA_PATH:-}" ] || export PATH="$PB_EXTRA_PATH:$PATH"
unset http_proxy https_proxy HTTP_PROXY HTTPS_PROXY ALL_PROXY

need() { # names of required variables; refuse with one message naming all missing
  local v miss=""
  for v in "$@"; do [ -n "${!v:-}" ] || miss="$miss $v"; done
  [ -z "$miss" ] || { echo "push_build: required environment not set:$miss" >&2; exit 2; }
}
case "${1:-}" in -h|--help) sed -n '/^# Usage/,/^set -u/p' "$0" | sed '$d'; exit 0;; esac
if [ "${1:-}" = "--prune-dry-run" ] || [ "${1:-}" = "--branch-dry-run" ] || [ "${1:-}" = "--publish-dry-run" ]; then need PB_CANON PB_STATE; else
need PB_CANON PB_STATE PB_BUILD_TREE PB_DEFAULT_TASK PB_HUB_CMD
[ -n "${PB_PIPELINE_CMD:-}" ] || need PB_DEVICE PB_DEVICE_LOCK PB_HOMESERVER PB_CONSOLE_BIN PB_SLOT_NAME ANDROID_HOME FLUTTER_ROOT
fi

CANON="$PB_CANON"; STATE="$PB_STATE"; WT="${PB_BUILD_TREE:-}"
CEILING_KB="${PB_CEILING_KB:-31457280}"          # 30 GiB
MIN_MEM_KB="${PB_MIN_MEM_KB:-8388608}"           # 8 GiB MemAvailable
MIN_SWAP_KB="${PB_MIN_SWAP_KB:-31457280}"        # 30 GiB SwapFree
MEMINFO="${PB_MEMINFO:-/proc/meminfo}"
DEFAULT_TASK="${PB_DEFAULT_TASK:-}"
TASK_REGEX="${PB_TASK_REGEX:-}"
TASK_PREFIX="${PB_TASK_PREFIX:-}"
DEVICE_LOCK="${PB_DEVICE_LOCK:-}"
LOCK_WAIT="${PB_LOCK_WAIT:-1800}"
DEVICE="${PB_DEVICE:-}"; HOMESERVER="${PB_HOMESERVER:-}"; CONSOLE_BIN="${PB_CONSOLE_BIN:-}"
SHARED_STORE="${PB_SHARED_STORE:-}"
# PB_MODE: check (default, the autobuild tick) builds the x86_64 Android core, the emulator ABI that is
# tested, with the fast cargo profile into its own core store; tag (the release path) builds all three
# Android ABIs with plain release into the release store.
set_mode() { # check|tag ; sets the core targets, profile, store and ABIs of that mode
  PB_MODE="$1"; export PB_MODE
  case "$PB_MODE" in
  check) CORE_TARGETS="x86_64-linux-android"; CORE_PROFILE=check-fast; CORE_STORE_DIR="$STATE/core-store-check"; DEFAULT_ABIS=android-x64 ;;
  tag) CORE_TARGETS="aarch64-linux-android armv7-linux-androideabi x86_64-linux-android"; CORE_PROFILE=release; CORE_STORE_DIR="$STATE/core-store"; DEFAULT_ABIS=android-arm,android-arm64,android-x64 ;;
  *) echo "push_build: PB_MODE must be check or tag" >&2; exit 2 ;;
  esac
}
set_mode "${PB_MODE:-check}"
JOURNAL="$STATE/journal.tsv"
SELF="$(readlink -f "$0")"
SLOT_NAME="${PB_SLOT_NAME:-}"

now() { date -u +%FT%TZ; }
say() { printf '%s %s\n' "$(now)" "$*" >> "$STATE/tick.log"; }

# Task id for the verdict: a branch name ending in -p<digits> gives
# <PB_TASK_PREFIX><digits> (needs PB_TASK_PREFIX; digits elsewhere in the name
# are not taken), else the first PB_TASK_REGEX match in the tip's commit
# message or the branch name, else the default.
task_of() {
  local msg="$1" br="$2" n="" d
  if [ -n "$TASK_PREFIX" ]; then
    d="$(printf '%s' "$br" | sed -nE 's/.*-p([0-9]+)$/\1/p')"
    [ -z "$d" ] || { printf '%s%s' "$TASK_PREFIX" "$d"; return; }
  fi
  [ -z "$TASK_REGEX" ] || n="$(printf '%s\n%s\n' "$msg" "$br" | grep -oE "$TASK_REGEX" | head -1)"
  printf '%s' "${n:-$DEFAULT_TASK}"
}

# The platforms enabled for this tick, comma separated: android always, linux with PB_LINUX=1,
# windows with PB_WINDOWS=1. It is recorded in the journal row (column 10, platforms=...).
enabled_set() {
  local s=android
  [ "${PB_LINUX:-0}" = 1 ] && s="$s,linux"
  [ "${PB_WINDOWS:-0}" = 1 ] && s="$s,windows"
  printf '%s' "$s"
}
# Platforms a master run must pass: PB_REQUIRED_PLATFORMS, default android,linux,windows.
# A required platform that is off makes the run FAIL (step off/disabled).
required_set() { printf '%s' "${PB_REQUIRED_PLATFORMS:-android,linux,windows}"; }

# rc 0 when this (sha, branch) already has a verdict in the journal for the CURRENT platform set.
# A row whose platforms= field differs does not count, so switching platforms on or off gives a new
# run of the same commit. Old rows without the field are read as platforms=android (the only
# platform that was part of the verdict then). BASELINE rows (nothing built) match any set.
already_done() {
  [ -f "$JOURNAL" ] || return 1
  awk -F'\t' -v s="$1" -v b="$2" -v e="$(enabled_set)" '
    $2==s && $3==b {
      p = $10; sub(/^platforms=/, "", p); if (p == "") p = "android"
      if ($4 == "BASELINE" || p == e) f = 1
    }
    END {exit f?0:1}' "$JOURNAL"
}

# rc 0 when memory is enough for a heavy step; prints the reason otherwise.
mem_ok() {
  local a s
  a="$(awk '/^MemAvailable:/ {print $2}' "$MEMINFO")"; s="$(awk '/^SwapFree:/ {print $2}' "$MEMINFO")"
  a="${a:-0}"; s="${s:-0}"
  if [ "$a" -lt "$MIN_MEM_KB" ]; then echo "MemAvailable ${a}kB < ${MIN_MEM_KB}kB"; return 1; fi
  if [ "$s" -lt "$MIN_SWAP_KB" ]; then echo "SwapFree ${s}kB < ${MIN_SWAP_KB}kB"; return 1; fi
  return 0
}

# Pruning: after a tick, remove every $STATE/task_<x> directory. Only the master tip is
# built, so a task_* directory is a leftover of the time task/* branches were built; the
# master directory is named master and is never a candidate. Never: anything not named
# task_*, build-tree, core-store, master.
# Hard boundary: only a real directory whose realpath is exactly realpath($STATE)/task_*;
# a symlink out, "..", an empty STATE are refused.
# prune DRY(0|1) : prints candidates (dry) or removes them and logs each to tick.log.
prune_state() {
  local dry="$1" rs d name rp sz
  [ -n "$STATE" ] || { echo "prune: refused: empty STATE" >&2; return 1; }
  rs="$(readlink -f -- "$STATE" 2>/dev/null)"
  { [ -n "$rs" ] && [ "$rs" != / ] && [ -d "$rs" ]; } || { echo "prune: refused: STATE does not resolve to a directory" >&2; return 1; }
  SEEN=""
  for d in "$STATE"/task_*; do
    [ -e "$d" ] || [ -L "$d" ] || continue
    name="${d##*/}"
    case "$name" in task_?*) ;; *) continue;; esac
    # one entry per name: the $rs glob and the $STATE glob can be the same path
    case " $SEEN " in *" $name "*) continue;; esac; SEEN="$SEEN $name"
    rp="$(readlink -f -- "$STATE/$name" 2>/dev/null)"
    if [ ! -d "$rp" ] || [ -L "$rp" ] || [ "$rp" != "$rs/$name" ]; then
      echo "prune: refused $name: resolves to [$rp], not $rs/$name"
      [ "$dry" = 1 ] || say "PRUNE refused $name: resolves to [$rp], not $rs/$name"
      continue
    fi
    sz="$(du -sh -- "$rp" 2>/dev/null | cut -f1)"
    if [ "$dry" = 1 ]; then printf 'would remove %s\t%s\n' "$rp" "${sz:-?}"
    else rm -rf -- "$rp"; say "PRUNE removed $name ($sz): task/* branches are not built"; fi
  done
}

# Keep-one cleanup: last step of a tick. Parameters only from the environment
# (PB_KEEP_ONE_ROOT, PB_KEEP_ONE_ROLES); PB_KEEP_ONE_TOOL replaces the tool (tests).
# Skipped when a branch ran in this tick or the device lock is held by another process.
keep_one_step() {
  local tool out rc
  if [ -z "${PB_KEEP_ONE_ROOT:-}" ] || [ -z "${PB_KEEP_ONE_ROLES:-}" ]; then say "keep-one: off"; return 0; fi
  # A tick that built a branch skips keep-one, but at most PB_KEEP_ONE_EVERY-1 ticks in a row
  # (default 3): the counter lives in $STATE/keep_one_skips, so continuous builds cannot starve it.
  local every="${PB_KEEP_ONE_EVERY:-3}" skips=0
  case "$every" in ''|*[!0-9]*|0) every=3;; esac
  [ -f "$STATE/keep_one_skips" ] && skips="$(cat "$STATE/keep_one_skips" 2>/dev/null)"
  case "$skips" in ''|*[!0-9]*) skips=0;; esac
  if [ "${RAN_BRANCH:-0}" = 1 ]; then
    skips=$((skips + 1))
    if [ "$skips" -lt "$every" ]; then echo "$skips" > "$STATE/keep_one_skips"; say "keep-one: skip, build running"; return 0; fi
    say "keep-one: forced after $skips ticks with a build (the build has finished)"
  fi
  if [ -n "$DEVICE_LOCK" ] && [ -e "$DEVICE_LOCK" ]; then
    if ! ( exec 8< "$DEVICE_LOCK" && flock -n 8 ) 2>/dev/null; then say "keep-one: skip, build running"; return 0; fi
  fi
  echo 0 > "$STATE/keep_one_skips"
  tool="${PB_KEEP_ONE_TOOL:-${PB_SRC_DIR:-}/../workdir_cleanup/keep_one.py}"
  out="$(python3 "$tool" --root "$PB_KEEP_ONE_ROOT" --roles "$PB_KEEP_ONE_ROLES" --state "$STATE" --live-from "$CANON" --apply 2>&1)"; rc=$?
  say "keep-one: output follows"
  printf '%s\n' "$out" >> "$STATE/tick.log"
  [ "$rc" = 0 ] || say "keep-one: tool rc=$rc"
  return 0
}

# After an OK verdict of (sha, branch). Everything is off until its variable is set.
#   PB_DELETE_MERGED=1: when the tip is an ancestor of the canon master, `git push --delete`
#     the branch (a plain push; a rejection is logged and the tick goes on, no retry);
#     otherwise only "would delete branch" is logged. A branch NOT in master goes too only
#     when its name ends in -p<digits>, another task/* branch with the same suffix is in
#     master, and the hub says the task (PB_TASK_PREFIX + digits) is closed: PB_TASK_STATUS_CMD
#     is run with the task id, its first line must read `#<id> [<repo>] <status> ...`,
#     PB_TASK_CLOSED_STATES (default "done") lists the closed statuses. Hub unavailable
#     or output not parsed: the branch is kept and the reason is logged. The decision for
#     all branches is taken first, on one snapshot of the refs (branch_snapshot, branch_plan),
#     deletions come after; each is logged as "BRANCH delete <name> <full sha>" before it
#     happens and the deletion is a push --delete guarded by that sha. At most
#     PB_DELETE_LIMIT (default 50) per tick, the rest waits for the next one. Once per tick.
#   PB_TREES_ROOT + PB_TREES_ROLES: the worktree of this branch (found in the canon's
#     worktree list) goes through keep_one.py trees mode, which holds the tree unless
#     it is merged, clean, idle and not protected (PB_TREES_PROTECT, colon separated).
#   PB_BUNDLES_ROOT: keep_one.py bundles mode --apply with PB_BUNDLES_JOURNAL (default the
#     journal of this state directory) and PB_BUNDLES_PROTECT.
branch_rule() { # branch sha ; prints the reason; rc 0 = the branch may be deleted, 1 = keep
  local br="$1" sha="$2" d other ref s out status
  if git -C "$CANON" merge-base --is-ancestor "$sha" "$BR_MASTER" 2>/dev/null; then
    echo "tip ${sha:0:12} is in master"; return 0
  fi
  d="$(printf '%s' "$br" | sed -nE 's/.*-p([0-9]+)$/\1/p')"
  [ -n "$d" ] || { echo "not in master, no -p<number> suffix"; return 1; }
  { [ -n "$TASK_PREFIX" ] && [ -n "${PB_TASK_STATUS_CMD:-}" ]; } || { echo "not in master, task prefix or status command not set"; return 1; }
  other=""
  while read -r s ref; do
    ref="${ref#refs/heads/}"
    [ "$ref" != "$br" ] || continue
    [ "$(printf '%s' "$ref" | sed -nE 's/.*-p([0-9]+)$/\1/p')" = "$d" ] || continue
    if git -C "$CANON" merge-base --is-ancestor "$s" "$BR_MASTER" 2>/dev/null; then other="$ref"; break; fi
  done <<< "$BR_SNAP"
  [ -n "$other" ] || { echo "not in master, no branch of task p$d is in master"; return 1; }
  out="$($PB_TASK_STATUS_CMD "$TASK_PREFIX$d" 2>&1)" || { echo "not in master, hub unavailable for $TASK_PREFIX$d"; return 1; }
  status="$(printf '%s\n' "$out" | head -1 | sed -nE 's/^#[^ ]+ \[[^]]*\] ([^ ]+).*/\1/p')"
  [ -n "$status" ] || { echo "not in master, status of $TASK_PREFIX$d not parsed"; return 1; }
  case " ${PB_TASK_CLOSED_STATES:-done} " in
    *" $status "*) echo "task $TASK_PREFIX$d is $status, branch $other is in master"; return 0;;
  esac
  echo "not in master, task $TASK_PREFIX$d is $status"; return 1
}

branch_snapshot() { # one snapshot of master and the task/* refs for a whole decision
  BR_MASTER="$(git -C "$CANON" rev-parse -q --verify refs/heads/master 2>/dev/null)" || return 1
  BR_SNAP="$(git -C "$CANON" for-each-ref --format='%(objectname) %(refname)' 'refs/heads/task/*')"
}

branch_plan() { # prints "<sha> <branch> <reason>" for every branch the rule would delete
  local s ref r
  while read -r s ref; do
    [ -n "$s" ] || continue
    if r="$(branch_rule "${ref#refs/heads/}" "$s")"; then printf '%s %s %s\n' "$s" "${ref#refs/heads/}" "$r"; fi
  done <<< "$BR_SNAP"
}

branches_step() { # decide on the snapshot first, delete afterwards, within the limit
  local plan lim="${PB_DELETE_LIMIT:-50}" n=0 s br why out
  branch_snapshot || { say "BRANCH: cannot read master of the canon"; return 0; }
  plan="$(branch_plan)"
  [ -n "$plan" ] || return 0
  if [ "${PB_DELETE_MERGED:-0}" != 1 ]; then
    say "BRANCH would delete $(printf '%s\n' "$plan" | wc -l) branches (PB_DELETE_MERGED is off)"; return 0
  fi
  while read -r s br why; do
    grep -qxF -- "$br $s" "$STATE/branch-rejected" 2>/dev/null && continue   # rejected once, no retry
    if [ "$n" -ge "$lim" ]; then say "BRANCH limit $lim reached, the rest waits for the next tick"; break; fi
    n=$((n+1))
    say "BRANCH delete $br $s ($why)"
    out="$(git -C "$CANON" push --force-with-lease="refs/heads/$br:$s" "$CANON" --delete "$br" 2>&1)" || {
      printf '%s %s\n' "$br" "$s" >> "$STATE/branch-rejected"
      say "BRANCH delete of $br rejected: $(printf '%s' "$out" | tr '\n' ' ' | cutc 300)"; }
  done <<< "$plan"
}

after_ok() { # sha branch
  local sha="$1" br="$2" tool out tree
  tool="${PB_CLEANUP_TOOL:-${PB_SRC_DIR:-}/../workdir_cleanup/keep_one.py}"
  tree="$(git -C "$CANON" worktree list --porcelain 2>/dev/null | awk -v b="refs/heads/$br" '/^worktree /{p=substr($0,10)} $1=="branch" && $2==b {print p; exit}')"
  if [ -n "${PB_TREES_ROOT:-}" ] && [ -n "${PB_TREES_ROLES:-}" ] && [ -n "$tree" ]; then
    out="$(KEEP_ONE_PROTECT="${PB_TREES_PROTECT:-}" python3 "$tool" --trees-root "$PB_TREES_ROOT" --roles "$PB_TREES_ROLES" --tree "$tree" --apply 2>&1)"
    say "TREES $br: $(printf '%s' "$out" | tr '\n' ';' | cutc 400)"
  fi
  if [ "${BRANCHES_DONE:-0}" != 1 ]; then BRANCHES_DONE=1; branches_step; fi
  if [ -n "${PB_BUNDLES_ROOT:-}" ]; then
    out="$(KEEP_ONE_PROTECT="${PB_BUNDLES_PROTECT:-}" python3 "$tool" --bundles-root "$PB_BUNDLES_ROOT" --journal "${PB_BUNDLES_JOURNAL:-$JOURNAL}" --master-repo "${PB_BUNDLES_REPO:-$CANON}" --apply 2>&1)"
    say "BUNDLES: output follows"; printf '%s\n' "$out" >> "$STATE/tick.log"
  fi
  return 0
}

bdir_of() { printf '%s/%s' "$STATE" "$(printf '%s' "$1" | tr '/' '_')"; }

# Truncate stdin to N CHARACTERS (not bytes); invalid or split UTF-8 is dropped, so the output is
# always valid UTF-8, whatever the caller's locale (GNU `cut -c` cuts bytes and split a Cyrillic letter).
cutc() { python3 -I -c 'import sys; n=int(sys.argv[1]); sys.stdout.buffer.write(sys.stdin.buffer.read().decode("utf-8","ignore")[:n].encode("utf-8"))' "$1"; }
# A step name is only [A-Za-z0-9_.-]: any other byte (a stray half of a multibyte letter) is dropped.
clean_step() { printf '%s' "$1" | LC_ALL=C tr -cd 'A-Za-z0-9_.-'; }

hub_say() {
  $PB_HUB_CMD
}

# Journal line: time sha branch verdict secs task note step=<name> delays=<list>.
# Older lines have only the first seven columns; every reader takes columns by number
# and ignores the rest, so both shapes read the same.
record() { # sha branch verdict secs task note [step delays]
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\tstep=%s\tdelays=%s\tplatforms=%s\n' "$(now)" "$1" "$2" "$3" "$4" "$5" "$6" "${7:--}" "${8:--}" "$(enabled_set)" >> "$JOURNAL"
}

# Name of the step a failed run stopped at: the scenario summary's failed= (first name),
# else the last FAIL step line of the scenario log, else the last failed STAGE of the run
# log; "-" when none is known. Only [A-Za-z0-9_.-] is kept, never a tab or newline.
failed_step() { # dir
  local d="$1" n=""
  if [ -f "$d/scenario.log" ]; then
    n="$(grep -E '^SCENARIO: FAIL' "$d/scenario.log" | tail -1 | sed -nE 's/.* failed=([^ ,]+).*/\1/p')"
    [ -n "$n" ] || n="$(grep -E '^FAIL [A-Za-z0-9_.-]+' "$d/scenario.log" | tail -1 | cut -d' ' -f2)"
  fi
  [ -n "$n" ] || n="$(grep -E '^STAGE [^ ]+ FAIL' "$d/run.log" 2>/dev/null | tail -1 | cut -d' ' -f2)"
  n="$(printf '%s' "$n" | tr -cd 'A-Za-z0-9_.-')"
  printf '%s' "${n:--}"
}

# DELAY lines of the scenario log as name:ms/limit,... ; "-" when there is none.
step_delays() { # dir
  local out
  [ -f "$1/scenario.log" ] || { printf -- '-'; return; }
  out="$(awk '$1=="DELAY" && NF>=4 && $2 ~ /^[A-Za-z0-9_.-]+$/ && $3 ~ /^[0-9]+$/ && $4 ~ /^[0-9]+$/ {printf "%s%s:%s/%s", (n++?",":""), $2, $3, $4}' "$1/scenario.log")"
  printf '%s' "${out:--}"
}

# START_SCHEMA_CHECKS
# purpose: Run the schema checkers of the tree under test, one summary line each;
#   generated-constant drift or invalid markup XML fails the build.
# intent: A hand edit or a stale generated file stops a build before the heavy
#   steps instead of surfacing later.
# context: Runs inside phase_build after prepare_tree, in the build tree. A tree
#   without a checker (a branch older than the schema commits) is skipped, not
#   failed; a checker's own last line is the summary.
# END_SCHEMA_CHECKS
schema_checks() {
  local sc script line rc
  for sc in gen xsd; do
    script="scripts/check_schema_$sc.py"
    if [ ! -f "$script" ]; then echo "STAGE schema-$sc SKIP: $script is not in this tree"; continue; fi
    line="$(python3 "$script" 2>&1)"; rc=$?
    line="$(printf '%s\n' "$line" | tail -1)"
    if [ "$rc" = 0 ]; then echo "STAGE schema-$sc OK: ${line:--}"
    else echo "STAGE schema-$sc FAIL: ${line:--}"; return 89; fi
  done
  return 0
}

# The Android and the Linux flutter builds share one build tree ($WT: .dart_tool, pubspec state), so
# they take turns on this lock; scenarios, the Windows stage and the rest still run in parallel.
# Smallest safe fix: the whole flutter invocation is serialized, so its own implicit pub get is too.
flutter_lock() { flock "$STATE/flutter-build.lock" "$@"; }

# Cap of the shared build tree: $WT is on another disk and not counted by the state ceiling. Above
# PB_DART_TOOL_MAX_KB (default 8 GB) only $WT/.dart_tool/flutter_build is removed; package config stays.
cap_dart_tool() {
  local wt="${WT:-}" max="${PB_DART_TOOL_MAX_KB:-8388608}" kb
  if [ -z "$wt" ]; then say "DART_TOOL cap: build tree is empty, refusing to remove anything"; return 0; fi
  [ -d "$wt/.dart_tool" ] || return 0
  kb="$(du -sk "$wt/.dart_tool" 2>/dev/null | cut -f1)"; kb="${kb:-0}"
  if [ "$kb" -gt "$max" ]; then
    say "DART_TOOL cap: ${kb}kB > ${max}kB, removing .dart_tool/flutter_build"
    ( flock 9; rm -rf "$wt/.dart_tool/flutter_build" ) 9>"$STATE/flutter-build.lock"
  fi
}

# ---- build phase (runs inside slot_run.sh): source id, cores, Android --------
phase_build() {
  local sha="$1" br="$2" dir="$3" id t miss=0 pids="" rc=0
  export ANDROID_HOME ANDROID_SDK_ROOT="$ANDROID_HOME" FLUTTER_ROOT
  local store="$CORE_STORE_DIR" CORE_TARGETS="$CORE_TARGETS"; mkdir -p "$store"
  # the desktop lanes build from the same private store, so it holds their cores too
  [ "${PB_LINUX:-0}" = 1 ] && CORE_TARGETS="$CORE_TARGETS x86_64-unknown-linux-gnu"
  [ "${PB_WINDOWS:-0}" = 1 ] && CORE_TARGETS="$CORE_TARGETS x86_64-pc-windows-gnu"
  cd "$WT" || return 90
  cap_dart_tool
  bash scripts/prepare_tree.sh "$WT" || { echo "STAGE prepare FAIL"; return 99; }
  schema_checks || return $?
  id="$(cmake -DROOT="$WT" -P native/core_source_id.cmake | sed -n 's/^core-source-id \([0-9a-f]\{64\}\)$/\1/p')"
  [ -n "$id" ] || { echo "STAGE source-id FAIL"; return 91; }
  echo "STAGE source-id OK $id"
  for t in $CORE_TARGETS; do
    mkdir -p "$store/core/$t"
    if [ -f "$store/core/$t/$id/MANIFEST" ]; then echo "core $t: in private store"; continue; fi
    if [ -n "$SHARED_STORE" ] && [ -f "$SHARED_STORE/core/$t/$id/MANIFEST" ]; then
      cp -al "$SHARED_STORE/core/$t/$id" "$store/core/$t/$id" 2>/dev/null || cp -a "$SHARED_STORE/core/$t/$id" "$store/core/$t/$id"
      echo "core $t: taken from the shared store"; continue
    fi
    miss=1
  done
  if [ "$miss" = 1 ]; then
    local why; why="$(mem_ok)" || { echo "STAGE cores DEFER-MEM $why"; return 75; }
    for t in $CORE_TARGETS; do
      [ -f "$store/core/$t/$id/MANIFEST" ] && continue
      echo "core $t: building"
      ( env BARECHAT_CORE_STORE="$store" BARECHAT_CORE_PROFILE="$CORE_PROFILE" ${PB_CORE_TARGET_BASE:+BARECHAT_CORE_TARGET_DIR="$PB_CORE_TARGET_BASE"} \
          scripts/build-core.sh "$t" --candidate > "$dir/core-$t.log" 2>&1 ) &
      pids="$pids $!:$t"
    done
    for p in $pids; do
      wait "${p%%:*}" || { echo "STAGE core-${p##*:} FAIL (see $dir/core-${p##*:}.log)"; rc=92; }
    done
    [ "$rc" = 0 ] || return "$rc"
  fi
  echo "STAGE cores OK"
  : > "$dir/cores.done"   # the Linux and Windows stages of process() start on this
  local why; why="$(mem_ok)" || { echo "STAGE android DEFER-MEM $why"; return 75; }
  touch "$WT/.barechat-build-tree"
  local bstore="${BARECHAT_BUNDLE_STORE:-$dir/bundle-store}"; mkdir -p "$bstore"
  # the stand installs only the x86_64 APK, so the autobuild builds only that ABI;
  # PB_ANDROID_ABIS (a flutter --target-platform list) widens it
  BARECHAT_ANDROID_TARGET_PLATFORMS="${PB_ANDROID_ABIS:-$DEFAULT_ABIS}" \
  BARECHAT_CORE_STORE="$store" BARECHAT_BUNDLE_STORE="$bstore" flutter_lock scripts/build-android-release.sh > "$dir/android-build.log" 2>&1 \
    || { echo "STAGE android FAIL (see $dir/android-build.log)"; return 93; }
  local apk="$WT/build/app/outputs/flutter-apk/app-x86_64-release.apk"
  [ -f "$apk" ] || { echo "STAGE android FAIL: no $apk"; return 94; }
  cp "$apk" "$dir/app-x86_64-release.apk"
  # which mode built this APK; only a tag (release profile) APK may be published
  printf '%s\n' "$PB_MODE" > "$dir/app-x86_64-release.apk.mode"
  echo "STAGE android OK apk_sha256=$(sha256sum "$dir/app-x86_64-release.apk" | cut -d' ' -f1)"
  return 0
}

# ---- scenario phase (device, not a build) ------------------------------------
phase_scenario() {
  local dir="$1" acc="$dir/accounts" sum port
  if [ -n "${PB_SCENARIO_CMD:-}" ]; then $PB_SCENARIO_CMD "$dir"; return $?; fi   # test seam
  [ -f "$WT/tool/android_scenario/scenario.py" ] || { echo "STAGE scenario FAIL: tool/android_scenario/scenario.py is not in this tree"; return 95; }
  : > "$acc"; chmod 600 "$acc"
  case "$HOMESERVER" in http://127.0.0.1:*|http://localhost:*)
    port="${HOMESERVER##*:}"; port="${port%%/*}"
    adb -s "$DEVICE" reverse "tcp:$port" "tcp:$port" >/dev/null 2>&1 || true;;
  esac
  ( cd "$WT" && ANDROID_SERIAL="$DEVICE" STAND_HOMESERVER="$HOMESERVER" STAND_ACCOUNTS_FILE="$acc" \
      BC_CONSOLE_BIN="$CONSOLE_BIN" SCENARIO_OUT_DIR="$dir/scn" SCENARIO_MODE=release \
      SCENARIO_DEVICE_LOCK="$DEVICE_LOCK" SCENARIO_LOCK_WAIT="$LOCK_WAIT" \
      APK_PATH="$dir/app-x86_64-release.apk" \
      APK_SHA256="$(sha256sum "$dir/app-x86_64-release.apk" | cut -d' ' -f1)" \
      timeout 2400 python3 tool/android_scenario/scenario.py ) > "$dir/scenario.log" 2>&1
  local rc=$?
  sum="$(grep -E '^SCENARIO:' "$dir/scenario.log" | tail -1)"
  echo "STAGE scenario rc=$rc ${sum:-no SCENARIO line}"
  return "$rc"
}

# The branch under test goes into the build tree, created here when missing.
# Never into the tree the script runs from.
prepare_tree() { # sha
  if [ ! -e "$WT/.git" ]; then
    [ ! -e "$WT" ] || [ -z "$(ls -A "$WT" 2>/dev/null)" ] || { echo "STAGE worktree FAIL: $WT exists and is not a worktree"; return 96; }
    git -C "$CANON" worktree add -q --detach "$WT" "$1" || { echo "STAGE worktree FAIL: cannot create $WT"; return 96; }
  fi
  ( cd "$WT" && git checkout -q -f --detach "$1" && git clean -fdq ) || { echo "STAGE checkout FAIL"; return 97; }
}

# ---- one branch --------------------------------------------------------------
pipeline() { # sha branch dir ; rc 0 = OK, 75 = deferred (nothing recorded)
  local sha="$1" br="$2" dir="$3"
  prepare_tree "$sha" || return $?
  if [ -n "${PB_PIPELINE_CMD:-}" ]; then $PB_PIPELINE_CMD "$sha" "$br" "$dir"; return $?; fi
  if [ -n "${REUSE_android:-}" ]; then
    # tool-only change since the last Android build: that build's APK is reused, the scenario runs
    # with this tree's tool/ code
    local prev; prev="$(bdir_of "$br")"
    cp "$prev/app-x86_64-release.apk" "$dir/app-x86_64-release.apk" || { echo "STAGE android FAIL: cannot reuse the APK"; return 94; }
    cp "$prev/app-x86_64-release.apk.mode" "$dir/app-x86_64-release.apk.mode" 2>/dev/null || true
    : > "$dir/cores.done"
    echo "STAGE android REUSED build of ${REUSE_android:0:12} (tool/ only changed) apk_sha256=$(sha256sum "$dir/app-x86_64-release.apk" | cut -d' ' -f1)"
    phase_scenario "$dir"
    return $?
  fi
  local rc
  if [ -n "${PB_ANDROID_BUILD_CMD:-}" ]; then   # test seam: replaces the slot build
    $PB_ANDROID_BUILD_CMD "$sha" "$br" "$dir"; rc=$?
  else
    [ -x "$WT/scripts/slot_run.sh" ] || { echo "STAGE slot FAIL: no scripts/slot_run.sh in this tree"; return 98; }
    ( cd "$WT" && scripts/slot_run.sh --as "$SLOT_NAME" --note "push_build $br ${sha:0:12}" --ttl 150 --wait 180 \
        --log "$dir/build.log" -- "$SELF" --phase-build "$sha" "$br" "$dir" ) > "$dir/slot.out" 2>&1
    rc=$?
    grep -E '^STAGE|^core ' "$dir/build.log" 2>/dev/null
    cat "$dir/slot.out"
  fi
  [ "$rc" = 0 ] || return "$rc"
  printf '%s\n' "$sha" > "$STATE/built.android"
  phase_scenario "$dir"
}

# ---- build reuse: a tool/-only change does not rebuild ---------------------------
# rc 0 and the last built sha on stdout when every commit between the last build of the platform
# ($STATE/built.<platform>, written after a real build) and $2 touches only tool/ and the platform's
# artefact is still there (android: the APK in the last verdict directory $3); rc 1 otherwise (build as usual). No previous build, an unknown or
# non-ancestor sha, or no changed path at all is a rebuild. PB_REUSE_BUILD=0 turns it off.
reuse_sha() { # platform sha lastdir
  local p="$1" sha="$2" b files
  [ "${PB_REUSE_BUILD:-1}" = 1 ] || return 1
  b="$(cat "$STATE/built.$p" 2>/dev/null)"; [ -n "$b" ] || return 1
  git --git-dir="$CANON" merge-base --is-ancestor "$b" "$sha" 2>/dev/null || return 1
  files="$( { git --git-dir="$CANON" diff --name-only "$b" "$sha"; git --git-dir="$CANON" log -m --name-only --format= "$b..$sha"; } 2>/dev/null)" || return 1
  [ -n "$files" ] || return 1
  ! printf '%s\n' "$files" | grep -qv '^tool/' || return 1
  case "$p" in
    android) [ -f "$3/app-x86_64-release.apk" ] || return 1 ;;
    linux) [ -d "${PB_LINUX_BUNDLE:-$WT/build/linux/x64/release/bundle}" ] || return 1 ;;
  esac
  printf '%s' "$b"
}

# START_LINUX_STEP
# purpose: After the Android verdict of a sha, build the Linux bundle of the same sha, push it to
#   the spare node, run the scenario there and pull the evidence, then say one Linux line.
# intent: Off unless PB_LINUX=1. The scripts that do it are the committed ones of the tree under
#   test (tool/linux/build.sh, tool/linux/spare_node.sh push, run, pull). A failure of any part makes
#   the Linux line FAIL with the step named and never changes the Android verdict, the journal or
#   the return code; the function always returns 0. The node's evidence is pulled even when the
#   run was red. Logs go to <branch dir>/linux/, the line to <branch dir>/linux.line.
# context: The build is wrapped in guarded_build.sh (power canary, 80C, memory); its options come from
#   PB_LINUX_GUARD_ARGS (at least one --nvr-parent REGEX; without it the guard refuses, step guard).
#   Test seams: PB_LINUX_GUARD_CMD (replaces the wrapper, receives the build command),
#   PB_LINUX_BUILD_CMD (default `bash tool/linux/build.sh build`, run in the build
#   tree), PB_SPARE_CMD (default `bash <build tree>/tool/linux/spare_node.sh`), PB_LINUX_BUNDLE.
#   The run is started with SPARE_MODE=${PB_SPARE_MODE:-full}: the normal full run with gates. In full
#   mode Linux counts green only when the run's GATE line says GATE=1, REPEAT>=1 and SCENARIO=OK; a
#   GATE=0 result is LINUX FAIL step=ungated. PB_SPARE_MODE=lite (manual use) keeps the short lite check
#   and its GATE=0 REPEAT=1 line.
# END_LINUX_STEP
linux_step() { # sha branch dir task
  local sha="$1" dir="$3" task="$4" ld="$3/linux" shown="${5:-$3}/linux" step="" gate="" scn="" fed v=OK
  [ "${PB_LINUX:-0}" = 1 ] || return 0
  mkdir -p "$ld"
  fed="${PB_SPARE_CMD:-bash $WT/tool/linux/spare_node.sh}"
  # the build runs inside tool/linux/guarded_build.sh: its exit 2 (canary, heat, no parent) and 4
  # (guarded processes changed) are step guard, 3 (the build itself failed) is step build
  local grc reused=""
  if [ -n "${REUSE_linux:-}" ]; then
    reused=" build=reused:${REUSE_linux:0:12}"; grc=0
    echo "build reused from ${REUSE_linux:0:12} (tool/ only changed)" > "$ld/build.log"
  else
    ( cd "$WT" && export BARECHAT_CORE_STORE="$CORE_STORE_DIR" && flutter_lock ${PB_LINUX_GUARD_CMD:-bash tool/linux/guarded_build.sh $PB_LINUX_GUARD_ARGS --} ${PB_LINUX_BUILD_CMD:-bash tool/linux/build.sh build} ) > "$ld/build.log" 2>&1
    grc=$?
    [ "$grc" != 0 ] || printf '%s\n' "$sha" > "$STATE/built.linux"
  fi
  if [ "$grc" = 2 ] || [ "$grc" = 4 ]; then step=guard
  elif [ "$grc" != 0 ]; then step=build
  elif ! ( cd "$WT" && SPARE_BUNDLE="${PB_LINUX_BUNDLE:-$WT/build/linux/x64/release/bundle}" $fed push "$sha" ) > "$ld/push.log" 2>&1; then step=push
  else
    ( cd "$WT" && SPARE_MODE="${PB_SPARE_MODE:-full}" $fed run "$sha" ) > "$ld/run.out" 2> "$ld/run.err" || step=run
    gate="$(grep '^GATE=' "$ld/run.out" 2>/dev/null | tail -1)"
    [ -n "$gate" ] || { [ -n "$step" ] || step=run; }
    scn="$(printf '%s' "$gate" | sed -n 's#.*table=.*/\(scn-[A-Za-z0-9_.-]*\)/steps\.tsv.*#\1#p')"
    if [ -n "$scn" ]; then
      ( cd "$WT" && $fed pull "$scn" ) > "$ld/pull.log" 2>&1 || { [ -n "$step" ] || step=pull; }
    elif [ -z "$step" ]; then step=pull; fi
    if [ -z "$step" ] && [ "${PB_SPARE_MODE:-full}" = full ]; then
      case "$gate" in
        "GATE=1 REPEAT="[1-9]*" SCENARIO=OK"*) ;;
        *) step=ungated ;;
      esac
    fi
  fi
  [ -z "$step" ] || v=FAIL
  printf 'LINUX %s step=%s %s%s\n' "$v" "${step:--}" "${gate:-no GATE line}" "$reused" > "$dir/linux.line"
  say "LINUX $v ${sha:0:12} step=${step:--}"
  printf 'NOTE: #%s push_build linux %s: %s (step: %s) %s. Log: %s\n' "$task" "${sha:0:12}" "$v" "${step:--}" "${gate:-no GATE line}" "$shown" | hub_say
  return 0
}

# START_WINDOWS_STEP
# purpose: After the Android verdict of a sha, build the Windows bundle of the same sha in the
#   windows11 guest and say one Windows line.
# intent: Off unless PB_WINDOWS=1. First the stand accounts file (STAND_ACCOUNTS_FILE from the
#   environment: the stand's own file holding the fixed pair; the scenario registers nothing and
#   gets that very path) must be set and readable, else step=accounts with the reason, before any
#   guest work. Then the homeserver the scenario types into the guest app, PB_WIN_HOMESERVER (default
#   PB_HOMESERVER, the Android stage's address), must not be a host-loopback address (127.x, localhost,
#   ::1: unreachable from the guest), else step=homeserver, before any guest work. Order after that: the guest must answer guest-ping (else step=guest, with the
#   reason in the line; nothing is retried and the guest is never rebooted, reset or powered off);
#   the guest's own old build directories are pruned by tool/windows/guest_retention.py --apply
#   (exact paths, only C:\bc-* and Temp\bc-guest\input*, bc-gb/bc-store and the other permanent dirs
#   kept), a prune failure is named in the line (prune=FAIL; exit 2 = only sharing violations, prune=SKIPPED) and the build still runs; then
#   tool/windows/guest_release.py builds, packages and verifies the zip. After an OK build the guest
#   scenario (tool/windows/stand_scenario.py, seam PB_WIN_SCENARIO_CMD) runs; its SCENARIO line goes into
#   the line (scenario=OK steps=N/M; FAIL names its step; no SCENARIO line = step=scenario-noline). A failure never changes the Android
#   verdict, the journal or the Linux line; the function always returns 0.
# context: BC_GUEST_DOMAIN must be in the environment (see guest_agent.py), else step=guest.
#   PB_WIN_HOMESERVER: homeserver URL as the guest reaches it (STAND_HOMESERVER of the Windows scenario).
#   Test seams: PB_WIN_PING_CMD, PB_WIN_RETENTION_CMD, PB_WIN_BUILD_CMD, PB_WIN_SCENARIO_CMD (each runs in the build tree),
#   PB_WIN_TIMEOUT (build seconds, default 6000). Logs in <branch dir>/windows/, line in windows.line.
# END_WINDOWS_STEP
win_ping() {
  if [ -n "${PB_WIN_PING_CMD:-}" ]; then $PB_WIN_PING_CMD; return $?; fi
  [ -n "${BC_GUEST_DOMAIN:-}" ] || { echo "BC_GUEST_DOMAIN is not set"; return 1; }
  timeout 60 python3 -c "import sys; sys.path.insert(0, 'tool/windows'); import guest_agent as G; G.agent({'execute': 'guest-ping'}, timeout=30)"
}
windows_step() { # sha branch dir task
  local sha="$1" dir="$3" task="$4" wd="$3/windows" shown="${5:-$3}/windows" scn sline step="" reason="" prune=ok last="" v=OK rc=0 reused=""
  [ "${PB_WINDOWS:-0}" = 1 ] || return 0
  mkdir -p "$wd"
  if [ -z "${STAND_ACCOUNTS_FILE:-}" ]; then
    step=accounts; reason="stand accounts file not configured (STAND_ACCOUNTS_FILE is empty)"
  elif [ ! -r "$STAND_ACCOUNTS_FILE" ]; then
    step=accounts; reason="stand accounts file not readable (STAND_ACCOUNTS_FILE)"
  elif win_hs="${PB_WIN_HOMESERVER:-${PB_HOMESERVER:-}}"; win_hs_host="${win_hs#*://}"; win_hs_host="${win_hs_host#*@}"; win_hs_host="${win_hs_host%%[/?#]*}"
       case "$win_hs_host" in "["*) win_hs_host="${win_hs_host%%]*}]" ;; *) win_hs_host="${win_hs_host%%:*}" ;; esac
       case "$win_hs_host" in 127.*|localhost|"[::1]") true ;; *) false ;; esac; then
    step=homeserver; reason="Windows homeserver is a host-loopback address, unreachable from the guest; set PB_WIN_HOMESERVER"
  elif ! ( cd "$WT" && win_ping ) > "$wd/ping.log" 2>&1; then
    step=guest; reason="guest did not answer guest-ping ($(tail -1 "$wd/ping.log" | tr -d '\n\t' | cutc 120)); not rebooted"
  else
    if [ -n "${REUSE_windows:-}" ]; then
      reused=" build=reused:${REUSE_windows:0:12}"; prune=SKIPPED
      echo "build reused from ${REUSE_windows:0:12} (tool/ only changed)" > "$wd/build.log"
    else
    ( cd "$WT" && ${PB_WIN_RETENTION_CMD:-python3 tool/windows/guest_retention.py --candidate bc-gb --state $STATE/windows-retention-locks.json --apply} ) > "$wd/retention.log" 2>&1; rc=$?
    case $rc in 0) ;; 2) prune=SKIPPED ;; *) prune=FAIL ;; esac
    if ( cd "$WT" && BARECHAT_CORE_STORE="$CORE_STORE_DIR" timeout "${PB_WIN_TIMEOUT:-6000}" ${PB_WIN_BUILD_CMD:-python3 tool/windows/guest_release.py --repo $CANON --rev $sha --core-store $CORE_STORE_DIR --out $wd/release} ) > "$wd/build.log" 2>&1; then
      printf '%s\n' "$sha" > "$STATE/built.windows"
    else
      step=build; reason="$(tail -1 "$wd/build.log" | tr -d '\n\t' | cutc 160)"
    fi
    fi
    last="$(tail -1 "$wd/build.log" 2>/dev/null | tr -d '\n\t' | cutc 160)"
  fi
  scn=none
  if [ -z "$step" ]; then
    # the scenario on the release just built, as Android's phase_scenario does: one SCENARIO line decides
    ( cd "$WT" && STAND_HOMESERVER="${PB_WIN_HOMESERVER:-${PB_HOMESERVER:-}}" STAND_ACCOUNTS_FILE="$STAND_ACCOUNTS_FILE" STAND_OUT="$wd/scn" \
        STAND_LINUX_BUNDLE="${PB_LINUX_BUNDLE:-$WT/build/linux/x64/release/bundle}" STAND_WIN_EXE_DIR="${PB_WIN_EXE_DIR:-C:\bc-gb\build\windows\x64\runner\Release}" \
        timeout 2400 ${PB_WIN_SCENARIO_CMD:-python3 tool/windows/stand_scenario.py} ) > "$wd/scenario.log" 2>&1; rc=$?
    sline="$(grep -E '^SCENARIO:' "$wd/scenario.log" | tail -1)"
    case "$sline" in
      "SCENARIO: OK"*) if [ "$rc" = 0 ]; then scn="OK $(printf '%s' "$sline" | grep -oE 'steps=[0-9/]+' | head -1)"; else step=scenario-rc; scn=FAIL; reason="scenario rc=$rc: $sline"; fi ;;
      "SCENARIO: FAIL"*) step="$(printf '%s' "$sline" | sed -nE 's/.* step=([^ ]+).*/\1/p')"; step="$(clean_step "$step")"; step="${step:-scenario}"; scn=FAIL; reason="$(printf '%s' "$sline" | tr -d '\t' | cutc 160)" ;;
      *) step=scenario-noline; scn=FAIL; reason="no SCENARIO line (rc=$rc)" ;;
    esac
  fi
  [ -z "$step" ] || v=FAIL
  printf 'WINDOWS %s step=%s prune=%s scenario=%s %s%s\n' "$v" "${step:--}" "$prune" "$scn" "${reason:-$last}" "$reused" > "$dir/windows.line"
  say "WINDOWS $v ${sha:0:12} step=${step:--} prune=$prune"
  printf 'NOTE: #%s push_build windows %s: %s (step: %s, prune: %s, scenario: %s) %s. Log: %s\n' "$task" "${sha:0:12}" "$v" "${step:--}" "$prune" "$scn" "${reason:-$last}" "$shown" | hub_say
  return 0
}

# START_VERDICT3
# purpose: One verdict per sha with three platform rows, in <branch dir>/verdict3 and one hub NOTE.
# intent: Rows ANDROID, LINUX, WINDOWS, each with its reason (failed step, rc, the platform's own
#   line). A platform whose step is off (PB_LINUX / PB_WINDOWS not 1) shows `off`, never OK, so a
#   missing platform cannot read as a pass. Reads only what the steps wrote; changes no verdict.
# END_VERDICT3
verdict3() { # sha dir task android_verdict rc failed_step
  local sha="$1" dir="$2" task="$3" av="$4" arc="$5" ast="$6" l w a
  a="ANDROID $av step=${ast:--} rc=$arc"
  [ -z "${REUSE_android:-}" ] || a="$a build=reused:${REUSE_android:0:12}"
  if [ -f "$dir/linux.line" ]; then l="$(cat "$dir/linux.line")"; else l="LINUX off"; fi
  if [ -f "$dir/windows.line" ]; then w="$(cat "$dir/windows.line")"; else w="WINDOWS off"; fi
  printf '%s\n%s\n%s\n' "$a" "$l" "$w" > "$dir/verdict3"
  # The run status: OK only when every platform is OK. A FAIL fails the run; an `off` platform
  # that is required (required_set) fails it with step off/disabled. RUN_ST names platform and step.
  RUN_V=OK; RUN_ST=""
  [ "$av" = OK ] || { RUN_V=FAIL; RUN_ST="android:${ast:--}"; }
  local p line st state
  for p in linux windows; do
    if [ "$p" = linux ]; then line="$l"; else line="$w"; fi
    state="$(printf '%s' "$line" | awk '{print $2}')"
    case "$state" in
      OK) ;;
      FAIL) st="$(printf '%s' "$line" | sed -nE 's/.* step=([^ ]+).*/\1/p')"; st="$(clean_step "$st")"; RUN_V=FAIL; RUN_ST="${RUN_ST:+$RUN_ST,}$p:${st:--}" ;;
      *) case ",$(required_set)," in *",$p,"*) RUN_V=FAIL; RUN_ST="${RUN_ST:+$RUN_ST,}$p:off/disabled";; esac ;;
    esac
  done
  say "VERDICT3 ${sha:0:12} $(printf '%s | %s | %s' "${a%% step*}" "${l%% step*}" "${w%% step*}")"
  printf 'NOTE: #%s push_build verdict %s: %s | %s | %s. Log: %s\n' "$task" "${sha:0:12}" "$a" "$l" "$w" "$dir/verdict3" | hub_say
}

process() { # sha branch
  local sha="$1" br="$2" dir run t0 rc why used task msg
  dir="$(bdir_of "$br")"; run="$dir.run"
  msg="$(git --git-dir="$CANON" log -1 --format=%B "$sha" 2>/dev/null)"
  task="$(task_of "$msg" "$br")"
  why="$(mem_ok)" || { say "DEFER $br ${sha:0:12}: $why"; return 0; }
  # The new run is built in its own directory; the directory of the last verdict (its
  # run.log) is replaced only when the new verdict is recorded, never at the start.
  rm -rf "$run"
  used="$(du -sk "$STATE" | cut -f1)"
  if [ "$used" -gt "$CEILING_KB" ]; then
    # Like a memory deferral: no journal line, so the sha is tried again once there is room,
    # and the directory of the last verdict (its run.log) is not touched. The hub is told once per sha.
    say "REFUSED $br ${sha:0:12}: state ${used}kB > ${CEILING_KB}kB (no verdict recorded, retried when there is room)"
    if [ "$(cat "$STATE/ceiling-noted" 2>/dev/null)" != "$sha" ]; then
      printf '%s\n' "$sha" > "$STATE/ceiling-noted"
      printf 'NOTE: #%s push_build %s %s REFUSED: state %s kB exceeds the ceiling %s kB; retried when there is room\n' "$task" "$br" "${sha:0:12}" "$used" "$CEILING_KB" | hub_say
    fi
    return 0
  fi
  mkdir -p "$run"
  t0=$SECONDS
  say "START $br ${sha:0:12} task=$task"; RAN_BRANCH=1
  # Android (build + scenario), Linux and Windows run side by side: the Android pipeline starts at
  # once, the two desktop stages as soon as it has the cores in the store ($run/cores.done), or
  # when it ends without them. Each stage keeps its own log and verdict line; the tick waits for
  # all three and one failing stage never stops the others.
  local ppid lpid wpid rp
  for rp in android linux windows; do   # tool/-only change since a platform's last build: reuse it
    printf -v "REUSE_$rp" '%s' "$(reuse_sha "$rp" "$sha" "$dir")"
  done
  [ "${PB_WINDOWS:-0}" = 1 ] || REUSE_windows=""; [ "${PB_LINUX:-0}" = 1 ] || REUSE_linux=""
  [ -z "${PB_PIPELINE_CMD:-}" ] || REUSE_android=""   # a stubbed pipeline builds nothing here
  ( pipeline "$sha" "$br" "$run" ) > "$run/run.log" 2>&1 &
  ppid=$!; lpid=""; wpid=""
  trap 'kill "$ppid" $lpid $wpid 2>/dev/null; exit 143' TERM INT HUP   # a killed tick takes its stages with it
  while [ ! -e "$run/cores.done" ] && kill -0 "$ppid" 2>/dev/null; do sleep "${PB_POLL:-1}" 9>&-; done
  linux_step "$sha" "$br" "$run" "$task" "$dir" & lpid=$!
  windows_step "$sha" "$br" "$run" "$task" "$dir" & wpid=$!
  wait "$ppid"; rc=$?
  wait "$lpid"; wait "$wpid"
  trap - TERM INT HUP
  if [ "$rc" = 75 ]; then rm -rf "$run"; say "DEFER $br ${sha:0:12}: heavy step could not start (rc 75)"; return 0; fi
  local v=OK; [ "$rc" = 0 ] || v=FAIL
  local st=-; [ "$v" = OK ] || st="$(failed_step "$run")"
  local dl; dl="$(step_delays "$run")"
  # the new verdict replaces the old directory; paths in the run log name the final place
  rm -rf "$dir"; mv -T "$run" "$dir" || mkdir -p "$dir"
  sed -i "s#$run/#$dir/#g" "$dir/run.log" 2>/dev/null || true
  # The platform stages have finished (they ran in parallel with Android above); the journal row and the hub line carry the status of all three.
  verdict3 "$sha" "$dir" "$task" "$v" "$rc" "$st"
  local fv="$RUN_V" fst="$RUN_ST" fnote=""
  [ "$fv" = OK ] || fnote=" Failed: $fst."
  # an Android-only failure keeps the plain step name in the journal (as before); others are platform:step
  local jst="$fst"; [ "$fst" != "android:${st:--}" ] || jst="$st"
  record "$sha" "$br" "$fv" "$((SECONDS - t0))" "$task" "rc=$rc" "${jst:--}" "$dl"
  say "$fv $br ${sha:0:12} rc=$rc"
  printf 'NOTE: #%s push_build %s %s: %s (rc=%s, %ss).%s Log: %s (stages: %s)\n' "$task" "$br" "${sha:0:12}" "$fv" "$rc" "$((SECONDS - t0))" "$fnote" "$dir/run.log" "$(grep -E '^STAGE' "$dir/run.log" | tr '\n' ';' | cutc 400)" | hub_say
  if [ "$fv" = OK ]; then after_ok "$sha" "$br"; fi
  return 0
}

# ---- publish step: the master tip's Android build into PB_PUBLISH_ROOT ---------
pub_say() { if [ "${PUB_DRY:-0}" = 1 ]; then echo "publish: $*"; else say "publish: $*"; fi; }

# prints the APK of a branch directory whose LAST journal run is sha $1 with OK
pub_find_apk() {
  local b m
  [ -f "$JOURNAL" ] || return 1
  for b in $(awk -F'\t' -v s="$1" '$4!="BASELINE" {sh[$3]=$2; v[$3]=$4} END {for (b in sh) if (sh[b]==s && v[b]=="OK") print b}' "$JOURNAL"); do
    if [ -f "$(bdir_of "$b")/app-x86_64-release.apk" ]; then
      m="$(cat "$(bdir_of "$b")/app-x86_64-release.apk.mode" 2>/dev/null)"
      if [ "$m" = tag ]; then printf '%s' "$(bdir_of "$b")/app-x86_64-release.apk"; return 0; fi
      pub_say "refused the APK of ${1:0:12} in $(bdir_of "$b"): build mode is ${m:-unknown (no marker)}, only tag builds are published" >&2
    fi
  done
  return 1
}

publish_step() { # DRY(0|1)
  local m dest apk tmp pm="$PB_MODE"
  PUB_DRY="$1"
  [ -n "${PB_PUBLISH_ROOT:-}" ] || { pub_say "off"; return 0; }
  [ -d "$PB_PUBLISH_ROOT" ] || { pub_say "root $PB_PUBLISH_ROOT is not a directory, nothing published"; return 0; }
  m="$(git -C "$CANON" rev-parse -q --verify refs/heads/master 2>/dev/null)" || { pub_say "cannot read master of the canon, nothing published"; return 0; }
  dest="$PB_PUBLISH_ROOT/android-${m:0:8}-release"
  [ ! -e "$dest" ] || { pub_say "android-${m:0:8}-release is already there, nothing to do"; return 0; }
  { [ -f "$JOURNAL" ] && awk -F'\t' -v s="$m" '$2==s && $4=="OK" {f=1} END {exit f?0:1}' "$JOURNAL"; } \
    || { pub_say "no OK for master ${m:0:12} in the journal, nothing published"; return 0; }
  if ! apk="$(pub_find_apk "$m")"; then
    if already_done "$m" master; then pub_say "master ${m:0:12} has a run of its own without an APK, not queued again"; return 0; fi
    if [ "$PUB_DRY" = 1 ]; then pub_say "would queue ${m:0:12} for a build as branch master, then put it out as android-${m:0:8}-release"; return 0; fi
    pub_say "no APK of ${m:0:12} left, building it as branch master"
    set_mode tag; process "$m" master; set_mode "$pm"   # a published build is always a tag (release profile) build
    apk="$(pub_find_apk "$m")" || { pub_say "master ${m:0:12} has no APK after its build, nothing published"; return 0; }
  fi
  if [ "$PUB_DRY" = 1 ]; then pub_say "would put out android-${m:0:8}-release from $apk"; return 0; fi
  tmp="$(mktemp -d "$PB_PUBLISH_ROOT/.publish.XXXXXX")" || { pub_say "cannot make a temporary directory in the root"; return 0; }
  if cp "$apk" "$tmp/app-x86_64-release.apk" && printf '%s\n' "$m" > "$tmp/BASE.txt" && chmod 755 "$tmp" && mv -T "$tmp" "$dest"; then
    pub_say "put out android-${m:0:8}-release from $apk"
  else
    rm -rf "$tmp"; pub_say "put out of android-${m:0:8}-release failed, temporary directory removed"
  fi
  return 0
}

tick() {
  mkdir -p "$STATE"
  exec 9> "$STATE/lock"
  flock -n 9 || exit 0
  local sha
  # Only the tip of the canon master is built; task/* branches never are. The tip is read
  # once per tick, so when master moved during a build the next tick takes the newest tip
  # and the ones in between are skipped.
  sha="$(git ls-remote "$CANON" refs/heads/master 2>/dev/null | awk '$2=="refs/heads/master" {print $1; exit}')"
  # First tick ever: the tip that exists now is baseline, nothing is built.
  if [ ! -f "$JOURNAL" ]; then
    [ -z "$sha" ] || record "$sha" master BASELINE 0 - "first tick"
    touch "$JOURNAL"; say "BASELINE: master tip ${sha:0:12} recorded, nothing built"
    return 0
  fi
  # the leftover task_* directories go first, so they cannot hold the state above the ceiling
  prune_state 0 > /dev/null 2>&1 || true
  if [ -n "$sha" ] && ! already_done "$sha" master; then process "$sha" master; fi
  publish_step 0
  # with the flag on, what the limit left over is taken on the next tick, not only after a verdict
  if [ "${BRANCHES_DONE:-0}" != 1 ] && [ "${PB_DELETE_MERGED:-0}" = 1 ]; then BRANCHES_DONE=1; branches_step; fi
  keep_one_step
}

# bash reads a script as it runs, so run from a private copy. The tree the script
# was started from is not a build tree and is never checked out here.
if [ "${1:-}" = "--prune-dry-run" ]; then prune_state 1; exit $?; fi
if [ "${1:-}" = "--publish-dry-run" ]; then publish_step 1; exit 0; fi
if [ "${1:-}" = "--branch-dry-run" ]; then   # the branch rule's verdict for every task/* branch; deletes nothing
  branch_snapshot || { echo "cannot read master of the canon" >&2; exit 1; }
  while read -r s ref; do
    if v="$(branch_rule "${ref#refs/heads/}" "$s")"; then echo "would delete ${ref#refs/heads/} $s: $v"; else echo "kept ${ref#refs/heads/}: $v"; fi
  done <<< "$BR_SNAP"
  exit 0
fi
if [ -z "${PB_SELF_COPY:-}" ]; then
  src_tree="$(git -C "$(dirname "$SELF")" rev-parse --show-toplevel 2>/dev/null)"
  bt="$(readlink -f "$PB_BUILD_TREE")"
  if [ -n "$src_tree" ] && [ "$bt" = "$(readlink -f "$src_tree")" ]; then
    echo "push_build: PB_BUILD_TREE is the tree this script runs from; it must be a separate worktree" >&2; exit 2
  fi
  export PB_SRC_DIR="$(dirname "$SELF")"
  mkdir -p "$STATE"; cp "$SELF" "$STATE/run.$$.sh" && chmod +x "$STATE/run.$$.sh"
  PB_SELF_COPY=1 "$STATE/run.$$.sh" "$@"; rc=$?; rm -f "$STATE/run.$$.sh"; exit "$rc"
fi

case "${1:-}" in
  --phase-build) shift; phase_build "$@"; exit $? ;;
  "") tick ;;
  *) echo "usage: push_build.sh" >&2; exit 2 ;;
esac
