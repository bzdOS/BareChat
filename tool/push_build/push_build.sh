#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_PUSH_BUILD
# purpose: Build and test the tip of the canon master without a session: source id,
#   missing cores in parallel, Android x86_64 release, the android_scenario on the
#   device, then one OK/FAIL verdict in the hub. task/* branches are not built.
# intent: Run by a systemd timer every minute (Type=oneshot, so one instance at a time).
#   The instance is a DISPATCHER (tick): it holds $STATE/lock and, every PB_POLL_SEC (15) s,
#   reads the master tip; a tip with no verdict in the journal that is not already running
#   starts at once as its own background run (process) in a free build slot, whatever else is
#   running: there is no cap but the slot count (PB_SLOTS, default 3). Intermediate tips are
#   still skipped (when a slot frees the newest tip is taken). The dispatcher exits when no run
#   is left and the tip is done (verdict) or could not start (deferred; the timer retries).
#   Slot 1 is $PB_BUILD_TREE (warm, incremental). A slot k>=2 is a fuse-overlayfs mount at
#   ${PB_BUILD_TREE}-k over the frozen copy $STATE/build-base, with its own upper/work dirs
#   $STATE/slot-k/ (disk cost = the delta of the run only); mounted when the run takes the slot,
#   unmounted and its upper/work removed when the run ends (trap, also on failure) and on the
#   dispatcher's start (stale mounts). build-base is refreshed (rsync from slot 1) only in
#   housekeeping, when no k>=2 slot is mounted and a slot-1 run built successfully; until it
#   exists, or when fuse-overlayfs is missing or a mount fails, only the working slots are used
#   ("slot k unavailable: <reason>" in tick.log; never a full copy). The overlay slot has no
#   .git: a minimal git dir per slot ($STATE/slot-k/git, objects via alternates from the canon) and a
#   .git file in the mount point give it its own HEAD and index (seeded from build-base's
#   commit), so slot 1's worktree is never touched. Each run writes into its own
#   $STATE/run-<sha12>/ (marker $STATE/running/<sha> against a double start, removed on exit)
#   and at its end publishes a hard-link copy as $STATE/master/ (what verdict-task.py and
#   autobuild-verdict.sh read), under $STATE/publish.lock and only when no newer sha is
#   published already; the journal row, hub notes, fail-keep copy and pins stay per sha.
#   Device lanes are serialized across runs by blocking locks that do not count against a
#   stage's timeout ("waited <n>s for <lane>"): the Android device ($PB_DEVICE_LOCK, up to
#   PB_LOCK_WAIT, default 3600 s), $STATE/windows-guest.lock (whole Windows stage),
#   $STATE/headless.lock (headless gate); the spare node keeps its own .run.lock wait and the
#   flutter lock is per slot ($STATE/flutter-build-<k>.lock). Housekeeping (prune, publish,
#   branches, keep-one, build-base refresh) runs once per dispatcher. A master sha that has a
#   verdict in the journal is never run again; the master directory keeps the last published
#   verdict's run.log; task_* directories left from the time branches were built are removed,
#   old run-<sha12> directories beyond PB_RUN_KEEP (6) too, never one with a running marker;
#   the whole state is capped (build-base is not counted).
# context: Only CALLS scripts/build-core.sh, scripts/slot_run.sh,
#   scripts/build-android-release.sh and tool/android_scenario/scenario.py from
#   the checked-out tree; edits none. Does not touch the canon hooks.
# END_PUSH_BUILD
#
# Usage: push_build.sh                 one dispatcher run (what a timer runs)
#        push_build.sh --prune-dry-run   print the task_* directories a tick would remove (all of
#                                        them; with du -sh), remove nothing, write nothing;
#                                        needs only PB_CANON and PB_STATE
#        push_build.sh --branch-dry-run  print the branch-deletion rule's verdict and reason for
#                                        every task/* branch; deletes nothing; needs PB_CANON PB_STATE
#        push_build.sh --publish-dry-run print what the publish step would put out or queue
#                                        (see PB_PUBLISH_ROOT); writes nothing; needs PB_CANON PB_STATE
#                                        PB_SLOTS (3) parallel runs; PB_POLL_SEC (15) tip poll; PB_RETRY_SEC (60)
#                                        PB_STAND_WATCH_SEC (30) stand probe period inside a run; PB_STAND_WATCH_CMD (test seam,
#                                        prints "<code> <time>"); PB_STAND_WINDOW_SEC (300) / PB_STAND_DOWN_SHARE (0.5): stand down
#                                        when a window of that many seconds of samples is at least that share non-200;
#                                        PB_STAND_RERUN_MAX (3) runs of one tip that stand-down FAIL rows allow;
#                                        PB_STAND_UP_SEC (300) the stand answers 200 that long before such a re-run starts
#        push_build.sh --full-rerun   (one tick for the master tip even with a verdict, build reuse off, no publish/branches/keep-one)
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
#     (seconds to wait for the lock, default 3600),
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
#   REQ-AUTH-032 second stand (optional, one different server + one account for the second account leg):
#     PB_HOMESERVER_B, PB_USER_B — passed to the stand scenarios as BARECHAT_HS_SECOND and WL_USER_B.
#   FAIL evidence (pin): while a master run's Windows line (or its Android row) is FAIL, that
#     platform's scenario run directories are pinned ($STATE/pinned-scn.txt, "<platform> <label>",
#     newest last) and the next verdict of the same branch moves them to
#     $STATE/pinned-runs/<platform>-<label> instead of deleting them, so a FAIL can be analysed
#     after the fact. The platform's first OK lifts its pins and removes its saved runs (an
#     unpinned run is deleted by the next replacement again). At most PB_SCN_PIN_MAX (default 5)
#     pins per platform are kept; the Linux tables are not
#     handled here: only the local end of spare_node.sh pull keeps them (the PULL_DIR keep-5 and
#     pinned-runs.txt); the spare node's own wl-runs has no rotation or pin. The Linux line and
#     note carry the pulled copy's own path (the pull's "pulled: <id> -> <dest>" line), so the
#     analysis starts from a path this side keeps, not from the node's wl-runs path of the GATE line.
#   Optional, after an OK verdict (each off until set; see after_ok): PB_DELETE_MERGED=1
#     (delete the merged task/* branches of the canon that no worktree has checked out),
#     PB_BUNDLES_ROOT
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
# --git-dir wants a git dir, not a work tree: PB_CANON may be a bare repo or a checkout/worktree (.git a file).
CANON_GIT="$(git -C "$CANON" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || CANON_GIT="$CANON"
CEILING_KB="${PB_CEILING_KB:-31457280}"          # 30 GiB
MIN_MEM_KB="${PB_MIN_MEM_KB:-8388608}"           # 8 GiB MemAvailable
MIN_SWAP_KB="${PB_MIN_SWAP_KB:-31457280}"        # 30 GiB SwapFree
MEMINFO="${PB_MEMINFO:-/proc/meminfo}"
# START_SPACE_GUARDS
# purpose: Keep a nearly full disk from starting a build that cannot finish, and keep the build
#   tree from growing without bound: the tick's artifacts only ever accumulate in it.
# intent: process() defers the whole build when the filesystem holding DF_DIR has fewer than
#   MIN_DISK_KB free (disk_ok; PB_DF_OVERRIDE_KB replaces the measurement in tests, the knob
#   scripts/build_guard.sh names BG_DF_OVERRIDE_GB) — and that deferral, unlike the memory
#   stop, writes one "disk-stop" line into the journal (disk_stop_note), because a build that
#   never started leaves no run directory to read. Before a build the build tree over
#   BT_CEILING_KB loses its longest unused cargo artifacts, then build/ (bt_clean); each is one "bt-clean"
#   journal line, in the free-form shape the journal already carries (fail-keep, pin-fail).
# context: The guards run inside process(), after mem_ok and before any state is touched, so
#   a deferred tick costs one measurement and retries the sha next tick; the ceiling clean
#   runs in the same tick that then builds, so cleaning never costs the tick its verdict.
# END_SPACE_GUARDS
BT_CEILING_KB="${PB_BT_CEILING_KB:-20971520}"    # 20 GiB build tree; over it bt_clean evicts
MIN_DISK_KB="${PB_MIN_DISK_KB:-30720000}"        # 30 GiB free on DF_DIR; under it no build starts
DF_DIR="${PB_DF_DIR:-/}"
DEFAULT_TASK="${PB_DEFAULT_TASK:-}"
TASK_REGEX="${PB_TASK_REGEX:-}"
TASK_PREFIX="${PB_TASK_PREFIX:-}"
DEVICE_LOCK="${PB_DEVICE_LOCK:-}"
LOCK_WAIT="${PB_LOCK_WAIT:-3600}"
DEVICE="${PB_DEVICE:-}"; HOMESERVER="${PB_HOMESERVER:-}"; CONSOLE_BIN="${PB_CONSOLE_BIN:-}"
# The screens the stand scenarios were measured on. The run brings the stand to them and refuses a screen it
# cannot bring there: a scenario run on another screen reports missing buttons of a healthy app.
ANDROID_SCREEN_SIZE="${PB_ANDROID_SCREEN_SIZE:-400x898}"; ANDROID_SCREEN_DENSITY="${PB_ANDROID_SCREEN_DENSITY:-156}"
WIN_SCREEN_SIZE="${PB_WIN_SCREEN_SIZE:-1280x720}"; WIN_SCREEN_DPI="${PB_WIN_SCREEN_DPI:-96}"
# REQ-AUTH-032 second stand: the different-server leg needs its own server and account, named here
# the same way as the primary pair; neither address nor credential is stored in the tree.
HOMESERVER_B="${PB_HOMESERVER_B:-}"; USER_B="${PB_USER_B:-}"
SHARED_STORE="${PB_SHARED_STORE:-}"
# PB_MODE: check (default, the autobuild tick) builds the two Android cores the tick ships — the
# emulator ABI that is tested (x86_64) and the real-phone ABI (arm64) — with the fast cargo profile
# into its own core store; tag (the release path) builds all three Android ABIs with plain release
# into the release store.
set_mode() { # check|tag ; sets the core targets, profile, store and ABIs of that mode
  PB_MODE="$1"; export PB_MODE
  case "$PB_MODE" in
  check) CORE_TARGETS="x86_64-linux-android aarch64-linux-android"; CORE_PROFILE=check-fast; CORE_STORE_DIR="$STATE/core-store-check"; DEFAULT_ABIS=android-x64,android-arm64 ;;
  tag) CORE_TARGETS="aarch64-linux-android armv7-linux-androideabi x86_64-linux-android"; CORE_PROFILE=release; CORE_STORE_DIR="$STATE/core-store"; DEFAULT_ABIS=android-arm,android-arm64,android-x64 ;;
  *) echo "push_build: PB_MODE must be check or tag" >&2; exit 2 ;;
  esac
}
set_mode "${PB_MODE:-check}"
JOURNAL="$STATE/journal.tsv"
WT1="${PB_BUILD_TREE:-}"                       # slot 1's tree; slot k>=2 is "$WT1-k" (an overlay mount)
SLOTS="${PB_SLOTS:-3}"; case "$SLOTS" in ''|*[!0-9]*|0) SLOTS=3 ;; esac
BASE="$STATE/build-base"                       # frozen copy of the warm tree: lowerdir of every overlay slot
BASE_FORMAT=3   # 3: also no .dart_tool/hooks_runner/ (2: build/ holds only build/rust_builder/; a base of format 1 carries gradle/cmake outputs)
POLL_SEC="${PB_POLL_SEC:-15}"; case "$POLL_SEC" in ''|*[!0-9]*|0) POLL_SEC=15 ;; esac
RETRY_SEC="${PB_RETRY_SEC:-60}"; case "$RETRY_SEC" in ''|*[!0-9]*) RETRY_SEC=60 ;; esac
# WATCH: PB_WATCH_REF not set => refs/heads/master and master/verdict3 (byte-for-byte old behavior)
WATCH_REF="${PB_WATCH_REF:-refs/heads/master}"
case "$WATCH_REF" in
  ''|refs/heads/master) WATCH_REF='refs/heads/master'; WATCH_BASE='master' ;;
  refs/heads/integration/trunk) WATCH_BASE='trunk' ;;
  *) WATCH_BASE="$(printf '%s' "$WATCH_REF" | sed 's#^refs/heads/##; s#[^A-Za-z0-9._-]#_#g')" ;;
esac
declare -A LANE_PID=() SLOTUSED=() SLOTDEAD=() SLOTWARN=()
LANE_WAITED=0; FREE_SLOT=""
SELF="$(readlink -f "$0")"
SLOT_NAME="${PB_SLOT_NAME:-}"

now() { date -u +%FT%TZ; }
# One journal line from stdin, appended under $STATE/journal.lock (several runs write it).
jappend() { ( flock 6; cat >> "$JOURNAL" ) 6>"$STATE/journal.lock"; }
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
required_set() { printf '%s' "${PB_REQUIRED_PLATFORMS:-android,linux,windows,headless}"; }

# START_SCN_SKIPS
# purpose: The names of the skipped steps of one scenario log ("SKIP <step> <why>" lines), joined by "+".
# intent: A skipped step is a feature the lane did not check: the row names it (skipped=...) and
#   verdict3 lets it be green only when the cover list accounts for it (skip_uncovered).
# END_SCN_SKIPS
scn_skips() { # scenario log
  [ -f "$1" ] || return 0
  grep -E '^SKIP [^ ]+' "$1" 2>/dev/null | awk '{print $2}' | awk '!s[$0]++' | paste -sd+ -
}

# START_SKIP_UNCOVERED
# purpose: Of the "+"-joined skipped steps of one platform, print those no shared headless scenario
#   checked in this run (the rest are covered), "+"-joined.
# intent: The platform scenarios are frozen (only deleting files there is allowed), so a step they
#   always skip (the Android stand never registers; the emulator camera app crashes before a video
#   note is recorded) cannot be fixed there. The feature counts as checked only when a shared schema
#   scenario covers it: the cover list (skip_covered.tsv of the judged tree, rows
#   "<platform> TAB <step> TAB <schema scenario>") names one and the app log shows that scenario ran
#   and did not fail. The rest of the app part does not decide this row: a failing headless run
#   already fails the run through its own HEADLESS row (required by default), and the ANDROID row
#   says only whether the skipped android feature was checked (22.12: a red headless suite made
#   every trunk run read android:skip-register_accounts although the register scenario passed).
#   Anything else stays a hole: nobody checked the feature. A skip is not a failure either, so the
#   run is YELLOW "not checked: <platform>:skip-<step>" (verdict3) - never red for it, never green.
# input: $1 platform, $2 skipped steps, $3 the headless gate log dir.
# END_SKIP_UNCOVERED
skip_uncovered() { # platform skips headless_dir
  local p="$1" s="$2" hd="$3" out="" st scn cov="${PB_SKIP_COVERED:-$WT/tool/push_build/skip_covered.tsv}"
  [ -n "$s" ] || return 0
  for st in ${s//+/ }; do
    scn="$(awk -F'\t' -v p="$p" -v s="$st" '$1==p && $2==s {print $3; exit}' "$cov" 2>/dev/null)"
    if [ -n "$scn" ] \
      && grep -qE ": schema scenario $scn\$" "$hd/app.log" 2>/dev/null \
      && ! grep -qF "schema scenario $scn [E]" "$hd/app.log" 2>/dev/null; then
      continue
    fi
    out="${out:+$out+}$st"
  done
  printf '%s' "$out"
}

# rc 0 when this (sha, branch) already has a verdict in the journal for the CURRENT platform set.
# A row whose platforms= field differs does not count, so switching platforms on or off gives a new
# run of the same commit. Old rows without the field are read as platforms=android (the only
# platform that was part of the verdict then). BASELINE rows (nothing built) match any set.
# A YELLOW row (something was not checked: a busy screen, a silent stand, an uncovered skip) does not
# count on its own: the sha runs again. The second YELLOW in a row on the same sha is final.
already_done() {
  [ -f "$JOURNAL" ] || return 1
  awk -F'\t' -v s="$1" -v b="$2" -v e="$(enabled_set)" '
    $2==s && $3==b {
      p = $10; sub(/^platforms=/, "", p); if (p == "") p = "android"
      if ($4 == "YELLOW") { if (p == e && ++y >= 2) f = 1; next }
      y = 0
      if ($4 == "FAIL" && index($7, "stand=down:") && p == e) { sd++; next }   # environment red: re-run, see STAND_RERUN
      if ($4 == "BASELINE" || p == e) f = 1
    }
    END {if (sd >= mx) f = 1; exit f?0:1}' mx="${PB_STAND_RERUN_MAX:-3}" "$JOURNAL"
}

# SUPERSEDE: a run of an old master commit gives up before a long step (device lock, linux node, guest) when
# master has moved on, so the dispatcher starts the newest commit. superseded <sha>: rc 0 and the tip on stdout
# when the canon master tip differs from sha, descends from it, and fewer than PB_SUPERSEDE_MAX (3) runs in a row
# were given up ($STATE/superseded-streak, reset when a run reaches its verdict). PB_SUPERSEDE=0 turns it off.
superseded() { # sha
  [ "${PB_SUPERSEDE:-1}" != 0 ] || return 1
  local sha="$1" tip n max="${PB_SUPERSEDE_MAX:-3}"
  tip="$(git -C "$CANON" rev-parse -q --verify "$WATCH_REF" 2>/dev/null)" || return 1
  [ -n "$tip" ] && [ -n "$sha" ] && [ "$tip" != "$sha" ] || return 1
  git -C "$CANON" merge-base --is-ancestor "$sha" "$tip" 2>/dev/null || return 1
  n="$(cat "$STATE/superseded-streak" 2>/dev/null)"; case "$n" in ''|*[!0-9]*) n=0 ;; esac
  case "$max" in ''|*[!0-9]*) max=3 ;; esac
  [ "$n" -lt "$max" ] || return 1
  printf '%s' "$tip"
}
# tree_pids <pid>...: the pids and every descendant of them (children found by parent pid, repeated to the
# bottom), one per line. kill_tree <pid>...: ends the whole process tree of those pids and WAITS until none of
# its processes is alive (TERM, then KILL after PB_KILL_GRACE seconds, up to PB_KILL_WAIT seconds in all);
# rc 1 when a process survived. A run's prepare, cores and Android build are grandchildren of the pipeline
# subshell (slot_run -> --phase-build -> prepare_tree.sh -> flutter -> dart), and they write the shared build
# tree: killing only the direct children left a `flutter gen-l10n` writing lib/l10n while the next run's prepare
# started (13:43 on 09.12, a truncated l10n_sk.dart). The next run touches the tree only after this returns 0.
# A process seen once stays in the list until it is dead: when its parent dies of the TERM, a survivor is
# reparented and a walk from the roots no longer finds it (23.12: a superseded run's scenario kept driving the
# phone for half an hour next to the new run's scenario).
tree_pids() {
  local seen=" " todo="$*" next p c
  while [ -n "$todo" ]; do
    next=""
    for p in $todo; do
      case "$seen" in *" $p "*) continue ;; esac
      seen="$seen$p "
      for c in $(pgrep -P "$p" 2>/dev/null); do next="$next $c"; done
    done
    todo="$next"
  done
  printf '%s\n' $seen
}
kill_tree() {
  local pids p sig=TERM t0=$SECONDS alive="" grace="${PB_KILL_GRACE:-10}" max="${PB_KILL_WAIT:-30}"
  while :; do
    pids="$(tree_pids "$@" $alive)"
    alive=""; for p in $pids; do kill -0 "$p" 2>/dev/null && alive="$alive $p"; done
    [ -n "$alive" ] || return 0
    [ $((SECONDS - t0)) -lt "$max" ] || return 1
    [ $((SECONDS - t0)) -lt "$grace" ] || sig=KILL
    for p in $alive; do kill -"$sig" "$p" 2>/dev/null; done
    sleep 0.1
  done
}
# A killed/timed-out Windows run can leave qemu-ga file handles open in the guest
# (host process died between guest-file-open and guest-file-close; per-process
# bookkeeping died with it). The lane is exclusive, so right after the stage tree
# is dead the leaked handles are the newest ids in the agent counter: drain a
# bounded window while no other Windows work runs. One id = one virsh call; the
# window is capped (PB_WIN_STALE_WINDOW, default 4096). Best-effort: a drain
# failure is logged and never masks the run's real outcome.
# START_WIN_WIPE_GUEST
# purpose: remove the guest's build\windows and .dart_tool\flutter_build under E:\bc-gb.
# intent: the PowerShell text sits in a quoted heredoc, so the shell expands nothing in it
#   (an inline default expanded $root under set -u and died before reaching the guest).
#   Runs from the tree root (tool/windows on sys.path); the exit code is the guest script's.
win_wipe_guest() {
  python3 - <<'PY'
import sys
sys.path.insert(0, 'tool/windows')
import guest_agent as G
rc, out = G.guest_ps(r"""$root='E:\bc-gb'
foreach ($rel in @('build\windows','.dart_tool\flutter_build')) {
  $d = Join-Path $root $rel
  if (Test-Path -LiteralPath $d) { Remove-Item -LiteralPath $d -Recurse -Force }
}""", 300)
print(out)
sys.exit(1 if rc else 0)
PY
}
# END_WIN_WIPE_GUEST

# START_WIN_RESET_APP_DATA
# purpose: give the Windows scenario an app that has never run: close the stand's barechat and
#   remove the whole application support folder of the user logged on in the guest.
# intent: the folder goes as one, no list of files in it: what the app keeps there belongs together
#   (25.12 the key file was deleted alone, the device store beside it stayed and every chat with an
#   assistant read "unavailable"), and a new file of the app must not need a change here. The profile
#   is asked from Windows (the guest's is not under C:\Users), and nothing is removed unless the path
#   ends in the company and product folders. Messages carry no path: the reason reaches the hub.
#   Quoted heredoc: the shell expands nothing in the PowerShell text. Exit 0 = the folder is gone.
win_reset_app_data() {
  python3 - <<'PY'
import sys
sys.path.insert(0, 'tool/windows')
import guest_agent as G
rc, out = G.guest_ps(r"""$ErrorActionPreference = 'Stop'
function Refuse($why) { Write-Output ('reset_app_data: ' + $why); exit 3 }
$app = @(Get-Process -Name barechat -ErrorAction SilentlyContinue |
  Where-Object { $_.Path -and $_.Path.StartsWith('E:\bc-gb\', [StringComparison]::OrdinalIgnoreCase) })
if ($app.Count) {
  $app | Stop-Process -Force -ErrorAction SilentlyContinue
  $app | Wait-Process -Timeout 30 -ErrorAction SilentlyContinue
  if (@($app | Where-Object { -not $_.HasExited }).Count) { Refuse 'the stand barechat did not exit' }
}
$sids = @(Get-CimInstance Win32_Process -Filter "Name='explorer.exe'" |
  ForEach-Object { (Invoke-CimMethod -InputObject $_ -MethodName GetOwnerSid).Sid } | Sort-Object -Unique)
if ($sids.Count -ne 1) { Refuse ('expected one logged-on user, found ' + $sids.Count) }
$prof = @(Get-CimInstance Win32_UserProfile | Where-Object { $_.SID -eq $sids[0] -and -not $_.Special })
if ($prof.Count -ne 1 -or -not $prof[0].LocalPath) { Refuse 'no profile path for the logged-on user' }
$dir = Join-Path $prof[0].LocalPath 'AppData\Roaming\Contributors to BareChat\BareChat'
if (-not $dir.EndsWith('\Contributors to BareChat\BareChat', [StringComparison]::OrdinalIgnoreCase)) {
  Refuse 'unexpected app data path, nothing removed'
}
if (Test-Path -LiteralPath $dir) { Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue }
if (Test-Path -LiteralPath $dir) { Refuse 'the app data folder is still there after removal' }
Write-Output 'reset_app_data: OK'""", 180)
print(out.strip())
sys.exit(1 if rc else 0)
PY
}
# END_WIN_RESET_APP_DATA

# START_WIN_BUNDLE_PRESENT
# purpose: tell whether the guest still holds a runnable bundle (barechat.exe and data\app.so
#   under E:\bc-gb\build\windows\x64\runner\Release); exit 0 = present.
# intent: $STATE/built.windows only records which commit was built last; the guest tree can lose
#   the bundle afterwards (a wipe by an older harness, a manual clean). 14.12 a tool/-only commit
#   reused a build whose exe was gone and failed login with "barechat.exe does not exist in the
#   guest". Reuse is decided on the guest's content, not on the marker alone. Quoted heredoc: the
#   shell expands nothing in the PowerShell text.
win_bundle_present() {
  python3 - <<'PY'
import sys
sys.path.insert(0, 'tool/windows')
import guest_agent as G
rc, out = G.guest_ps(r"""$r='E:\bc-gb\build\windows\x64\runner\Release'
$miss = @('barechat.exe','data\app.so') | Where-Object { -not (Test-Path -LiteralPath (Join-Path $r $_)) }
if ($miss) { Write-Output ('missing: ' + ($miss -join ', ')); exit 3 }
Write-Output 'present'""", 120)
print(out)
sys.exit(1 if rc else 0)
PY
}
# END_WIN_BUNDLE_PRESENT

# START_WIN_DISK_SWEEP_GUEST
# purpose: remove one-off throwaway tree copies on the guest E: drive that fill it.
# intent: only the stale-copy classes bc-guard-*, bc-p2-*, bc<digits> (e.g. bc245)
#   under E:\ are removed; ewdk, bc-guest, bc-gb and anything else are never
#   touched. Runs from the tree root (tool/windows on sys.path); the PowerShell
#   text sits in a quoted heredoc so the shell expands nothing in it.
#   Contract: the sweep is housekeeping, not a build result, so a copy the OS
#   will not let go is retried once after G.reclaim_stale_handles() (agent
#   handles leaked by a dead host process; the same reclaim guest_retention
#   uses) and what is still left is a SKIP, not a FAIL, while E: has at least
#   PB_WIN_SWEEP_MIN_FREE bytes free (default 1 GiB, the floor guest_retention
#   warns at): exit 2 and a "sweep-skipped" log line. It is a FAIL (exit 1,
#   "sweep-low") only when the free space is below that floor, i.e. when the
#   sweep could not make room, never because a locked file survived it
#   (measured 21.12: 4.1 GB free, build and scenario OK, verdict red on the
#   locked leftover alone). E: absent = nothing to sweep (exit 0, "sweep-skip"),
#   and so is a drive that vanished with leftovers still listed (exit 0): the
#   build then names the missing drive, the sweep does not mask it. Space is
#   never assumed: a summary that cannot be read at all is a FAIL.
#   Seam: PB_WIN_DISK_SWEEP_CMD (runs in the build tree) for tests; the
#   caller maps exit 2 to sweep=skipped and any other non-zero to sweep=FAIL.
win_disk_sweep_guest() {
  python3 - <<'PY'
import os, re, sys
sys.path.insert(0, 'tool/windows')
import guest_agent as G
ps = r'''$ErrorActionPreference = 'Continue'
$root = 'E:\'
$names = @()
if (Test-Path -LiteralPath $root) {
  $names = @(Get-ChildItem -LiteralPath $root -Directory -ErrorAction SilentlyContinue |
    Where-Object { $_.Name -match '^bc-guard-.*' -or $_.Name -match '^bc-p2-.*' -or $_.Name -match '^bc[0-9]+$' } |
    Select-Object -ExpandProperty Name)
} else {
  Write-Output 'sweep-skip: E: not present, nothing to sweep'
}
$removed = @(); $failed = @()
foreach ($n in $names) {
  $p = Join-Path $root $n
  try {
    Remove-Item -LiteralPath $p -Recurse -Force -ErrorAction Stop
    $removed += $n
  } catch {
    $failed += ($n + ': ' + (([string]$_.Exception.Message) -replace '\s+', ' '))
  }
}
$drv = Get-PSDrive E -ErrorAction SilentlyContinue
$free = if ($drv) { [int64]$drv.Free } else { -1 }
Write-Output ('sweep removed=' + ($removed -join ',') + ' failed=' + ($failed.Count) + ' free=' + $free)
foreach ($f in $failed) { Write-Output ('sweep-fail: ' + $f) }
'''

def run_once():
    rc, out = G.guest_ps(ps, 300)
    sys.stdout.write(out if out.endswith('\n') else out + '\n')
    return rc, out

def summary_of(out):
    for line in out.splitlines():
        if line.startswith('sweep removed='):
            return re.search(r'failed=(\d+) free=(-?\d+)', line)
    return None

rc, out = run_once()
m = summary_of(out)
if rc or not m:
    print('sweep-error: no sweep summary (guest_ps rc=%s)' % rc)
    sys.exit(1)
failed, free = int(m.group(1)), int(m.group(2))
if failed:
    try:
        closed = G.reclaim_stale_handles()
    except G.GuestError:
        closed = []
    if closed:
        print('RECLAIM disk_sweep: closed %d stale agent handles' % len(closed))
        rc, out = run_once()
        m = summary_of(out)
        if rc or not m:
            print('sweep-error: no sweep summary after reclaim (guest_ps rc=%s)' % rc)
            sys.exit(1)
        failed, free = int(m.group(1)), int(m.group(2))
if not failed:
    sys.exit(0)
if free < 0:
    sys.exit(0)
floor = int(os.environ.get('PB_WIN_SWEEP_MIN_FREE', '1073741824'))
if free >= floor:
    print('sweep-skipped: %d leftover(s), free=%d >= %d' % (failed, free, floor))
    sys.exit(2)
print('sweep-low: free=%d < %d with %d leftover(s)' % (free, floor, failed))
sys.exit(1)
PY
}
# END_WIN_DISK_SWEEP_GUEST

# START_WIN_SCREEN_ENSURE
# purpose: Bring the screen of the guest's user session to WIN_SCREEN_SIZE before the scenario and refuse
#   the step when it is not that size at WIN_SCREEN_DPI.
# intent: The scenario's click bounds were measured on a 1280x720 screen at 100 % scale; a guest that came
#   up from a reboot with another mode makes a healthy app look broken. The agent's session 0 has no
#   screen, so the script runs in the user session (guest_input.run_session1_text). The resolution can
#   be set from there; the scale cannot without a new logon, so a wrong DPI is only refused. Quoted
#   heredoc: the shell expands nothing in the Python/PowerShell text.
# input: runs in the build tree; BC_GUEST_DOMAIN. PB_WIN_SCREEN_CMD replaces it (test seam).
# output: rc 0 with "screen before=WxH set=<no|rc> now=WxH dpi=N"; rc 1 with one line "стенд: экран не тот: ...".
# sideEffects: [a user-session task in the guest; ChangeDisplaySettings when the size differs]
# tags: [io]
# END_WIN_SCREEN_ENSURE
win_screen_ensure() {
  PYTHONIOENCODING=utf-8 python3 - "$WIN_SCREEN_SIZE" "$WIN_SCREEN_DPI" <<'PY'
import sys
sys.path.insert(0, 'tool/windows')
import guest_input as I
size, dpi = sys.argv[1], sys.argv[2]
width, height = (int(v) for v in size.split('x'))
ps = r'''Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public static class Scr {
  [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)] public struct DEVMODE {
    [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string dmDeviceName;
    public ushort dmSpecVersion, dmDriverVersion, dmSize, dmDriverExtra; public uint dmFields;
    public int dmPositionX, dmPositionY; public uint dmDisplayOrientation, dmDisplayFixedOutput;
    public short dmColor, dmDuplex, dmYResolution, dmTTOption, dmCollate;
    [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string dmFormName;
    public ushort dmLogPixels; public uint dmBitsPerPel, dmPelsWidth, dmPelsHeight, dmDisplayFlags, dmDisplayFrequency;
    public uint dmICMMethod, dmICMIntent, dmMediaType, dmDitherType, dmReserved1, dmReserved2, dmPanningWidth, dmPanningHeight;
  }
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern bool EnumDisplaySettingsW(string d, int mode, ref DEVMODE dm);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int ChangeDisplaySettingsW(ref DEVMODE dm, int flags);
  [DllImport("user32.dll")] static extern int GetSystemMetrics(int i);
  [DllImport("user32.dll")] public static extern uint GetDpiForSystem();
  public static string Size() { return GetSystemMetrics(0) + "x" + GetSystemMetrics(1); }
  public static int Set(uint w, uint h) {
    var dm = new DEVMODE();
    dm.dmSize = (ushort)Marshal.SizeOf(typeof(DEVMODE));
    if (!EnumDisplaySettingsW(null, -1, ref dm)) return -100;
    dm.dmPelsWidth = w; dm.dmPelsHeight = h; dm.dmFields = 0x80000 | 0x100000;
    return ChangeDisplaySettingsW(ref dm, 0);
  }
}
"@
$before = [Scr]::Size()
$set = 'no'
if ($before -ne '@W@x@H@') { $set = [Scr]::Set(@W@, @H@); Start-Sleep -Seconds 2 }
'screen before=' + $before + ' set=' + $set + ' now=' + [Scr]::Size() + ' dpi=' + [Scr]::GetDpiForSystem()'''
try:
    _, report = I.run_session1_text(ps.replace('@W@', str(width)).replace('@H@', str(height)))
except Exception as exc:
    print('стенд: экран не тот: не прочитан: %s' % ' '.join(str(exc).split())[:300])
    sys.exit(1)
line = next((ln.strip() for ln in report.splitlines() if ln.startswith('screen ')), '')
got = dict(part.split('=', 1) for part in line.split()[1:] if '=' in part)
if got.get('now') != size or got.get('dpi') != dpi:
    if not got:
        print(report[-2000:])   # no screen line at all: keep what the guest said instead
    print('стенд: экран не тот: %s dpi %s (нужно %s dpi %s), set=%s'
          % (got.get('now', '?'), got.get('dpi', '?'), size, dpi, got.get('set', '?')))
    sys.exit(1)
print(line)
PY
}

win_reclaim_stale() { # [logfile]
  [ "${PB_WINDOWS:-0}" = 1 ] || return 0
  local log="${1:-}" w rc=0 out
  w="${PB_WIN_STALE_WINDOW:-4096}"
  if [ -n "${PB_WIN_RECLAIM_CMD:-}" ]; then
    out=$($PB_WIN_RECLAIM_CMD "$w" 2>&1); rc=$?
  else
    [ -n "${BC_GUEST_DOMAIN:-}" ] || return 0
    out=$(cd "$WT" && timeout "${PB_WIN_RECLAIM_TIMEOUT:-300}" python3 - "$w" <<'PY'
import sys
sys.path.insert(0, 'tool/windows')
import guest_agent as G
closed = G.reclaim_stale_handles(window=int(sys.argv[1]))
print('closed=%s' % len(closed))
PY
    ); rc=$?
  fi
  if [ -n "$log" ]; then
    printf 'win_reclaim_stale window=%s rc=%s %s\n' "$w" "$rc" "$(printf '%s' "$out" | tr '\n' ' ' | cutc 200)" >> "$log"
  fi
  [ "$rc" = 0 ] || say "windows: stale-handle reclaim rc=$rc window=$w $(printf '%s' "$out" | tr '\n' ' ' | cutc 120)"
  return 0
}
# supersede_stage <platform> [logfile]: at a check point of a stage. rc 0 = give up: the stage line goes to the
# log (stdout when none), $RUN_DIR/superseded gets the tip, and the caller returns 76.
supersede_stage() {
  local tip
  tip="$(superseded "$RUN_SHA")" || return 1
  if [ -n "${2:-}" ]; then echo "STAGE $1 SUPERSEDED by ${tip:0:12}" >> "$2"; else echo "STAGE $1 SUPERSEDED by ${tip:0:12}"; fi
  printf '%s\n' "$tip" > "$RUN_DIR/superseded"
  return 0
}

# Number of FAIL rows of (sha $1, branch $2) for the current platform set whose note says the stand was down.
stand_down_rows() {
  [ -f "$JOURNAL" ] || { echo 0; return 0; }
  awk -F'\t' -v s="$1" -v b="$2" -v e="$(enabled_set)" '
    $2==s && $3==b && $4=="FAIL" && index($7, "stand=down:") {
      p = $10; sub(/^platforms=/, "", p); if (p == "") p = "android"
      if (p == e) n++
    }
    END {print n + 0}' "$JOURNAL"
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

# rc 0 when the filesystem holding DF_DIR has room for a new build; prints the reason otherwise.
disk_ok() {
  local free
  if [ -n "${PB_DF_OVERRIDE_KB:-}" ]; then
    free="$PB_DF_OVERRIDE_KB"
  else
    free="$(df -Pk "$DF_DIR" | awk 'NR==2 {print $4}')"
  fi
  case "$free" in ''|*[!0-9]*) echo "df could not measure free space on ${DF_DIR}"; return 1;; esac
  if [ "$free" -lt "$MIN_DISK_KB" ]; then echo "free ${free}kB < ${MIN_DISK_KB}kB"; return 1; fi
  return 0
}

# The journal line of the disk stop (the one deferral that writes one: a build that never
# started leaves no run directory, so the line is the only trace between ticks).
disk_stop_note() { # $1 = branch, $2 = reason
  printf '%s\tdisk-stop\t%s\t%s\n' "$(now)" "$1" "$2" | jappend 2>/dev/null || :
}

# START_BT_CLEAN
# purpose: Keep the build tree under BT_CEILING_KB without throwing away what the builds use.
# intent: The tree grows in the cargo target dirs (23.12: 15.8 of 22.4 GB, superseded hashes of the core
#   and test binaries, 0.3-1 GB each), while removing build/ (5 GB) cost a full Flutter rebuild every time.
#   So the longest unused files of native/*/target go first, only until the tree fits: deps/,
#   incremental/ and the top-level copies, never build/ (a build script's OUT_DIR is not rechecked by
#   cargo) or .fingerprint/. Last use is the later of atime and mtime; a file and its hard links are one
#   entry. A missing output makes cargo rebuild that unit. build/ is removed only when that is not enough.
# input: $1 branch (named in the journal line).
# sideEffects: removes files; one bt-clean journal line per kind of removal.
bt_evict() { # need_kB -> prints the kB freed
  find "$WT"/native/*/target -type f ! -path '*/build/*' ! -path '*/.fingerprint/*' ! -name CACHEDIR.TAG \
      -printf '%i\t%A@\t%T@\t%k\t%n\t%p\n' 2>/dev/null \
    | awk -F'\t' '{u=($2+0>$3+0)?$2+0:$3+0; if(!($1 in kb)){kb[$1]=$4; links[$1]=$5} if(u>last[$1])last[$1]=u; seen[$1]++; paths[$1]=paths[$1] "\t" $6}
        END{for(i in kb) if(seen[i]>=links[i]) printf "%.0f\t%d%s\n", last[i], kb[i], paths[i]}' \
    | sort -n \
    | { local freed=0 last kb paths
        while [ "$freed" -lt "$1" ] && IFS=$'\t' read -r last kb paths; do
          ( IFS=$'\t'; set -f; rm -f -- $paths ) && freed=$((freed + kb))
        done
        cat >/dev/null; echo "$freed"; }
}
bt_clean() { # $1 = branch (named in the journal line)
  local bt freed
  [ -d "$WT" ] || return 0
  bt="$(du -sk "$WT" 2>/dev/null | cut -f1)"; bt="${bt:-0}"
  [ "$bt" -gt "$BT_CEILING_KB" ] || return 0
  freed="$(bt_evict $((bt - BT_CEILING_KB)))"; freed="${freed:-0}"
  if [ "$freed" -gt 0 ]; then
    printf '%s\tbt-clean\t%s\t%s\n' "$(now)" "$WT" \
      "cargo target: ${freed}kB of the longest unused removed: tree ${bt}kB > ceiling ${BT_CEILING_KB}kB" | jappend 2>/dev/null || :
  fi
  [ $((bt - freed)) -gt "$BT_CEILING_KB" ] && [ -d "$WT/build" ] || return 0
  rm -rf "$WT/build" || return 0
  printf '%s\tbt-clean\t%s\t%s\n' "$(now)" "$WT" \
    "build/ removed: tree $((bt - freed))kB > ceiling ${BT_CEILING_KB}kB" | jappend 2>/dev/null || :
}
# END_BT_CLEAN

# START_PRUNE_SAID
# purpose: Log what rm actually did: "removed" only when the directory is gone. A directory that
#   outlives rm -rf (a FUSE mount left inside it by a killed run) is logged as "PRUNE failed" with
#   the first mount point under it, never as removed: the false "removed" repeated every tick for
#   days and hid that the disk was not freed.
# input: $1 path, $2 name, $3 the "removed" line.
# sideEffects: one tick.log line.
prune_said() {
  local mnt real
  if [ ! -e "$1" ]; then say "$3"; return 0; fi
  real="$(readlink -f -- "$1" 2>/dev/null)"; real="${real:-$1}"
  mnt="$(awk -v p="$real/" 'index($2, p) == 1 { print $2; exit }' /proc/self/mounts 2>/dev/null)"
  say "PRUNE failed $2: still present after rm${mnt:+ (mount inside: $mnt)}"
}
# END_PRUNE_SAID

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
    else rm -rf -- "$rp" 2>/dev/null; prune_said "$rp" "$name" "PRUNE removed $name ($sz): task/* branches are not built"; fi
  done
  # run-<sha12> directories: the newest PB_RUN_KEEP stay; one with a running marker or the published
  # one is never removed. Never touched here: build-base, slot-*/ (upper/work of a mounted slot) and the
  # slot trees; they are not named run-*.
  local keep="${PB_RUN_KEEP:-6}" kept=0 pub rd rn
  case "$keep" in ''|*[!0-9]*) keep=6 ;; esac
  pub="$(cat "$STATE/$WATCH_BASE/SHA" 2>/dev/null)"
  for rd in $(ls -dt "$STATE"/run-* 2>/dev/null); do
    [ -d "$rd" ] && [ ! -L "$rd" ] || continue
    rn="${rd##*/}"; case "$rn" in run-????????????) ;; *) continue ;; esac
    if compgen -G "$STATE/running/${rn#run-}*" > /dev/null || [ "${pub:0:12}" = "${rn#run-}" ] || [ "$kept" -lt "$keep" ]; then
      kept=$((kept + 1)); continue
    fi
    if [ "$dry" = 1 ]; then printf 'would remove %s\t%s\n' "$rd" "$(du -sh -- "$rd" 2>/dev/null | cut -f1)"
    else rm -rf -- "$rd" 2>/dev/null; prune_said "$rd" "$rn" "PRUNE removed $rn: older than the newest $keep runs"; fi
  done
}

# START_FAIL_SCN_PIN
# purpose: Keep the scenario evidence of a failed run past the next verdict of the same branch:
#   the replacement rm -rf of the branch directory must not delete what the failure needs.
# intent: While a master run's Windows line (or the Android row) is FAIL, the run directories of
#   that platform's scenario — <branch dir>/windows/scn/* and <branch dir>/scn/run-* — are pinned
#   into $STATE/pinned-scn.txt ("<platform> <label>", one run per line, newest last, at most
#   PB_SCN_PIN_MAX per platform, default 5). The next replacement of that branch directory moves
#   the pinned directories to $STATE/pinned-runs/<platform>-<label> before removing it, so the
#   tables, logs and frames of the FAIL survive it while the failure continues. The platform's
#   first OK lifts its pins: the pending lines are cleared and its saved runs are marked lifted
#   (.lifted, epoch) and kept for PB_SCN_PIN_GRACE_H hours (72) so an intermittent failure's
#   evidence outlives the next green; the cap counts pins plus lifted runs and evicts lifted
#   runs first, so the state cannot grow without bound. A FAIL's verdict line carries
#   evidence=pinned-runs/<platform>-<label>. The Linux tables are not pinned
#   here: only the local end of spare_node.sh pull keeps them (the PULL_DIR keep-5 and
#   pinned-runs.txt); the spare node's own wl-runs has no rotation or pin.
# context: Touches only $STATE/pinned-scn.txt, $STATE/pinned-runs and $STATE/tick.log, and writes
#   one scn-pin-save line per saved run to the journal (the move leaves the path the verdict
#   named; the journal line is where the reader finds the new one). A label
#   that is not [A-Za-z0-9-]+ is refused; a missing pin file or directory is not an error.
# END_FAIL_SCN_PIN
SCN_PIN_MAX="${PB_SCN_PIN_MAX:-5}"
case "$SCN_PIN_MAX" in ''|*[!0-9]*|0) SCN_PIN_MAX=5 ;; esac
scn_pin_labels() { # file — print the "<platform> <label>" lines of a pin file, odd ones dropped
  local plat label
  [ -f "$1" ] || return 0
  while read -r plat label; do
    [ -n "$label" ] || continue
    case "$plat" in android|windows) ;; *) continue ;; esac
    case "$label" in *[!A-Za-z0-9-]*) say "PIN scn $plat $label: refused (a label is [A-Za-z0-9-]+)"; continue ;; esac
    printf '%s %s\n' "$plat" "$label"
  done < "$1"
}
scn_pin_src() { # dir plat — the directory a platform's scenario writes its run directories into
  case "$2" in
    android) printf '%s/scn' "$1" ;;
    windows) printf '%s/windows/scn' "$1" ;;
    *) return 1 ;;
  esac
}
scn_pin_add() { # dir plat sha — pin the run directories of a failing platform
  local dir="$1" plat="$2" sha="$3" out="$STATE/pinned-scn.txt" src f label n drop last="" L lifted ex upper
  src="$(scn_pin_src "$dir" "$plat")" || return 0
  for f in "$src"/*; do
    [ -d "$f" ] || continue
    label="${f##*/}"
    case "$label" in *[!A-Za-z0-9-]*) continue ;; esac
    mkdir -p "$STATE/pinned-runs"; touch "$out"
    grep -qxF -- "$plat $label" "$out" || printf '%s %s\n' "$plat" "$label" >> "$out"
    say "PIN scn $plat $label (FAIL ${sha:0:12}); survives the next verdict in pinned-runs"
    last="$label"
  done
  # the verdict line of the platform names where the evidence survives (the pinned-runs copy)
  if [ -n "$last" ]; then
    upper=ANDROID; [ "$plat" != windows ] || upper=WINDOWS
    [ "$plat" != windows ] || sed -i "s#\$# evidence=pinned-runs/$plat-$last#" "$dir/windows.line" 2>/dev/null || :
    sed -i "/^$upper FAIL/s#\$# evidence=pinned-runs/$plat-$last#" "$dir/verdict3" 2>/dev/null || :
  fi
  [ -f "$out" ] || return 0
  n="$(grep -c "^$plat " "$out")"
  # the cap bounds pins plus lifted runs; lifted runs (oldest lift first) go before any pinned one
  L=0; lifted=""
  for f in "$STATE/pinned-runs"/"$plat"-*; do
    [ -f "$f/.lifted" ] || continue
    lifted="$lifted$(cat "$f/.lifted" 2>/dev/null || echo 0) $f
"
    L=$((L + 1))
  done
  ex=$((n + L - SCN_PIN_MAX))
  if [ "$ex" -gt 0 ] && [ "$L" -gt 0 ]; then
    [ "$ex" -le "$L" ] || ex="$L"
    printf '%s' "$lifted" | sort -n | head -n "$ex" | while read -r _ f; do
      rm -rf -- "$f"; say "PIN scn $plat ${f##*/}: cap $SCN_PIN_MAX reached, lifted run removed"
    done
  fi
  [ "$n" -le "$SCN_PIN_MAX" ] || {
    drop="$(grep "^$plat " "$out" | head -n $((n - SCN_PIN_MAX)))"
    printf '%s\n' "$drop" | while read -r plat label; do
      rm -rf -- "$STATE/pinned-runs/$plat-$label"
      say "PIN scn $plat $label: cap $SCN_PIN_MAX reached, unpinned"
    done
    awk -v drop="$drop" 'BEGIN { m = split(drop, D, "\n"); for (i = 1; i <= m; i++) S[D[i]] = 1 } !($0 in S)' "$out" > "$out.next" && mv -T "$out.next" "$out"
  }
}
SCN_PIN_GRACE_H="${PB_SCN_PIN_GRACE_H:-72}"
case "$SCN_PIN_GRACE_H" in ''|*[!0-9]*) SCN_PIN_GRACE_H=72 ;; esac
scn_pin_gc() { # remove lifted saved runs whose lift is older than the grace period
  local f t now_s
  now_s="$(date +%s)"
  for f in "$STATE/pinned-runs"/*; do
    [ -f "$f/.lifted" ] || continue
    t="$(cat "$f/.lifted" 2>/dev/null)"
    case "$t" in ''|*[!0-9]*) continue ;; esac
    [ $((now_s - t)) -gt $((SCN_PIN_GRACE_H * 3600)) ] || continue
    rm -rf -- "$f" && say "PIN scn ${f##*/}: lifted more than ${SCN_PIN_GRACE_H}h ago, removed"
  done
  return 0
}
scn_pin_lift() { # plat sha — the platform's first OK lifts its pins; saved runs are marked, removed after the grace
  local plat="$1" sha="$2" out="$STATE/pinned-scn.txt" f n marked=0
  if [ -d "$STATE/pinned-runs" ]; then
    for f in "$STATE/pinned-runs"/"$plat"-*; do
      [ -d "$f" ] || continue
      [ -e "$f/.lifted" ] || { date +%s > "$f/.lifted" && marked=$((marked + 1)); }
    done
  fi
  if [ -f "$out" ]; then
    n="$(grep -c "^$plat " "$out")"
    if [ "$n" -gt 0 ]; then
      grep -v "^$plat " "$out" > "$out.lift"; mv -T "$out.lift" "$out"
      say "PIN scn: $plat OK ${sha:0:12}, $n pending pin(s) lifted"
    fi
  fi
  [ "$marked" -gt 0 ] && say "PIN scn: $plat OK ${sha:0:12}, $marked saved run(s) marked lifted (removed after ${SCN_PIN_GRACE_H}h)"
  return 0
}
scn_pin_step() { # dir br sha av — pin the FAIL evidence of a platform row, lift the pins at its first OK
  local dir="$1" br="$2" sha="$3" av="$4" w
  [ "$br" = "$WATCH_BASE" ] || return 0
  scn_pin_gc
  w="$(cat "$dir/windows.line" 2>/dev/null)"
  case "$w" in
    WINDOWS\ FAIL*) scn_pin_add "$dir" windows "$sha" ;;
    WINDOWS\ OK*) scn_pin_lift windows "$sha" ;;
  esac
  case "$av" in
    FAIL) scn_pin_add "$dir" android "$sha" ;;
    OK) scn_pin_lift android "$sha" ;;
  esac
  return 0
}
save_pinned_scn() { # dir — move pinned run directories out of the dir before its replacement
  local dir="$1" src plat label
  scn_pin_labels "$STATE/pinned-scn.txt" | while read -r plat label; do
    src="$(scn_pin_src "$dir" "$plat")" || continue
    [ -d "$src/$label" ] || continue
    mkdir -p "$STATE/pinned-runs"
    mv -T -- "$src/$label" "$STATE/pinned-runs/$plat-$label" \
      && { say "PIN scn $plat $label: saved as pinned-runs/$plat-$label"
           printf '%s\tscn-pin-save\t%s\t%s\n' "$(now)" "$plat-$label" "$STATE/pinned-runs/$plat-$label" | jappend 2>/dev/null || :; }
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
  if slots_busy; then say "keep-one: skip, a build slot is busy"; return 0; fi
  echo 0 > "$STATE/keep_one_skips"
  tool="${PB_KEEP_ONE_TOOL:-${PB_SRC_DIR:-}/../workdir_cleanup/keep_one.py}"
  out="$(python3 "$tool" --root "$PB_KEEP_ONE_ROOT" --roles "$PB_KEEP_ONE_ROLES" --state "$STATE" --live-from "$CANON" --apply 2>&1)"; rc=$?
  say "keep-one: output follows"
  printf '%s\n' "$out" >> "$STATE/tick.log"
  [ "$rc" = 0 ] || say "keep-one: tool rc=$rc"
  return 0
}

# After an OK verdict of (sha, branch). Everything is off until its variable is set.
#   PB_DELETE_MERGED=1: a task/* branch of the canon is deleted only when ALL hold: it holds no
#     change master lacks (its tip is an ancestor of the canon master, or every commit of it is in
#     master as the same patch by `git cherry`: a branch the head carried onto a new master, or
#     whose master was rewritten, is merged too; 12.12 five such stayed for ever) and no worktree
#     of the canon has it checked out (the canon's own checkout, the
#     build tree and every other worktree are never touched, only the ref goes; no worktree
#     directory is ever removed). Anything else is kept, with the reason in the dry run.
#     The decision for all branches is taken first on one snapshot of the refs (branch_snapshot,
#     branch_plan), deletions come after; each is logged as "BRANCH delete <name> <full sha>"
#     before it happens and the deletion is `git update-ref -d` guarded by that sha, so a branch
#     that moved meanwhile is not deleted; a failure is logged once and not retried. At most
#     PB_DELETE_LIMIT (default 50) per tick, the rest waits for the next one. Once per tick.
#     Without the flag only "would delete" is logged.
#   PB_BUNDLES_ROOT: keep_one.py bundles mode --apply with PB_BUNDLES_JOURNAL (default the
#     journal of this state directory) and PB_BUNDLES_PROTECT.
branch_rule() { # branch sha ; prints the reason; rc 0 = the branch may be deleted, 1 = keep
  local br="$1" sha="$2"
  if grep -qxF -- "refs/heads/$br" <<< "$BR_CHECKED"; then
    echo "checked out in a worktree"; return 1
  fi
  if git -C "$CANON" merge-base --is-ancestor "$sha" "$BR_MASTER" 2>/dev/null; then
    echo "tip ${sha:0:12} is in master"; return 0
  fi
  local ch
  ch="$(git -C "$CANON" cherry "$BR_MASTER" "$sha" 2>/dev/null)" || { echo "not in master"; return 1; }
  if [ -n "$ch" ] && ! grep -q '^+' <<< "$ch"; then
    # an empty commit has the empty patch, which `git cherry` matches to any empty commit of
    # master: it is not proof the branch's work is there, so such a branch is kept
    local c
    for c in $(awk '{print $2}' <<< "$ch"); do
      if git -C "$CANON" diff-tree --quiet --root -r "$c" -- >/dev/null 2>&1; then
        echo "not in master (empty commit ${c:0:12} matches no patch)"; return 1
      fi
    done
    echo "every commit of ${sha:0:12} is in master as the same patch ($(grep -c . <<< "$ch") carried over)"; return 0
  fi
  echo "not in master"; return 1
}

branch_snapshot() { # one snapshot of master, the task/* refs and the checked-out branches for a whole decision
  BR_MASTER="$(git -C "$CANON" rev-parse -q --verify "$WATCH_REF" 2>/dev/null)" || return 1
  BR_SNAP="$(git -C "$CANON" for-each-ref --format='%(objectname) %(refname)' 'refs/heads/task/*')"
  BR_CHECKED="$(git -C "$CANON" worktree list --porcelain 2>/dev/null | awk '$1=="branch" {print $2}')"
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
    out="$(git -C "$CANON" update-ref -d "refs/heads/$br" "$s" 2>&1)" || {
      printf '%s %s\n' "$br" "$s" >> "$STATE/branch-rejected"
      say "BRANCH delete of $br rejected: $(printf '%s' "$out" | tr '\n' ' ' | cutc 300)"; }
  done <<< "$plan"
}

after_ok() { # sha branch
  local sha="$1" br="$2" tool out
  tool="${PB_CLEANUP_TOOL:-${PB_SRC_DIR:-}/../workdir_cleanup/keep_one.py}"
  # branches_step is housekeeping: once per dispatcher (tick), not per run
  if [ -n "${PB_BUNDLES_ROOT:-}" ]; then
    out="$(KEEP_ONE_PROTECT="${PB_BUNDLES_PROTECT:-}" flock "$STATE/bundles.lock" python3 "$tool" --bundles-root "$PB_BUNDLES_ROOT" --journal "${PB_BUNDLES_JOURNAL:-$JOURNAL}" --master-repo "${PB_BUNDLES_REPO:-$CANON}" --apply 2>&1)"
    say "BUNDLES: output follows"; printf '%s\n' "$out" >> "$STATE/tick.log"
  fi
  return 0
}

# ---- lanes: one device = one run at a time -------------------------------------------------------
# START_POLL_NAP
# purpose: One wait step of a polling loop: 10 ms first, then twice as long each time, up to <max ms>.
# intent: A fixed interval makes a wait that ends at once cost the whole interval (a run over stubs
#   spent 1.8 of its 1.9 s asleep); a long wait still ends up polling at <max ms>.
# context: The caller keeps the current step in its own `local nap_ms=0` (bash scopes it
#   dynamically) and sets it back to 0 when the thing it waits for changes. fd 9 is the dispatcher
#   lock and is not passed to sleep.
# END_POLL_NAP
poll_nap() { # max_ms
  local s
  nap_ms=$(( ${nap_ms:-0} ? nap_ms * 2 : 10 ))
  [ "$nap_ms" -le "$1" ] || nap_ms=$1
  printf -v s '%d.%03d' $((nap_ms / 1000)) $((nap_ms % 1000))
  sleep "$s" 9>&-
}

# lane_acquire <lane> <lockfile> <maxwait> [what]: take an exclusive flock on <lockfile> for the calling
# shell. maxwait: empty = wait for ever, 0 = do not wait, N = at most N seconds. The lock is held by a
# helper process that ends when the calling shell ends (or on lane_release), so no child of a stage
# can keep it. Sets LANE_WAITED (seconds spent waiting); rc 1 when the lock was not obtained.
# The wait is spent BEFORE the stage's own `timeout` starts, so it never counts against it.
lane_acquire() {
  local lane="$1" lf="$2" mw="${3:-}" what="${4:-}" t0=$SECONDS ready fl=() nap_ms=0 owner=$BASHPID   # owner: before the fork, a background command expands $BASHPID in the child
  case "$mw" in "") ;; 0) fl=(-n) ;; *) fl=(-w "$mw") ;; esac
  ready="$STATE/.lane-ready.$BASHPID.$RANDOM"; rm -f "$ready" "$ready.f"; mkfifo "$ready.f"
  # The holder is one bash that opens the lock file itself and flocks its own fd (flock(1) with a command
  # forks, so killing "flock" would leave the command holding the lock). While it waits it uses only
  # builtins (read -t on a fifo it opened): a `sleep` child would inherit the lock for its sleep time.
  bash -c 'exec 8>> "$0"; flock $5 8 || exit 1; if [ -n "$3" ]; then printf "%s %s\n" "$2" "$3" > "$0"; fi; exec 7<> "$4"; : > "$1"; while kill -0 "$2" 2>/dev/null; do read -t 0.2 -u 7 _; done' \
    "$lf" "$ready" "$owner" "$what" "$ready.f" "${fl[*]}" 9>&- > /dev/null 2>&1 &
  LANE_PID[$lane]=$!
  while [ ! -e "$ready" ]; do
    if ! kill -0 "${LANE_PID[$lane]}" 2>/dev/null; then
      [ -e "$ready" ] && break
      wait "${LANE_PID[$lane]}" 2>/dev/null; unset 'LANE_PID[$lane]'; rm -f "$ready.f"; return 1
    fi
    poll_nap 200
  done
  rm -f "$ready" "$ready.f"; LANE_WAITED=$((SECONDS - t0)); return 0
}
lane_release() { # lane
  [ -z "${LANE_PID[$1]:-}" ] || { kill "${LANE_PID[$1]}" 2>/dev/null; wait "${LANE_PID[$1]}" 2>/dev/null; unset 'LANE_PID[$1]'; }
  return 0
}

# ---- build slots ---------------------------------------------------------------------------------
# Slot 1 = $WT1 (plain tree). Slot k>=2 = fuse-overlayfs mount at "$WT1-k": lowerdir $BASE, upperdir
# $STATE/slot-k/upper, workdir $STATE/slot-k/work. $STATE/slot-k/mounted marks a mount of ours.
overlay_ready() { # prints the reason and returns 1 when overlay slots cannot be used now
  command -v fuse-overlayfs > /dev/null 2>&1 || { echo "fuse-overlayfs is not installed"; return 1; }
  command -v fusermount3 > /dev/null 2>&1 || { echo "fusermount3 is not installed"; return 1; }
  [ -f "$BASE/.base-ready" ] || { echo "build-base does not exist yet (refreshed after a slot-1 build)"; return 1; }
  # an older base carries gradle/cmake output dirs (CMakeCache of slot 1's path: "CMakeCache.txt directory ...
  # is different"): no mount on it, ask for a refresh, which runs once no overlay is mounted
  [ "$(cat "$BASE/.base-format" 2>/dev/null)" = "$BASE_FORMAT" ] || { : > "$STATE/base-refresh-wanted"; echo "build-base predates format $BASE_FORMAT (inherited build outputs), refreshed after the next slot-1 build"; return 1; }
  # build/ of the base must be empty (a base refreshed before build/rust_builder/ stopped being inherited still has it,
  # and a slot on it shipped APKs without libbarechat_core.so): no mount on it, ask for a refresh
  [ -z "$(ls -A "$BASE/build" 2>/dev/null)" ] || { : > "$STATE/base-refresh-wanted"; echo "build-base carries build/ outputs, refreshed after the next slot-1 build"; return 1; }
  # a refresh holds base-refresh.lock exclusively; a mount holds it shared while it registers itself
  ( flock -n -s 8 ) 8> "$STATE/base-refresh.lock" 2>/dev/null || { echo "build-base is being refreshed"; return 1; }
  return 0
}
overlay_is_mounted() { [ -e "$STATE/slot-$1/mounted" ] || mountpoint -q "$WT1-$1" 2>/dev/null; }
any_overlay_mounted() { # a slot k>=2 is (or may be) mounted: lowerdir must not change
  local sd k
  for sd in "$STATE"/slot-[0-9]*/; do
    [ -d "$sd" ] || continue; k="${sd%/}"; k="${k##*slot-}"
    [ "$k" -ge 2 ] 2>/dev/null || continue
    overlay_is_mounted "$k" && return 0
  done
  return 1
}
slots_busy() { # a run holds a slot, or an overlay is mounted
  local k
  for k in $(seq 1 "$SLOTS"); do
    [ -e "$STATE/slot-$k.lock" ] && { flock -n "$STATE/slot-$k.lock" true 2>/dev/null || return 0; }
  done
  any_overlay_mounted
}
# Git in an overlay slot: base has no .git. Chosen: a minimal git dir per slot ($STATE/slot-k/git: HEAD,
# refs/, objects/info/alternates -> the canon's objects) plus a .git file in the mount (lands in the
# upper layer), so the slot has its own HEAD and index; slot 1's worktree and the canon are never touched. The index is
# seeded from build-base's commit (read-tree + update-index --refresh, reads only) so the later
# `checkout -f <sha>` rewrites only the files that differ instead of every tracked file.
overlay_mount() { # k ; rc 1 with OVL_WHY on failure
  local k="$1" mnt="$WT1-$1" sd="$STATE/slot-$1" out gd bsha
  OVL_WHY=""
  mkdir -p "$sd/upper" "$sd/work" "$mnt" || { OVL_WHY="cannot create $sd or $mnt"; return 1; }
  printf '%s\n' "$BASHPID" > "$sd/mounted"
  out="$(fuse-overlayfs -o "lowerdir=$BASE,upperdir=$sd/upper,workdir=$sd/work" "$mnt" 8>&- 2>&1)" \
    || { OVL_WHY="mount failed: $(printf '%s' "$out" | tr '\n\t' '  ' | cutc 160)"; return 1; }
  bsha="$(cat "$BASE/.base-sha" 2>/dev/null)"
  # the slot's own minimal git dir in its state dir: objects borrowed from the canon (alternates), so
  # nothing is written into the canon's git dir and the whole of it goes with the slot's directory
  gd="$sd/git"
  mkdir -p "$gd/objects/info" "$gd/refs" && printf '%s/objects\n' "$CANON_GIT" > "$gd/objects/info/alternates" \
    && printf '%s\n' "$bsha" > "$gd/HEAD" && printf 'gitdir: %s\n' "$gd" > "$mnt/.git" \
    || { OVL_WHY="cannot create the slot's git dir $gd"; return 1; }
  git -C "$mnt" read-tree "$bsha" 2>/dev/null && { git -C "$mnt" update-index -q --refresh 2>/dev/null || :; } \
    || say "slot $k: index not seeded from ${bsha:0:12}; checkout will rewrite tracked files"
  return 0
}
overlay_unmount() { # k ; idempotent: unmount, remove upper+work, the registration and the mount point
  local k="$1" mnt="$WT1-$1" sd="$STATE/slot-$1"
  if [ -e "$sd/mounted" ] || mountpoint -q "$mnt" 2>/dev/null; then
    fusermount3 -u "$mnt" > /dev/null 2>&1 || fusermount3 -u -z "$mnt" > /dev/null 2>&1 || :
    if mountpoint -q "$mnt" 2>/dev/null; then say "slot $k: unmount of $mnt failed, upper kept"; return 0; fi
  fi
  rm -rf -- "$sd/upper" "$sd/work" "$sd/mounted" "$sd/git"
  rmdir "$sd" "$mnt" 2> /dev/null || :
  return 0
}
# the run's own shell takes its slot: rc 3 = unavailable (reason in tick.log), nothing left mounted
slot_enter() { # k
  local k="$1" why
  SLOT_NUM="$k"
  if [ "$k" -ge 2 ]; then
    why="$(overlay_ready)" || { say "slot $k unavailable: $why"; return 3; }
  fi
  lane_acquire "slot-$k" "$STATE/slot-$k.lock" 0 "push_build slot $k" || { say "slot $k unavailable: lock held by another process"; return 3; }
  if [ "$k" -ge 2 ]; then
    # shared base-refresh lock until the mount is registered ("mounted" file): a refresh takes it
    # exclusively before it looks for mounts, so lowerdir cannot change under a mount that is starting
    exec 8> "$STATE/base-refresh.lock"; flock -s 8
    if ! why="$(overlay_ready)"; then
      exec 8>&-; say "slot $k unavailable: $why"; lane_release "slot-$k"; return 3
    fi
    if ! overlay_mount "$k"; then
      exec 8>&-; say "slot $k unavailable: $OVL_WHY"; overlay_unmount "$k"; lane_release "slot-$k"; return 3
    fi
    exec 8>&-
    WT="$WT1-$k"
  else
    WT="$WT1"
  fi
  export PB_BUILD_TREE="$WT" PB_SLOT_NUM="$k"
  return 0
}
slot_leave() { # k
  [ "$1" -lt 2 ] || overlay_unmount "$1"
  lane_release "slot-$1"
}
# one run in its own background shell: marker, slot, process, release (trap, also on failure or kill)
run_child() { # sha branch slot [mode]
  CH_SHA="$1"; CH_SLOT="$3"
  trap 'exit 143' TERM INT HUP
  trap 'slot_leave "$CH_SLOT"; rm -f "$STATE/running/$CH_SHA"' EXIT
  printf '%s\n' "$BASHPID" > "$STATE/running/$1"
  [ -z "${4:-}" ] || set_mode "$4"
  slot_enter "$3" || exit 3
  process "$1" "$2"
  if [ "$3" = 1 ] && [ "$(cat "$STATE/built.android" 2>/dev/null)" = "$1" ]; then
    : > "$STATE/base-refresh-wanted"
    # slot 1's tree is quiescent now (this run is its only user) and the slot is still ours: refresh here,
    # not only when the dispatcher goes idle (it never does while tips keep arriving)
    base_refresh_step " in slot-1 run"
  fi
  return 0
}
pick_slot() { # sets FREE_SLOT (lowest usable free slot) or ""
  local k why
  FREE_SLOT=""
  for k in $(seq 1 "$SLOTS"); do
    [ -z "${SLOTUSED[$k]:-}" ] && [ -z "${SLOTDEAD[$k]:-}" ] || continue
    if [ "$k" -ge 2 ] && ! why="$(overlay_ready)"; then
      [ -n "${SLOTWARN[$k]:-}" ] || { SLOTWARN[$k]=1; say "slot $k unavailable: $why"; }
      continue
    fi
    flock -n "$STATE/slot-$k.lock" true 2>/dev/null || continue
    FREE_SLOT="$k"; return 0
  done
  return 1
}
# A pid that is alive and not a zombie. kill -0 succeeds on a zombie, and after an exec handover the
# runs of the old code are children this shell never forked: it cannot wait on them, so the state
# letter in /proc is the only thing that tells a finished run from a live one.
pid_live() {
  local st
  [ -n "${1:-}" ] && kill -0 "$1" 2>/dev/null || return 1
  st="$(sed 's/.*) //; s/ .*//' "/proc/$1/stat" 2>/dev/null)"
  [ -n "$st" ] && [ "$st" != Z ] && [ "$st" != X ]
}
# the shas whose running/<sha> marker names a live pid (the marker is the source of truth: a run removes it
# in its EXIT trap), one per line
inflight_shas() {
  local f pid
  for f in "$STATE/running"/*; do
    [ -f "$f" ] || continue
    pid="$(cat "$f" 2>/dev/null)"; pid_live "$pid" && printf '%s\n' "${f##*/}"
  done
  return 0
}
slots_cleanup() { # dispatcher start: stale markers, stale overlay mounts and their upper/work
  local f pid sd k
  for f in "$STATE/running"/*; do
    [ -f "$f" ] || continue
    pid="$(cat "$f" 2>/dev/null)"; pid_live "$pid" || rm -f "$f"
  done
  for sd in "$STATE"/slot-[0-9]*/; do
    [ -d "$sd" ] || continue; k="${sd%/}"; k="${k##*slot-}"
    [ "$k" -ge 2 ] 2>/dev/null || continue
    # a run of this very dispatcher (before an exec handover) or of one still alive holds slot-k.lock for its
    # whole life: its overlay is in use, not stale
    if [ -e "$STATE/slot-$k.lock" ] && ! flock -n "$STATE/slot-$k.lock" true 2>/dev/null; then continue; fi
    say "slot $k: stale mount/upper from an earlier dispatcher cleaned"
    if [ -e "$sd/mounted" ] || mountpoint -q "$WT1-$k" 2>/dev/null; then
      fusermount3 -u -z "$WT1-$k" > /dev/null 2>&1 || :
    fi
    overlay_unmount "$k"
  done
}
# refresh build-base from slot 1's tree. Never while an overlay is mounted (lowerdir must not change
# under a mount): checked under base-refresh.lock, which a mount also takes (shared) while it registers.
# $1 = context suffix for the log lines (" in slot-1 run"), empty at idle time.
base_refresh_do() {
  local ctx="${1:-}"
  command -v rsync > /dev/null 2>&1 || { say "build-base: refresh skipped${ctx}, rsync is not installed"; return 0; }
  [ -d "$WT1" ] || return 0
  mkdir -p "$STATE"
  (
    flock -n 8 || { say "build-base: refresh skipped${ctx}, build-base is being refreshed or an overlay is mounting"; exit 0; }
    if any_overlay_mounted; then say "build-base: refresh skipped${ctx}, an overlay slot is mounted"; exit 0; fi
    ok=0
    rm -f "$BASE/.base-ready"; mkdir -p "$BASE"
    # build/ is not inherited at all (build/rust_builder/ included: the core is a prebuilt copied by android/rust_builder/build.gradle,
    # so the dir only brought stale gradle output dirs, and the slot then shipped APKs without libbarechat_core.so).
    # fuse-overlayfs cannot delete-then-recreate a lowerdir directory, which gradle/cmake do to their output dirs
    # (packageRelease: FileNotFoundException/EEXIST, cleanMergeReleaseAssets: Unable to delete directory).
    # --delete-excluded makes an existing base lose those dirs on the next refresh.
    # .dart_tool/hooks_runner/ is not inherited either: native-asset hook builds (webcrypto, CMake) cache absolute build-tree paths; the hooks rebuild in the slot.
    if rsync -a --delete --delete-excluded --exclude=/.git --exclude=/.dart_tool/hooks_runner/ --exclude='/build/*' "$WT1/" "$BASE/" > "$STATE/base-refresh.log" 2>&1; then
      git -C "$WT1" rev-parse HEAD > "$BASE/.base-sha" 2>/dev/null && echo "$BASE_FORMAT" > "$BASE/.base-format" && : > "$BASE/.base-ready" && ok=1
    fi
    if [ "$ok" = 1 ]; then rm -f "$STATE/base-refresh-wanted"; say "build-base: refreshed from $WT1 at $(cat "$BASE/.base-sha")${ctx:+ (${ctx# })}"
    else say "build-base: refresh FAILED (see base-refresh.log); overlay slots stay unavailable"; fi
  ) 8> "$STATE/base-refresh.lock"
  return 0
}
# housekeeping at dispatcher idle (second chance): only while no run is active.
# $1 = " in slot-1 run": called from slot 1's own run, other slots being busy is normal there
base_refresh_step() {
  [ -f "$STATE/base-refresh-wanted" ] && [ "$SLOTS" -ge 2 ] || return 0
  if [ -z "${1:-}" ] && slots_busy; then
    if any_overlay_mounted; then say "build-base: refresh skipped, an overlay slot is mounted"; else say "build-base: refresh skipped, a build slot is busy"; fi
    return 0
  fi
  base_refresh_do "${1:-}"
}

# Tick start (B1): a base that is missing, of an older format or flagged for a refresh is refreshed at once when
# no run is in flight and no overlay is mounted (slot 1's tree is quiescent then), not after the next whole
# slot-1 run. After an exec handover runs are in flight: this skips, and never refreshes under a mounted overlay.
base_refresh_start() {
  [ "$SLOTS" -ge 2 ] || return 0
  command -v fuse-overlayfs > /dev/null 2>&1 && command -v fusermount3 > /dev/null 2>&1 || return 0
  [ -f "$STATE/base-refresh-wanted" ] || [ "$(cat "$BASE/.base-format" 2>/dev/null)" != "$BASE_FORMAT" ] || return 0
  [ -e "$WT1/.git" ] || return 0   # no slot-1 tree yet: nothing to copy
  [ -z "$(inflight_shas)" ] || return 0
  slots_busy && return 0
  base_refresh_do " at tick start"
}

bdir_of() { printf '%s/%s' "$STATE" "$(printf '%s' "$1" | tr '/' '_')"; }

# Truncate stdin to N CHARACTERS (not bytes); invalid or split UTF-8 is dropped, so the output is
# always valid UTF-8, whatever the caller's locale (GNU `cut -c` cuts bytes and split a Cyrillic letter).
cutc() { python3 -I -c 'import sys; n=int(sys.argv[1]); sys.stdout.buffer.write(sys.stdin.buffer.read().decode("utf-8","ignore")[:n].encode("utf-8"))' "$1"; }
# A step name is only [A-Za-z0-9_.-]: any other byte (a stray half of a multibyte letter) is dropped.
clean_step() { printf '%s' "$1" | LC_ALL=C tr -cd 'A-Za-z0-9_.-'; }

# START_SCENARIO_BUDGET_NOTE
# purpose: Write how much of its step budget a finished scenario used into the scenario log, and
#   warn when it came close to the timeout that guarded it.
# input: log (the scenario log file), used (whole seconds the scenario ran), budget (the timeout
#   in seconds that guarded it).
# output: one "scenario <used>s of <budget>s budget" line in the log; above 80% of the budget also
#   a "scenario WARNING:" line.
# sideEffects: [appends to the scenario log]
# tags: [io]
# END_SCENARIO_BUDGET_NOTE
scenario_budget_note() { # log used budget
  local log="$1" used="$2" budget="$3"
  printf 'scenario %ss of %ss budget\n' "$used" "$budget" >> "$log"
  if [ "$used" -gt $(( budget * 8 / 10 )) ]; then
    printf 'scenario WARNING: %ss used, over 80%% of the %ss budget\n' "$used" "$budget" >> "$log"
  fi
}

hub_say() {
  $PB_HUB_CMD
}

# Journal line: time sha branch verdict secs task note step=<name> delays=<list>.
# Older lines have only the first seven columns; every reader takes columns by number
# and ignores the rest, so both shapes read the same.
record() { # sha branch verdict secs task note [step delays]
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\tstep=%s\tdelays=%s\tplatforms=%s\n' "$(now)" "$1" "$2" "$3" "$4" "$5" "$6" "${7:--}" "${8:--}" "$(enabled_set)" | jappend
}

# ── СОХРАНЕНИЕ КРАСНОГО ПРОГОНА ─────────────────────────
# Каталог прогона — состояние ТЕКУЩЕГО тика: следующий его перезаписывает, и
# разобрать FAIL после факта невозможно (прогон 03:53Z был стёрт к 04:30Z, от
# него осталась только строка журнала). При вердикте FAIL копируем каталог
# рядом и держим последние PB_FAIL_KEEP штук; каждый сохран пишется в журнал
# (путь + размер), чтобы было видно, сколько места он занял.
pb_keep_failed_run() {  # $1=вердикт $2=sha $3=каталог прогона
  [ "$1" = FAIL ] || return 0
  [ -n "$3" ] && [ -d "$3" ] || return 0
  _nk="${PB_FAIL_KEEP:-5}"
  _base="${4:-$3}"   # the copies are named after the published directory (master), not the per-sha run dir
  _dst="${_base}.fail-$(printf '%s' "$2" | cut -c1-8)-$(date -u +%Y%m%dT%H%M%SZ)"
  cp -a "$3" "$_dst" 2>/dev/null || return 0
  printf '%s\tfail-keep\t%s\t%s\n' "$(now)" "$_dst" \
    "$(du -sh "$_dst" 2>/dev/null | cut -f1)" | jappend 2>/dev/null || :
  # Держим последние по ВРЕМЕНИ, не по имени: имя начинается с sha8, и
  # лексикографический порядок имён — это порядок sha, а не прогона
  # (26.11: свежие сохраны 087ecf99 и 6bfd48bf удалялись сразу после записи,
  # потому что их sha8 ('0','6') стоят в сортировке раньше букв a-f).
  # Ключ — последний дефис-поля имени (UTC-метка date -u +%Y%m%dT%H%M%SZ):
  # сортировать весь путь нельзя, дефисы есть и в самом пути.
  set -- $(for d in "${_base}".fail-*; do
    [ -d "$d" ] && printf '%s\t%s\n' "${d##*-}" "$d"
  done | LC_ALL=C sort | cut -f2-)
  while [ "$#" -gt "$_nk" ]; do rm -rf -- "$1"; shift; done
  return 0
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
# purpose: Run the schema checkers and the two lint guards of the tree under test, one
#   summary line each; generated-constant drift, invalid markup XML, a selectors lint
#   finding or a logic-in-UI lint finding fails the build.
# intent: A hand edit or a stale generated file stops a build before the heavy
#   steps instead of surfacing later; the selectors lint (lint-selectors) and the
#   logic-in-UI lint (lint-ui-logic) stand in this early gate, and so does the route reachability
#   check (route-reach: a declared screen nothing navigates to, or a navigation to an undeclared
#   route); it ran only in scripts/ci.sh, which no build runs, and stayed red unseen.
# context: Runs inside phase_build after prepare_tree, in the build tree. A tree
#   without a checker (a branch older than the schema commits) is skipped, not
#   failed; a checker's own last line is the summary. Any non-zero rc is FAIL (rc 89,
#   the verdict step is the first FAIL stage name, e.g. lint-selectors), including
#   check_ui_logic.py rc 2 (the lint could not run), which is never a skip.
# END_SCHEMA_CHECKS
schema_checks() {
  local entry stage script line rc
  for entry in schema-gen:scripts/check_schema_gen.py schema-xsd:scripts/check_schema_xsd.py \
               lint-selectors:tool/check_selectors.py lint-ui-logic:scripts/check_ui_logic.py \
               route-reach:scripts/check_route_reachability.py; do
    stage="${entry%%:*}"; script="${entry#*:}"
    if [ ! -f "$script" ]; then echo "STAGE $stage SKIP: $script is not in this tree"; continue; fi
    line="$(python3 "$script" 2>&1)"; rc=$?
    line="$(printf '%s\n' "$line" | tail -1)"
    if [ "$rc" = 0 ]; then echo "STAGE $stage OK: ${line:--}"
    else echo "STAGE $stage FAIL: ${line:--}"; return 89; fi
  done
  return 0
}

# The Android and the Linux flutter builds of one run share its build tree ($WT: .dart_tool, pubspec
# state), so they take turns on this lock; it is per slot because the tree is. Scenarios, the
# Windows stage and the rest still run in parallel.
# Smallest safe fix: the whole flutter invocation is serialized, so its own implicit pub get is too.
SLOT_NUM="${PB_SLOT_NUM:-1}"   # the build slot of this run (1 = $PB_BUILD_TREE); exported to --phase-build
flutter_lock() { flock "$STATE/flutter-build-$SLOT_NUM.lock" "$@"; }

# Cap of the shared build tree: $WT is on another disk and not counted by the state ceiling. Above
# PB_DART_TOOL_MAX_KB (default 8 GB) only $WT/.dart_tool/flutter_build is removed; package config stays.
cap_dart_tool() {
  local wt="${WT:-}" max="${PB_DART_TOOL_MAX_KB:-8388608}" kb
  if [ -z "$wt" ]; then say "DART_TOOL cap: build tree is empty, refusing to remove anything"; return 0; fi
  [ -d "$wt/.dart_tool" ] || return 0
  kb="$(du -sk "$wt/.dart_tool" 2>/dev/null | cut -f1)"; kb="${kb:-0}"
  if [ "$kb" -gt "$max" ]; then
    say "DART_TOOL cap: ${kb}kB > ${max}kB, removing .dart_tool/flutter_build"
    ( flock 9; rm -rf "$wt/.dart_tool/flutter_build" ) 9>"$STATE/flutter-build-${SLOT_NUM:-1}.lock"
  fi
}

# START_SCHEMA_SCENARIOS_GATE
# purpose: Run the schema scenarios widget test of the tree under test, once this run's cores
#   are built, and fail the build when a scenario fails.
# intent: The generated headless step tables drive the real widgets without a display and fail
#   with their step id on an unwired step, an unimplemented action, a missing fixture or a
#   missing widget. scripts/check_schema_gen.py (the early schema gate) keeps the generated
#   tables equal to the schema; this runs them, which the generator alone never does.
# context: Runs inside phase_build after the cores stage and before cores.done, so the desktop
#   stages start only on a green gate. The test loads the core through FFI from
#   native/barechat_core/target/debug, so the host core of this run's source id is linked
#   there first (one symlink to the store file, tool/ci/prepare_core_lib.sh): a core from an
#   older run fails on the first symbol the tree added. Proxy variables are unset for the
#   flutter commands (an http proxy breaks the loopback VM-service link of flutter test),
#   pub runs --offline from PUB_CACHE. A tree without the test file is skipped, not failed.
# END_SCHEMA_SCENARIOS_GATE
schema_scenarios_step() { # dir source-id
  local dir="$1" id="$2" log="$1/schema-scenarios.log" rc
  if [ ! -f "$WT/test/barechat/schema_scenarios_test.dart" ]; then
    echo "STAGE schema-scenarios SKIP: test/barechat/schema_scenarios_test.dart is not in this tree"
    return 0
  fi
  if [ -f "$CORE_STORE_DIR/core/x86_64-unknown-linux-gnu/$id/libbarechat_core.so" ]; then
    ( cd "$WT" && BARECHAT_CORE_STORE="$CORE_STORE_DIR" bash tool/ci/prepare_core_lib.sh ) > "$log" 2>&1 \
      || { echo "STAGE schema-scenarios FAIL: the host core could not be linked (see $log)"; return 98; }
  else
    printf 'no host core for %s in the store; the tree keeps the core it has\n' "$id" >> "$log"
  fi
  ( cd "$WT" && \
    flutter_lock env -u HTTP_PROXY -u HTTPS_PROXY -u ALL_PROXY -u http_proxy -u https_proxy -u all_proxy \
      flutter pub get --offline >> "$log" 2>&1 \
    && flutter_lock env -u HTTP_PROXY -u HTTPS_PROXY -u ALL_PROXY -u http_proxy -u https_proxy -u all_proxy \
      flutter test test/barechat/schema_scenarios_test.dart >> "$log" 2>&1 )
  rc=$?
  if [ "$rc" = 0 ]; then echo "STAGE schema-scenarios OK"
  else echo "STAGE schema-scenarios FAIL (see $log)"; return 98; fi
}

# ---- build phase (runs inside slot_run.sh): source id, cores, Android --------
phase_build() {
  local sha="$1" br="$2" dir="$3" id t miss=0 pids="" rc=0
  mkdir -p "$dir"   # the core build logs land here; --phase-build callers may pass a fresh path
  export ANDROID_HOME ANDROID_SDK_ROOT="$ANDROID_HOME" FLUTTER_ROOT
  local store="$CORE_STORE_DIR" CORE_TARGETS="$CORE_TARGETS"; mkdir -p "$store"
  # the desktop lanes build from the same private store, so it holds their cores too
  [ "${PB_LINUX:-0}" = 1 ] && CORE_TARGETS="$CORE_TARGETS x86_64-unknown-linux-gnu"
  [ "${PB_WINDOWS:-0}" = 1 ] && CORE_TARGETS="$CORE_TARGETS x86_64-pc-windows-gnu"
  cd "$WT" || return 90
  # build-core.sh and the Android build refuse a tree without this marker (scripts/build_guard.sh);
  # $WT is the platform build tree by contract, so it is marked before the first build, not after
  # the cores: a fresh tree (a new slot, a --full-rerun tree) otherwise fails every core stage.
  # START_ANDROID_NEUTRAL_PATH
  # purpose: a tag (release) APK carries no path of this machine.
  # intent: Dart AOT records the script URI as the real path the flutter build ran from
  #   (file:///<tree>/.dart_tool/flutter_build/dart_plugin_registrant.dart in libapp.so), and
  #   release_assets.sh refuses build-machine paths. A tag build therefore runs from
  #   PB_NEUTRAL_TREE, which must be a bind mount of this slot's tree (slot k>=2: the path
  #   with -k appended, like the tree itself). Without the variable, or with a path that is not
  #   that tree, the run fails here, before anything is built. The finished APK is checked for
  #   the real tree path in every tag build. Flutter's --filesystem-root/--filesystem-scheme do
  #   not reach the AOT compile of "flutter build apk" (the gradle plugin takes the properties
  #   and never passes them on).
  # context: the bind mount is made once by root (mount --bind <tree> /work/barechat, or an
  #   fstab line); the dispatcher runs as agent and cannot unshare or mount. A check build runs
  #   from the tree itself: its APK is never published.
  local bdir="."
  if [ "$PB_MODE" = tag ]; then
    [ -n "${PB_NEUTRAL_TREE:-}" ] \
      || { echo "STAGE android FAIL: tag build needs PB_NEUTRAL_TREE (a bind mount of $WT), the real path would go into the APK"; return 95; }
    bdir="$PB_NEUTRAL_TREE"; [ "${SLOT_NUM:-1}" = 1 ] || bdir="$PB_NEUTRAL_TREE-$SLOT_NUM"
    [ -d "$bdir" ] && [ "$(stat -L -c %d:%i "$bdir" 2>/dev/null)" = "$(stat -L -c %d:%i "$WT" 2>/dev/null)" ] \
      || { echo "STAGE android FAIL: tag build needs $bdir to be a bind mount of $WT (root: mount --bind $WT $bdir); not building from the real path, it would put it into the APK"; return 95; }
  fi
  # END_ANDROID_NEUTRAL_PATH
  touch "$WT/.barechat-build-tree"
  cap_dart_tool
  bash scripts/prepare_tree.sh "$WT" || { echo "STAGE prepare FAIL"; return 99; }
  schema_checks || return $?
  id="$(cmake -DROOT="$WT" -P native/core_source_id.cmake | sed -n 's/^core-source-id \([0-9a-f]\{64\}\)$/\1/p')"
  [ -n "$id" ] || { echo "STAGE source-id FAIL"; return 91; }
  echo "STAGE source-id OK $id"
  # Pin this run's id in every target's store before the store check: another slot's candidate
  # build prunes everything but latest, candidate and pinned ids. process() removes the pins.
  for t in $CORE_TARGETS; do
    mkdir -p "$store/core/$t/pins"
    printf '%s\n' "$id" > "$store/core/$t/pins/.run-${sha:0:12}.tmp" && mv -f "$store/core/$t/pins/.run-${sha:0:12}.tmp" "$store/core/$t/pins/run-${sha:0:12}"
  done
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
  schema_scenarios_step "$dir" "$id" || return $?
  : > "$dir/cores.done"   # the Linux and Windows stages of process() start on this
  local why; why="$(mem_ok)" || { echo "STAGE android DEFER-MEM $why"; return 75; }
  local bstore="${BARECHAT_BUNDLE_STORE:-$dir/bundle-store}"; mkdir -p "$bstore"
  # the stand installs and tests only the x86_64 APK; the tick also ships the real-phone arm64 APK
  # of the same commit. PB_ANDROID_ABIS (a flutter --target-platform list) overrides the set
  # START_ANDROID_NEUTRAL_BUILD
  ( cd "$bdir" && \
  BARECHAT_ANDROID_TARGET_PLATFORMS="${PB_ANDROID_ABIS:-$DEFAULT_ABIS}" \
  BARECHAT_CORE_STORE="$store" BARECHAT_BUNDLE_STORE="$bstore" flutter_lock scripts/build-android-release.sh > "$dir/android-build.log" 2>&1 ) \
    || { echo "STAGE android FAIL (see $dir/android-build.log)"; return 93; }
  # END_ANDROID_NEUTRAL_BUILD
  # START_ANDROID_ABIS
  # purpose: every requested target-platform lands in the run dir as its own APK with a mode marker.
  # intent: Derive the APK name from each requested platform and copy it next to a <apk>.mode file;
  #   a requested platform whose APK is missing fails the stage loudly, so a vanished ABI cannot
  #   pass as a shrink. The x86_64 apk_sha256 line keeps its exact format: the scenario, the
  #   journal line and the reports consume it.
  # context: the check tick's default set is android-x64,android-arm64 (the stand plus real
  #   phones), tag mode builds all three; PB_ANDROID_ABIS overrides the set. Only a tag-mode APK
  #   may be published (the .mode marker); the reuse path copies the previous dir's APKs instead.
  local name apk tps="${PB_ANDROID_ABIS:-$DEFAULT_ABIS}" p
  for p in ${tps//,/ }; do
    case "$p" in
      android-arm) name=app-armeabi-v7a-release.apk ;;
      android-arm64) name=app-arm64-v8a-release.apk ;;
      android-x64) name=app-x86_64-release.apk ;;
      android-x86) name=app-x86-release.apk ;;
      *) echo "STAGE android FAIL: no APK name for target platform $p"; return 94 ;;
    esac
    apk="$WT/build/app/outputs/flutter-apk/$name"
    [ -f "$apk" ] || { echo "STAGE android FAIL: no $apk"; return 94; }
    if [ "$PB_MODE" = tag ] \
       && unzip -p "$apk" 'lib/*/libapp.so' 2>/dev/null | grep -aqF -- "$(cd "$WT" && pwd -P)"; then
      echo "STAGE android FAIL: $name carries the build tree path $(cd "$WT" && pwd -P)"; return 96
    fi
    cp "$apk" "$dir/$name" || { echo "STAGE android FAIL: cannot copy $name"; return 94; }
    printf '%s\n' "$PB_MODE" > "$dir/$name.mode"
  done
  echo "STAGE android OK apk_sha256=$(sha256sum "$dir/app-x86_64-release.apk" | cut -d' ' -f1)"
  # END_ANDROID_ABIS
  return 0
}

# ---- scenario phase (device, not a build) ------------------------------------
# START_ANDROID_SCENARIO_STEP
# purpose: Run the Android release scenario of one master sha and print one SCENARIO verdict.
# input: dir (run directory); PB_SCENARIO_CMD seam; PB_STAND_ACCOUNTS_FILE or the stand's own
#   STAND_ACCOUNTS_FILE names the read-only credentials file; neither set means a fresh empty
#   per-run file, which the scenario refuses on (no names).
# output: SCENARIO line in the run's scenario.log and the STAGE scenario line on stdout.
# sideEffects: [reads the accounts file, writes the run dir, runs the scenario on the device]
# tags: [io]
# END_ANDROID_SCENARIO_STEP
# The device is one: the lock $PB_DEVICE_LOCK is taken HERE, blocking up to LOCK_WAIT (default 3600 s, a
# lock wait, not a scenario timeout), before the scenario's own `timeout 3600` starts, so waiting for
# another run's whole scenario never eats this run's time. The scenario gets its own lock file,
# $PB_DEVICE_LOCK.scenario (it would otherwise block on the lock this shell holds): the same file for every
# run, held by the scenario process itself, so a scenario that outlived its run still keeps the phone and the
# next one waits for it instead of driving the same screen. Busy for longer: rc 75 as the scenario itself
# returned for a busy device.
# START_DEVICE_FIXTURES_DROP
# purpose: Take this run's media fixtures off the device once its scenario ended. The scenario pushes every
#   fixture into /sdcard/Download (the large one is 50-100 MB) and never removes it: on 12.12, 94 large files
#   of past runs held 5 GB of the device's 7.6 GB /data, and the next large send failed for lack of space.
# input: dir (run directory); the names are those of <dir>/scn/run-*/media-fixtures, the local copies of what
#   was pushed. PB_ADB replaces adb (test seam). No DEVICE: nothing to do.
# output: one "STAGE scenario fixtures dropped" line; never fails the run.
# sideEffects: [adb shell rm -f of exactly those names under /sdcard/Download on $DEVICE]
# tags: [io]
# END_DEVICE_FIXTURES_DROP
device_fixtures_drop() {
  local dir="$1" f n=0 rc args=()
  [ -n "$DEVICE" ] || return 0
  for f in "$dir"/scn/run-*/media-fixtures/*; do
    [ -f "$f" ] || continue
    case "${f##*/}" in *"'"*) continue ;; esac   # the device shell gets the names single-quoted
    args+=("'/sdcard/Download/${f##*/}'"); n=$((n+1))
  done
  [ "$n" -gt 0 ] || return 0
  timeout 60 ${PB_ADB:-adb} -s "$DEVICE" shell rm -f -- "${args[@]}" >/dev/null 2>&1; rc=$?
  echo "STAGE scenario fixtures dropped $n from /sdcard/Download (rc $rc)"
  return 0
}

# START_DEVICE_DISPLAY_ENSURE
# purpose: Bring the device's screen to the size and density the scenario was measured on
#   (ANDROID_SCREEN_SIZE, ANDROID_SCREEN_DENSITY) and refuse the step when it cannot.
# intent: Neither a leftover override (13.12: `wm size` 1280x800 hid Delete below the message menu) nor the
#   device's own values are right by themselves: a rebuilt stand image gives density 240 and the stand sets
#   156 as an override, which a plain `wm density reset` removed, turning 23 steps red on a healthy app.
#   So: physical equals expected -> the override is removed; physical differs -> the override is the
#   expected value; then both are read again.
# input: DEVICE; PB_ADB replaces adb (test seam). No DEVICE: nothing to do.
# output: rc 0 with one "STAGE scenario display set" line when something was changed; rc 1 with one
#   "STAGE screen FAIL: стенд: экран не тот" line when the screen is not the expected one (an adb that
#   does not answer included).
# sideEffects: [adb shell wm size / wm density (reads, reset or set) on $DEVICE]
# tags: [io]
# END_DEVICE_DISPLAY_ENSURE
device_wm() { # size|density -> "<physical> <override>", "?" / "-" when the device did not name it
  timeout 30 ${PB_ADB:-adb} -s "$DEVICE" shell wm "$1" 2>/dev/null | tr -d '\r' \
    | awk '/^Physical /{p=$NF} /^Override /{o=$NF} END{print (p ? p : "?"), (o ? o : "-")}'
}
device_display_ensure() {
  local adb="${PB_ADB:-adb}" what want phys over was got new changed="" bad=""
  [ -n "$DEVICE" ] || return 0
  for what in size density; do
    case "$what" in size) want="$ANDROID_SCREEN_SIZE" ;; *) want="$ANDROID_SCREEN_DENSITY" ;; esac
    read -r phys over <<< "$(device_wm "$what")"
    was="$over"; [ "$over" != - ] || was="$phys"
    new=""
    if [ "$phys" = "$want" ]; then [ "$over" = - ] || new=reset
    elif [ "$over" != "$want" ]; then new="$want"
    fi
    if [ -n "$new" ]; then
      timeout 30 $adb -s "$DEVICE" shell wm "$what" "$new" >/dev/null 2>&1
      read -r phys over <<< "$(device_wm "$what")"
    fi
    got="$over"; [ "$over" != - ] || got="$phys"
    [ "$got" = "$want" ] || bad="${bad:+$bad, }$what $got (нужно $want)"
    [ -z "$new" ] || changed="${changed:+$changed, }$what $was -> $got"
  done
  if [ -n "$bad" ]; then echo "STAGE screen FAIL: стенд: экран не тот: $bad"; return 1; fi
  [ -z "$changed" ] || echo "STAGE scenario display set: $changed"
  return 0
}

# START_DEVICE_SCREEN_RESET
# purpose: Wake the device and clear the lockscreen / notification shade before the scenario.
#   A finished run can leave the emulator on the keyguard with the shade or quick settings open;
#   on 16.12 the reused android lane sat on the systemui keyguard/notification_panel for the whole
#   login wait, uiautomator dumped only systemui, the app never reached the foreground and login
#   failed rc=1. Restarting the adb server does not change the device screen, so a locked or shaded
#   screen persists across reused ticks; this resets that device state, not the adb transport.
# input: DEVICE; PB_ADB replaces adb (test seam). No DEVICE: nothing to do.
# output: one "STAGE scenario screen reset" line; never fails the run.
# sideEffects: [adb shell input keyevent WAKEUP, wm dismiss-keyguard, cmd statusbar collapse on $DEVICE]
# tags: [io]
# END_DEVICE_SCREEN_RESET
device_screen_reset() {
  local adb="${PB_ADB:-adb}"
  [ -n "$DEVICE" ] || return 0
  timeout 30 $adb -s "$DEVICE" shell input keyevent KEYCODE_WAKEUP >/dev/null 2>&1 || true
  timeout 30 $adb -s "$DEVICE" shell wm dismiss-keyguard >/dev/null 2>&1 || true
  timeout 30 $adb -s "$DEVICE" shell cmd statusbar collapse >/dev/null 2>&1 || true
  echo "STAGE scenario screen reset: wake, dismiss-keyguard, collapse shade"
  return 0
}

# START_ANDROID_ENV_GUARD
# purpose: Before the Android scenario, under the device lock, remove every foreign
#   package im.barechat.* except im.barechat itself (adb uninstall by name); each
#   deletion is one line in the autobuild journal. im.barechat stays installed.
# input: dir (run directory); DEVICE; PB_ADB replaces adb (test seam).
# output: one "ANDROID env guard removed <n>"; never fails the run.
# sideEffects: [adb shell pm list packages on $DEVICE, adb uninstall of foreign
#   im.barechat.* packages, one journal line per deletion]
# tags: [io]
# END_ANDROID_ENV_GUARD
android_env_guard() { # dir
  local dir="$1" adb="${PB_ADB:-adb}" pkgs="" p
  [ -n "$DEVICE" ] || return 0
  pkgs="$("$adb" -s "$DEVICE" shell pm list packages 2>/dev/null \
    | sed -nE 's/^package:im\.barechat\.(.*)/\1/p')"
  for p in $pkgs; do
    if "$adb" -s "$DEVICE" uninstall "im.barechat.$p" >/dev/null 2>&1; then
      printf '%s\tenv-guard\t%s\tremoved im.barechat.%s\n' "$(now)" "${dir##*/}" "$p" | jappend
    fi
  done
}

# START_ANDROID_LANE_PREPARE
# purpose: Bring up a fresh adb server and connect the target device before the ANDROID lane uses it.
#   Past runs left stale adb servers/transports (root-owned servers from sudo/root adb, stale logcat
#   transport) that made adbd stop answering new handshakes and wedged the lane.
# input: DEVICE; PB_ADB replaces adb (test seam). No DEVICE: nothing to do.
# output: one "STAGE android adb ready" line; never fails the run.
# sideEffects: [adb start-server, adb connect $DEVICE]
# tags: [io]
# END_ANDROID_LANE_PREPARE
android_lane_prepare() {
  local adb="${PB_ADB:-adb}" rc=0
  [ -n "$DEVICE" ] || return 0
  timeout 30 $adb start-server >/dev/null 2>&1 || rc=$?
  timeout 30 $adb connect "$DEVICE" >/dev/null 2>&1 || rc=$?
  echo "STAGE android adb ready device=$DEVICE (rc $rc)"
  return 0
}

# START_ANDROID_LANE_TEARDOWN
# purpose: Drop the adb transport and the adb server at the end of the ANDROID lane so a finished run
#   does not leave stale servers/transports behind (class cause of the adb wedge: root/stale transports
#   block new handshakes). Runs in the same teardown block as fixtures cleanup; cleanup failure must not
#   change the scenario verdict.
# input: DEVICE; PB_ADB replaces adb (test seam). No DEVICE: nothing to do.
# output: one "STAGE android adb teardown" line; never fails the run.
# sideEffects: [adb disconnect $DEVICE, adb kill-server]
# tags: [io]
# END_ANDROID_LANE_TEARDOWN
android_lane_teardown() {
  local adb="${PB_ADB:-adb}" rc=0
  [ -n "$DEVICE" ] || return 0
  timeout 30 $adb -s "$DEVICE" disconnect >/dev/null 2>&1 || rc=$?
  timeout 30 $adb kill-server >/dev/null 2>&1 || rc=$?
  echo "STAGE android adb teardown device=$DEVICE (rc $rc)"
  return 0
}

# START_FRAMEWORK_WATCH
# purpose: Record which Android framework the scenario is talking to, so a step that failed because
#   the guest's own system restarted under it is not read as a failure of the app.
# intent: The identity is the system's own, not text of a log: the pid of system_server and
#   sys.system_server.start_count, which the framework raises on every start (an empty pid is the
#   moment between two of them). Each row also holds how many step lines the scenario log had
#   before and after the read, so a change can be put against the steps running between two samples. A device that does not
#   answer adds no row: silence alone proves no restart.
# input: dir (run directory); DEVICE; PB_ADB replaces adb (test seam); PB_FW_POLL seconds (3).
#   No DEVICE: nothing to do.
# output: rows "<time> TAB <lines before> TAB <lines after> TAB <pid>:<start count>" in <dir>/framework-watch.tsv.
# sideEffects: [adb shell reads on $DEVICE, a background poller until framework_watch_stop]
# tags: [io]
# END_FRAMEWORK_WATCH
framework_sample() { # dir
  local id before after
  before="$(grep -cE '^(OK|FAIL|SKIP) ' "$1/scenario.log" 2>/dev/null)"
  id="$(timeout "${PB_FW_TIMEOUT:-10}" ${PB_ADB:-adb} -s "$DEVICE" shell 'echo "framework=$(pidof system_server):$(getprop sys.system_server.start_count)"' 2>/dev/null)" || return 0
  id="$(printf '%s\n' "$id" | tr -d '\r' | sed -n 's/^framework=//p' | tail -1)"
  [ -n "$id" ] || return 0
  after="$(grep -cE '^(OK|FAIL|SKIP) ' "$1/scenario.log" 2>/dev/null)"
  printf '%s\t%s\t%s\t%s\n' "$(now)" "${before:-0}" "${after:-0}" "$id" >> "$1/framework-watch.tsv"
}
framework_watch_start() { # dir
  FW_WATCH_PID=""; FW_WATCH_DIR="$1"
  [ -n "$DEVICE" ] || return 0
  framework_sample "$1"
  ( while :; do sleep "${PB_FW_POLL:-3}" 9>&-; framework_sample "$1"; done ) 9>&- >/dev/null 2>&1 &
  FW_WATCH_PID=$!
}
framework_watch_stop() {
  [ -n "${FW_WATCH_PID:-}" ] || return 0
  kill "$FW_WATCH_PID" 2>/dev/null; wait "$FW_WATCH_PID" 2>/dev/null
  FW_WATCH_PID=""
  framework_sample "$FW_WATCH_DIR"   # a restart inside the last step is seen only now
}
# START_FRAMEWORK_RESTARTED
# purpose: rc 0 when the system restarted while the first failed step of the scenario was running;
#   prints what changed.
# intent: Only the first FAIL counts: what fails after it follows from it or is judged by the
#   repeat run. A change seen between two samples covers the steps running from the earlier one to
#   the later one. A crash of the app leaves the framework as it was and stays a failure.
# input: dir (run directory) with scenario.log and framework-watch.tsv.
# output: "system_server <pid>:<start count> -> <pid>:<start count>"; rc 1 = no such restart.
# END_FRAMEWORK_RESTARTED
framework_restarted() { # dir
  local k
  [ -f "$1/scenario.log" ] && [ -f "$1/framework-watch.tsv" ] || return 1
  k="$(grep -E '^(OK|FAIL|SKIP) ' "$1/scenario.log" | grep -n -m1 '^FAIL ' | cut -d: -f1)"
  [ -n "$k" ] || return 1
  awk -F'\t' -v k="$k" '
    NR > 1 && $4 != id && n + 1 <= k && k <= $3 + 1 { print "system_server " id " -> " $4; found = 1; exit }
    { id = $4; n = $2 }
    END { exit !found }' "$1/framework-watch.tsv"
}

phase_scenario() {
  local dir="$1" rc
  SCN_DEVICE_LOCK="$DEVICE_LOCK"
  supersede_stage android && return 76
  if [ -n "$DEVICE_LOCK" ]; then
    if lane_acquire android-device "$DEVICE_LOCK" "$LOCK_WAIT" "push_build scenario ${dir##*/}"; then
      echo "STAGE scenario waited ${LANE_WAITED}s for android-device"; say "LANE android-device: waited ${LANE_WAITED}s ${dir##*/}"
      if supersede_stage android; then lane_release android-device; return 76; fi
      SCN_DEVICE_LOCK="$DEVICE_LOCK.scenario"
      android_lane_prepare
      android_env_guard "$dir"
    else
      echo "STAGE scenario FAIL: device busy: lock $DEVICE_LOCK still held after ${LOCK_WAIT}s"; return 75
    fi
  fi
  if device_display_ensure; then   # under the device lock, before the scenario sees the screen
    device_screen_reset    # wake/unlock/collapse: a locked shade from a past run must not cover the app
    framework_watch_start "$dir"
    phase_scenario_body "$dir"; rc=$?
    framework_watch_stop
    device_fixtures_drop "$dir"   # still under the device lock: no other run's scenario is on the device
  else
    rm -f "$dir/scenario.log"   # an earlier attempt's log must not name the failed step of this one
    rc=88
  fi
  android_lane_teardown
  lane_release android-device
  return "$rc"
}
phase_scenario_body() {
  # PB_STAND_ACCOUNTS_FILE wins; STAND_ACCOUNTS_FILE is the configured stand fallback.
  # Neither set: a fresh empty per-run file, which the scenario refuses on (no names).
  local dir="$1" acc="${PB_STAND_ACCOUNTS_FILE:-${STAND_ACCOUNTS_FILE:-$1/accounts}}" sum port
  if [ -n "${PB_SCENARIO_CMD:-}" ]; then SCENARIO_DEVICE_LOCK="$SCN_DEVICE_LOCK" $PB_SCENARIO_CMD "$dir"; return $?; fi   # test seam
  [ -f "$WT/tool/android_scenario/scenario.py" ] || { echo "STAGE scenario FAIL: tool/android_scenario/scenario.py is not in this tree"; return 95; }
  if [ -z "${PB_STAND_ACCOUNTS_FILE:-}" ] && [ -z "${STAND_ACCOUNTS_FILE:-}" ]; then
    : > "$acc"; chmod 600 "$acc"
  fi
  # the Android peer runs the console built from this run's own native/ tree (cached by tree key);
  # a failed build leaves PB_CONSOLE_BIN, as for Linux and the headless gate
  console_for_sha "$dir"
  case "$HOMESERVER" in http://127.0.0.1:*|http://localhost:*)
    port="${HOMESERVER##*:}"; port="${port%%/*}"
    adb -s "$DEVICE" reverse "tcp:$port" "tcp:$port" >/dev/null 2>&1 || true;;
  esac
  local t0=$SECONDS
  ( cd "$WT" && ANDROID_SERIAL="$DEVICE" STAND_HOMESERVER="$HOMESERVER" STAND_ACCOUNTS_FILE="$acc" \
      BARECHAT_HS_SECOND="$HOMESERVER_B" WL_USER_B="$USER_B" \
      BC_CONSOLE_BIN="${BC_CONSOLE_BIN:-$CONSOLE_BIN}" SCENARIO_OUT_DIR="$dir/scn" SCENARIO_MODE=release \
      SCENARIO_DEVICE_LOCK="$SCN_DEVICE_LOCK" SCENARIO_LOCK_WAIT="$LOCK_WAIT" \
      APK_PATH="$dir/app-x86_64-release.apk" \
      APK_SHA256="$(sha256sum "$dir/app-x86_64-release.apk" | cut -d' ' -f1)" \
      timeout 3600 python3 tool/android_scenario/scenario.py ) > "$dir/scenario.log" 2>&1
  local rc=$?
  scenario_budget_note "$dir/scenario.log" $((SECONDS - t0)) 3600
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
    # tool-only change since the last Android build: that build's APKs are reused, the scenario runs
    # with this tree's tool/ code
    # START_ANDROID_REUSE
    # purpose: a tool/-only change reuses the previous Android build's APKs instead of rebuilding.
    # intent: Copy every app-*-release.apk of the previous run dir with its .mode marker; the reuse
    #   gate (reuse_sha) enters this path only when the default check set (x86_64 and arm64) is
    #   present in that dir, so the reuse cannot ship fewer ABIs than a fresh build.
    #   context: APK naming is the ANDROID_ABIS block's contract; the scenario still consumes the
    #   x86_64 APK. The early gate (schema_checks) runs here too: phase_build, the only other
    #   place it runs, is skipped by this branch, and a tool/-only change is exactly the kind
    #   that can break the selectors lint.
    local prev apkf reuse_chk reuse_rc
    reuse_chk="$( cd "$WT" && schema_checks 2>&1 )"; reuse_rc=$?
    printf '%s\n' "$reuse_chk"
    [ "$reuse_rc" = 0 ] || return "$reuse_rc"
    # intent: reuse_sha saw the source APKs when the run was planned; a concurrent run's PRUNE or a
    #   new build of this line can remove them before this point (13.12: a master run copied no APK
    #   and its scenario failed on the missing file). A gone source makes this run build instead.
    if pkg_present android "$REUSE_android"; then
      prev="$(pkg_dir android "$REUSE_android")"
      for apkf in "$prev"/app-*-release.apk; do
        [ -f "$apkf" ] || continue
        cp "$apkf" "$dir/${apkf##*/}" || { echo "STAGE android FAIL: cannot reuse ${apkf##*/}"; return 94; }
        cp "$apkf.mode" "$dir/${apkf##*/}.mode" 2>/dev/null || true
      done
    fi
    if [ ! -f "$dir/app-x86_64-release.apk" ] || [ ! -f "$dir/app-arm64-v8a-release.apk" ]; then
      echo "STAGE android reuse source of ${REUSE_android:0:12} is gone: building"
      REUSE_android=""
    else
      # intent: the real-phone arm64 APK must not carry an older mtime than the stand's x86_64 APK —
      #   the goal check reads a newer x86_64 as "not the same build" and red-flags the tick. The
      #   glob above copies alphabetically, arm64 first, so equalize the mtimes after the loop.
      [ -f "$dir/app-x86_64-release.apk" ] && [ -f "$dir/app-arm64-v8a-release.apk" ] && \
        touch -r "$dir/app-x86_64-release.apk" "$dir/app-arm64-v8a-release.apk"
      # intent: run dir carries BASE.txt naming the sha it serves, same as a fresh publish
      [ -f "$dir/SHA" ] && cat "$dir/SHA" > "$dir/BASE.txt"
      # END_ANDROID_REUSE
      : > "$dir/cores.done"; : > "$dir/android.built"
      echo "STAGE android REUSED build of ${REUSE_android:0:12} (tool/ only changed) apk_sha256=$(sha256sum "$dir/app-x86_64-release.apk" | cut -d' ' -f1)"
      phase_scenario "$dir"
      return $?
    fi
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
  : > "$dir/android.built"   # the tail lane may use the tree's flutter from here
  [ "$rc" = 0 ] || return "$rc"
  pkg_built android "$sha" "$dir"
  phase_scenario "$dir"
}

# ---- build reuse: a tool/-only change does not rebuild ---------------------------
# One rule for the three platforms. A real OK build saves its package (android: the APKs with their
# .mode markers; linux: the bundle; windows: the release zip) into $STATE/built-pkg/<platform>/<sha12>
# and only then records the sha in $STATE/built.<platform>. A run directory is not the source: the
# re-run of a sha removes its own one and the retention removes old ones. A run that reuses a build
# carries the package into its own directory; built.<platform> keeps naming the really built sha.
pkg_dir() { printf '%s/built-pkg/%s/%s' "$STATE" "$1" "${2:0:12}"; }
pkg_present() { # platform sha
  local d; d="$(pkg_dir "$1" "$2")"
  case "$1" in
    android) [ -f "$d/app-x86_64-release.apk" ] && [ -f "$d/app-arm64-v8a-release.apk" ] ;;
    linux) [ -n "$(ls -A "$d" 2>/dev/null)" ] ;;
    windows) compgen -G "$d/*.zip" > /dev/null ;;
  esac
}
# dst becomes a copy of the directory src, by hard links where the filesystem allows them
pkg_clone() { # src dst
  rm -rf "$2"; mkdir -p "$2" || return 1
  cp -al "$1/." "$2/" 2>/dev/null && return 0
  rm -rf "$2"; mkdir -p "$2" && cp -a "$1/." "$2/"
}
pkg_restore() { # platform sha dst
  pkg_present "$1" "$2" && pkg_clone "$(pkg_dir "$1" "$2")" "$3"
}
pkg_save() { # platform sha source-dir ; rc 1 = no package there, nothing is recorded as built
  local d tmp f old; d="$(pkg_dir "$1" "$2")"; tmp="${d%/*}/.new.$$.$1"
  if [ "$1" = android ]; then
    rm -rf "$tmp"; mkdir -p "$tmp" || return 1
    for f in "$3"/app-*-release.apk "$3"/app-*-release.apk.mode; do
      [ ! -f "$f" ] || cp -al "$f" "$tmp/" 2>/dev/null || cp -p "$f" "$tmp/" || { rm -rf "$tmp"; return 1; }
    done
  else
    { [ -d "$3" ] && pkg_clone "$3" "$tmp"; } || { rm -rf "$tmp"; return 1; }
  fi
  rm -rf "$d"; mv -T "$tmp" "$d" && touch "$d" && pkg_present "$1" "$2" || { rm -rf "$tmp" "$d"; return 1; }
  # the newest two stay: a run planned on the older one may still be going
  for old in $(ls -dt "${d%/*}"/???????????? 2>/dev/null | tail -n +3); do rm -rf -- "$old"; done
  return 0
}
pkg_built() { # platform sha source-dir
  if pkg_save "$1" "$2" "$3"; then printf '%s\n' "$2" > "$STATE/built.$1"
  else rm -f "$STATE/built.$1"; say "$1: no package of ${2:0:12} to keep, the next run builds again"; fi
}
# rc 0 and the last built sha on stdout when every commit between the last build of the platform
# and $2 touches only tool/ and that build's package is kept; rc 1 otherwise (build as usual). No
# previous build, an unknown or non-ancestor sha, or no changed path at all is a rebuild.
# PB_REUSE_BUILD=0 turns it off. A tag (release) run never reuses: the kept package may come from
# a check build or from a build without the neutral directory, and the package does not say which.
reuse_sha() { # platform sha
  local p="$1" sha="$2" b files
  [ "${PB_REUSE_BUILD:-1}" = 1 ] && [ "$PB_MODE" != tag ] || return 1
  b="$(cat "$STATE/built.$p" 2>/dev/null)"; [ -n "$b" ] || return 1
  git --git-dir="$CANON_GIT" merge-base --is-ancestor "$b" "$sha" 2>/dev/null || return 1
  if [ "$b" != "$sha" ]; then   # the same sha (a stand-down re-run) is reusable as it is; a new sha needs a tool/-only diff
    files="$( { git --git-dir="$CANON_GIT" diff --name-only "$b" "$sha"; git --git-dir="$CANON_GIT" log -m --name-only --format= "$b..$sha"; } 2>/dev/null)" || return 1
    [ -n "$files" ] || return 1
    ! printf '%s\n' "$files" | grep -qv '^tool/' || return 1
  fi
  pkg_present "$p" "$b" || return 1
  printf '%s' "$b"
}

# START_STAND_RERUN
# purpose: A run whose verdict is red only because the test stand (Matrix homeserver) died in the
#   middle of it is measured again when the stand answers, without a new commit.
# intent: stand_watch_start/stop run one probe every PB_STAND_WATCH_SEC into "$dir/stand-watch.tsv"
#   (time, http code, seconds) while a run is going. stand_down_span prints "<t1>..<t2>" when some
#   window of ceil(PB_STAND_WINDOW_SEC / PB_STAND_WATCH_SEC) consecutive samples (the whole file when
#   it is shorter) has a share of codes other than 200 of at least PB_STAND_DOWN_SHARE: a stand
#   restart of a few bad samples inside a mostly green window is not a stand down. A FAIL run
#   in that state keeps the FAIL verdict but its journal note gets " stand=down:<t1>..<t2>";
#   already_done does not count such a row while fewer than PB_STAND_RERUN_MAX of them exist, and
#   dispatch() starts that tip again only after the stand has answered 200 for PB_STAND_UP_SEC
#   without a bad probe in between ($STATE/stand-up-since holds the epoch of the first good probe
#   of the current streak; it survives dispatcher restarts, a bad probe removes it). A stand that
#   comes up for a minute and dies again (crash loop) must not eat the re-runs.
# contract: Plain FAIL, OK, STAND-SLOW, BASELINE rows count as before; no probe address and no
#   PB_STAND_WATCH_CMD means no watch and no file. The verdict3 file format is not changed.
# context: Probe command: PB_STAND_WATCH_CMD (prints "<code> <time>") else curl to
#   ${PB_WIN_HOMESERVER:-$PB_HOMESERVER}/_matrix/client/versions (PB_STAND_PROBE_TIMEOUT, default 6).
# END_STAND_RERUN
stand_probe_line() { # prints "<code> <time>"; bad output is code 000
  local one="" code t
  if [ -n "${PB_STAND_WATCH_CMD:-}" ]; then one="$($PB_STAND_WATCH_CMD 2>/dev/null)"
  else
    one="$(curl --noproxy '*' -sS -o /dev/null --max-time "${PB_STAND_PROBE_TIMEOUT:-6}" -w '%{http_code} %{time_total}' \
      "${PB_WIN_HOMESERVER:-${PB_HOMESERVER:-}}/_matrix/client/versions" 2>/dev/null)"
  fi
  code="${one%% *}"; t="${one#* }"
  case "$code" in ''|*[!0-9]*) code=000; t=0 ;; esac
  case "$t" in ''|*[!0-9.eE+-]*) t=0 ;; esac
  printf '%s %s\n' "$code" "$t"
}
stand_probe_possible() { [ -n "${PB_STAND_WATCH_CMD:-}" ] || [ -n "${PB_WIN_HOMESERVER:-${PB_HOMESERVER:-}}" ]; }
stand_probe_once() { local l; l="$(stand_probe_line)"; [ "${l%% *}" = 200 ]; }   # rc 0 = the stand answered 200
STAND_WATCH_PID=""
stand_watch_start() { # $1 = run directory
  STAND_WATCH_PID=""
  stand_probe_possible || return 0
  (
    local l
    while :; do
      l="$(stand_probe_line)"
      printf '%s\t%s\t%s\n' "$(now)" "${l%% *}" "${l#* }" >> "$1/stand-watch.tsv"
      sleep "${PB_STAND_WATCH_SEC:-30}" 9>&-
    done
  ) 9>&- &
  STAND_WATCH_PID=$!
}
stand_watch_stop() {
  [ -z "$STAND_WATCH_PID" ] || { kill "$STAND_WATCH_PID" 2>/dev/null; wait "$STAND_WATCH_PID" 2>/dev/null; }
  STAND_WATCH_PID=""
  return 0
}
stand_down_span() { # $1 = stand-watch.tsv; prints "<first bad>..<last bad>" of the first window that is down; rc 1 = none
  [ -f "$1" ] || return 1
  local r w
  w=$(( (${PB_STAND_WINDOW_SEC:-300} + ${PB_STAND_WATCH_SEC:-30} - 1) / ${PB_STAND_WATCH_SEC:-30} ))
  [ "$w" -ge 1 ] || w=1
  r="$(awk -F'\t' -v w="$w" -v share="${PB_STAND_DOWN_SHARE:-0.5}" '
    { t[NR] = $1; bad[NR] = ($2 != "200") }
    END {
      n = NR; if (w > n) w = n
      for (s = 1; s + w - 1 <= n; s++) {
        k = 0; f = 0; l = 0
        for (i = s; i < s + w; i++) if (bad[i]) { k++; if (!f) f = i; l = i }
        if (k > 0 && k >= share * w) { print t[f] ".." t[l]; exit }
      }
    }' "$1")"
  [ -n "$r" ] || return 1
  printf '%s\n' "$r"
}

# START_STAND_PROBE
# purpose: On a failed sign-in step tell a frozen stand from broken code before the red verdict
#   is read: probe /_matrix/client/versions a few times, no proxy, and rename the verdict
#   STAND-SLOW instead of FAIL when any answer was slow or absent. The measurement rides in the
#   platform line, next to the verdict; the verdict still counts as a red one (no rerun, the
#   run status stays FAIL).
# intent: stand_probe runs the single-try command (it prints "<code> <time>") the given number
#   of times and prints one line "SLOW:<0|1> stand:<t>s/<code> <t>s/<code> ...", the flag set
#   when a code is not 200 or a time is above the slow limit.
# context: PB_STAND_PROBE_TRIES (default 3), PB_STAND_PROBE_SLOW_S (default 2),
#   PB_STAND_PROBE_TIMEOUT (per-try seconds, default 6, used by the hook commands). Test seams:
#   PB_LINUX_PROBE_CMD / PB_WIN_PROBE_CMD replace the whole one-try command; an empty command
#   list means "cannot probe here": the hook writes "stand:unprobed" and keeps FAIL.
# END_STAND_PROBE
stand_probe() { # $@: single-try command printing "<code> <time>"; prints "SLOW:<0|1> stand:<samples>"
  local tries="${PB_STAND_PROBE_TRIES:-3}" lim="${PB_STAND_PROBE_SLOW_S:-2}" i one out="" code t slow=0
  for i in $(seq 1 "$tries"); do
    one="$("$@" 2>/dev/null)"; code="${one%% *}"; t="${one#* }"
    case "$code" in ''|*[!0-9]*) code=000; t="-" ;; esac
    case "$t" in ''|*[!0-9.eE+-]*) t="-" ;; esac
    out="$out ${t}s/$code"
    [ "$(awk -v c="$code" -v t="$t" -v lim="$lim" 'BEGIN { print (c != 200 || t + 0 > lim + 0) ? 1 : 0 }')" = 1 ] && slow=1
  done
  printf 'SLOW:%d stand:%s\n' "$slow" "$out"
}

# START_CONSOLE_FOR_SHA
# purpose: Make the peer console (bc_console) of a run come from that run's own sha.
# intent: Key = tree hash of native/ at the build tree HEAD; cache "$STATE/console/{bc_console,key}".
#   Same key: reuse. Else cargo build (PB_CONSOLE_BUILD_CMD replaces the command; persistent
#   CARGO_TARGET_DIR "$STATE/console-target" keeps rebuilds incremental) under flock. On success
#   BC_CONSOLE_BIN is exported as the cached file; on any failure it is the fixed PB_CONSOLE_BIN
#   (old behaviour) and the run is never failed. PB_CONSOLE_FROM_SHA=0 turns it all off.
# END_CONSOLE_FOR_SHA
console_for_sha() { # log dir
  [ "${PB_CONSOLE_FROM_SHA:-1}" = 1 ] || return 0
  local key cdir="$STATE/console" rc
  key="$(git -C "$WT" rev-parse "HEAD:native" 2>/dev/null)" || key=""
  if [ -z "$key" ]; then say "console: no native/ tree key, using PB_CONSOLE_BIN"; return 0; fi
  mkdir -p "$cdir" "$1"
  (
    flock 9
    if [ -x "$cdir/bc_console" ] && [ "$(cat "$cdir/key" 2>/dev/null)" = "$key" ]; then
      say "console: reused key=${key:0:12}"; exit 0
    fi
    if ( cd "$WT/native/barechat_core" && CARGO_BUILD_JOBS="${CARGO_BUILD_JOBS:-6}" CARGO_TARGET_DIR="$STATE/console-target" \
           nice -n19 ionice -c3 ${PB_CONSOLE_BUILD_CMD:-cargo build --offline --release --bin bc_console} ) > "$1/console-build.log" 2>&1 \
       && [ -f "$STATE/console-target/release/bc_console" ] \
       && cp "$STATE/console-target/release/bc_console" "$cdir/bc_console.tmp" \
       && chmod +x "$cdir/bc_console.tmp" && mv -f "$cdir/bc_console.tmp" "$cdir/bc_console"; then
      printf '%s\n' "$key" > "$cdir/key"; say "console: built key=${key:0:12}"; exit 0
    fi
    rm -f "$cdir/bc_console.tmp" "$cdir/key"
    say "console: build FAILED (see console-build.log), using PB_CONSOLE_BIN"; exit 1
  ) 9> "$STATE/console.lock"; rc=$?
  if [ "$rc" = 0 ]; then export BC_CONSOLE_BIN="$cdir/bc_console"; else export BC_CONSOLE_BIN="$CONSOLE_BIN"; fi
  return 0
}

# START_LINUX_STEP
# purpose: After the Android verdict of a sha, build the Linux bundle of the same sha, push it to
#   the spare node, run the scenario there and pull the evidence, then say one Linux line.
# intent: Off unless PB_LINUX=1. The scripts that do it are the committed ones of the tree under
#   test (tool/linux/build.sh, tool/scenario/node_cmd.sh push, run, pull). A failure of any part makes
#   the Linux line FAIL with the step named and never changes the Android verdict, the journal or
#   the return code; the function always returns 0. The node's evidence is pulled even when the
#   run was red. Logs go to <branch dir>/linux/, the line to <branch dir>/linux.line.
# context: The build is wrapped in guarded_build.sh (power canary, 80C, memory); its options come from
#   PB_LINUX_GUARD_ARGS (at least one --nvr-parent REGEX; without it the guard refuses, step guard).
#   Test seams: PB_LINUX_GUARD_CMD (replaces the wrapper, receives the build command),
#   PB_LINUX_BUILD_CMD (default `bash tool/linux/build.sh build`, run in the build
#   tree), PB_SPARE_CMD (default `bash <build tree>/tool/scenario/node_cmd.sh`: spare_node.sh's push and pull, and a run
#   that leaves nothing of a step alive on the node), PB_LINUX_BUNDLE.
#   The run is started with SPARE_MODE=${PB_SPARE_MODE:-full}: the normal full run with gates. In full
#   mode Linux counts green only when the run's GATE line says GATE=1, REPEAT>=1 and SCENARIO=OK; a
#   GATE=0 result is LINUX FAIL step=ungated. PB_SPARE_MODE=lite (manual use) keeps the short lite check
#   and its GATE=0 REPEAT=1 line. The pulled copy's path (spare_node.sh pull's own
#   "pulled: <id> -> <dest>" line) is written into the line (evidence=) and the hub note
#   (Evidence:); the GATE line's table= path is the node's wl-runs and nothing on this side keeps it.
#   STAND-SLOW: on a failed sign-in (GATE line has SCENARIO=FAIL step=login*) WL_HS_URL of
#   FR_ENV_FILE is probed on the spare node over SPARE_SSH; the measurement rides in the line
#   and any slow or absent answer renames the verdict STAND-SLOW instead of FAIL.
#   BUSY (owner 30.11: a busy screen is a yellow master, not a red one): the spare node runs one
#   scenario at a time (its .run.lock); a run refused because another run holds the lock is
#   retried every PB_LINUX_BUSY_POLL seconds (60) for up to PB_LINUX_BUSY_WAIT seconds (2400).
#   Still held then: the line is LINUX BUSY step=busy - not checked, not failed.
# END_LINUX_STEP
linux_step() { # sha branch dir task
  local sha="$1" dir="$3" task="$4" ld="$3/linux" shown="${5:-$3}/linux" step="" gate="" scn="" fed v=OK evidence="" busy="" waited=0 rrc
  [ "${PB_LINUX:-0}" = 1 ] || return 0
  mkdir -p "$ld"
  fed="${PB_SPARE_CMD:-bash $WT/tool/scenario/node_cmd.sh}"
  # the build runs inside tool/linux/guarded_build.sh: its exit 2 (canary, heat, no parent) and 4
  # (guarded processes changed) are step guard, 3 (the build itself failed) is step build
  local grc reused="" bundle="${PB_LINUX_BUNDLE:-$WT/build/linux/x64/release/bundle}"
  # the reused bundle is carried into this run; a source gone since the run was planned is built
  if [ -n "${REUSE_linux:-}" ] && [ -z "${PB_LINUX_BUNDLE:-}" ]; then
    if pkg_restore linux "$REUSE_linux" "$dir/linux-bundle"; then bundle="$dir/linux-bundle"
    else say "linux: reuse source of ${REUSE_linux:0:12} is gone: building"; REUSE_linux=""; fi
  fi
  if [ -n "${REUSE_linux:-}" ]; then
    reused=" build=reused:${REUSE_linux:0:12}"; grc=0
    echo "build reused from ${REUSE_linux:0:12} (tool/ only changed)" > "$ld/build.log"
  else
    ( cd "$WT" && export BARECHAT_CORE_STORE="$CORE_STORE_DIR" && flutter_lock ${PB_LINUX_GUARD_CMD:-bash tool/linux/guarded_build.sh $PB_LINUX_GUARD_ARGS --} ${PB_LINUX_BUILD_CMD:-bash tool/linux/build.sh build} ) > "$ld/build.log" 2>&1
    grc=$?
  fi
  # The Windows scenario's side B joins as this same sha's Linux bundle. It reads
  # this run's own hardlink copy, published here the moment the bundle exists: the
  # slot tree's build/ appears only after this lane's build (an overlay slot
  # inherits no build/ at all), and the next run of the slot overwrites the tree
  # mid-scenario. Hardlinks duplicate nothing; PB_LINUX_BUNDLE callers pass their
  # own path to the Windows step directly and need no copy.
  if [ "$grc" = 0 ] && [ -z "$reused" ] && [ -z "${PB_LINUX_BUNDLE:-}" ]; then
    rm -rf "$dir/linux-bundle"
    # A failed hardlink copy (fs.protected_hardlinks on files of another user)
    # leaves a half-made destination; the fallback starts from nothing and copies
    # the directory's CONTENTS, so the layout is linux-bundle/barechat either way.
    if ! cp -al "$WT/build/linux/x64/release/bundle" "$dir/linux-bundle" 2>/dev/null; then
      rm -rf "$dir/linux-bundle"
      if ! { mkdir -p "$dir/linux-bundle" && cp -a "$WT/build/linux/x64/release/bundle/." "$dir/linux-bundle/"; }; then
        rm -rf "$dir/linux-bundle"
        say "linux: side-B bundle copy failed; the Windows scenario falls back to the slot tree"
      fi
    fi
  fi
  if [ "$grc" = 0 ] && [ -z "$reused" ]; then
    pkg_built linux "$sha" "${PB_LINUX_BUNDLE:-$dir/linux-bundle}"
  fi
  : > "$dir/linux.built"   # built (or not) and copied out: the tail lane may start
# ── ПИН ПРОВАЛИВШЕГОСЯ ПРОГОНА (24.11) ───────────────────────────────
# Вердикт ссылался на table=/var/tmp/wl-runs/scn-…/steps.tsv, а ротация
# (SPARE_KEEP_RUNS=5) уже снесла каталог: причину FAIL негде прочитать.
# Теперь любой вердикт FAIL с именем прогона ДОПИСЫВАЕТ его в пин-файл,
# который читает ротация spare_node.sh, и прогон живёт
# до ручной чистки. Идемпотентно: повторной строки не будет.
pb_pin_run() {  # $1 = имя прогона scn-…
  [ -n "$1" ] || return 0
  _pf="${PB_PIN_FILE:-/var/lib/fleet/state/pinned-runs.txt}"
  mkdir -p "$(dirname "$_pf")" 2>/dev/null || return 0
  grep -qxF -- "$1" "$_pf" 2>/dev/null && return 0
  # Отказ записи молчал (26.11: файл root:root 644, агент — append denied),
  # и защита прогона не включалась ни разу: отказ виден в журнале.
  if ! printf '%s\n' "$1" >> "$_pf" 2>/dev/null; then
    printf '%s\tpin-fail\t%s\t%s\n' "$(now)" "$_pf" "append denied" \
      | jappend 2>/dev/null || :
  fi
}

  # the spare node runs one scenario at a time: our own parallel runs queue here (a blocking lane) so the
  # node's .run.lock BUSY wait below is only for runs that are not ours
  local lanerr=""
  # the console of this sha is built before the lane, so a rebuild never holds the spare node
  [ "$grc" != 0 ] || console_for_sha "$ld"
  if [ "$grc" = 0 ]; then
    supersede_stage linux "$ld/lane.log" && return 76
    lane_acquire linux-node "$STATE/linux-node.lock" "" && say "LANE linux-node: waited ${LANE_WAITED}s ${sha:0:12}"
    echo "STAGE linux waited ${LANE_WAITED}s for linux-node" > "$ld/lane.log"
    if supersede_stage linux "$ld/lane.log"; then lane_release linux-node; return 76; fi
  fi
  if [ "$grc" = 2 ] || [ "$grc" = 4 ]; then step=guard
  elif [ "$grc" != 0 ]; then step=build
  elif ! ( cd "$WT" && SPARE_BUNDLE="$bundle" $fed push "$sha" ) > "$ld/push.log" 2>&1; then step=push
  else
    while :; do
      ( cd "$WT" && SPARE_MODE="${PB_SPARE_MODE:-full}" $fed run "$sha" ) > "$ld/run.out" 2> "$ld/run.err"; rrc=$?
      # the node refused only because another run holds its lock: wait for the screen, do not fail
      { [ "$rrc" != 0 ] && grep -q 'another run is active on the node' "$ld/run.err" 2>/dev/null; } || break
      [ "$waited" -lt "${PB_LINUX_BUSY_WAIT:-2400}" ] || { busy=1; break; }
      sleep "${PB_LINUX_BUSY_POLL:-60}"; waited=$((waited + ${PB_LINUX_BUSY_POLL:-60}))
    done
    if [ -n "$busy" ]; then step=busy; elif [ "$rrc" != 0 ]; then step=run; fi
    gate="$(grep '^GATE=' "$ld/run.out" 2>/dev/null | tail -1)"
    [ -z "$busy" ] || gate="node busy: another run held the lock for ${waited}s"
    [ -n "$gate" ] || { [ -n "$step" ] || step=run; }
    scn="$(printf '%s' "$gate" | sed -n 's#.*table=.*/\(scn-[A-Za-z0-9_.-]*\)/steps\.tsv.*#\1#p')"
    if [ -n "$busy" ]; then :
    elif [ -n "$scn" ]; then
      ( cd "$WT" && $fed pull "$scn" ) > "$ld/pull.log" 2>&1 || { [ -n "$step" ] || step=pull; }
      # The pull's own "pulled: <id> -> <dest>" line names the copy the analysis
      # must read: the GATE line's table= path is the node's wl-runs, which
      # nothing on this side keeps (26.11+, seen 28.11: a red verdict sent the
      # reader to the node path and the run read as erased).
      evidence="$(sed -n 's/^pulled: [^ ]* -> //p' "$ld/pull.log" 2>/dev/null | tail -1)"
    elif [ -z "$step" ]; then step=pull; fi
    if [ -z "$step" ] && [ "${PB_SPARE_MODE:-full}" = full ]; then
      case "$gate" in
        "GATE=1 REPEAT="[1-9]*" SCENARIO=OK"*) ;;
        *) step=ungated ;;
      esac
    fi
  fi
  lane_release linux-node
  if [ "$step" = busy ]; then v=BUSY; elif [ -n "$step" ]; then v=FAIL; fi
  # START_STAND_PROBE_LINUX
  local probe="" ; local -a pc=()
  if [ "$v" = FAIL ] && printf '%s' "$gate" | grep -q 'SCENARIO=FAIL step=login'; then
    if [ -n "${PB_LINUX_PROBE_CMD:-}" ]; then pc=(${PB_LINUX_PROBE_CMD})
    elif [ -n "${SPARE_SSH:-}" ] && [ -n "${FR_ENV_FILE:-}" ]; then
      pc=($SPARE_SSH "set -a; . '$FR_ENV_FILE' 2>/dev/null; set +a; curl --noproxy '*' -sS -o /dev/null --max-time ${PB_STAND_PROBE_TIMEOUT:-6} -w '%{http_code} %{time_total}' \"\$WL_HS_URL/_matrix/client/versions\"")
    fi
    if [ "${#pc[@]}" -gt 0 ]; then
      local prow; prow="$(stand_probe "${pc[@]}")"
      case "$prow" in SLOW:1*) v=STAND-SLOW ;; esac
      probe="stand:${prow#* stand:}"
    else
      probe="stand:unprobed"
    fi
  fi
  # END_STAND_PROBE_LINUX
  # A guard refusal or a failed build exits before the scenario, so no GATE line
  # exists and the bare stub hid why the step never ran; the reason sits in the
  # build log. Quote it the way the Windows step already quotes its log.
  if [ -z "$gate" ]; then
    case "$step" in
      guard) gate="$(grep -E 'guarded_build: (REFUSED|RED)' "$ld/build.log" 2>/dev/null | tail -1)" ;;
      build) gate="$(tail -1 "$ld/build.log" 2>/dev/null)" ;;
    esac
    [ -z "$gate" ] || gate="$(printf '%s' "$gate" | tr -d '\n\t' | cutc 160)"
  fi
  printf 'LINUX %s step=%s %s%s%s%s\n' "$v" "${step:--}" "${gate:-no GATE line}" "${probe:+ $probe}" "${evidence:+ evidence=$evidence}" "$reused" > "$dir/linux.line"
  # FAIL or STAND-SLOW with a known run: pin it so rotation does not eat the evidence
  case "$v" in FAIL|STAND-SLOW) pb_pin_run "$scn" || : ;; esac
  say "LINUX $v ${sha:0:12} step=${step:--}"
  printf 'NOTE: #%s push_build linux %s: %s (step: %s) %s. Log: %s%s\n' "$task" "${sha:0:12}" "$v" "${step:--}" "${gate:-no GATE line}" "$shown" "${evidence:+ Evidence: $evidence}" | hub_say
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
#   then the guest agent service QEMU-GA is restarted (tool/push_build/guest_agent_restart.py: the
#   agent process is ended and the guest's service manager starts it again by its own failure
#   action), so no file handle an earlier, killed run left open in the agent survives into this
#   stage (12.12: a core DLL held by such a handle for four runs made every prune FAIL); a failed
#   restart is step=agent-restart and nothing else runs on the guest;
#   the guest's own old build directories are pruned by tool/windows/guest_retention.py --apply
#   (exact paths, only C:\bc-* and Temp\bc-guest\input*, plus old per-source-id cores under
#   C:\bc-store\core\<target> (newest 3 per target stay); bc-gb/bc-store and the other permanent dirs
#   kept), also when the app build is reused (only the build itself is skipped); a prune failure is
#   named in the line (prune=FAIL; exit 2 = only sharing violations, prune=SKIPPED) and a FAIL
#   makes the line FAIL step=prune once build and scenario passed (the guest's leftovers then pile
#   up run after run: 3.8 k files in its tmp by 12.12 while every line said OK); then
#   tool/push_build/guest_pub_seed.py sends the guest the hosted packages of pubspec.lock it lacks (log
#   pubseed.log, non-fatal; only on a real guest build or with PB_WIN_PUBSEED_CMD), then
#   tool/windows/guest_release.py builds, packages and verifies the zip. After an OK build the guest
#   scenario (tool/windows/stand_scenario.py, seam PB_WIN_SCENARIO_CMD) runs; its SCENARIO line goes into
#   the line (scenario=OK steps=N/M; FAIL names its step; no SCENARIO line = step=scenario-noline). After
#   a green scenario the desktop exit guard (tool/scenario/desktop_exit_guard.py, seam
#   PB_WIN_EXIT_GUARD_CMD replaces the program; the step appends --exe/--exit-timeout/--rounds)
#   relaunches the app twice and requires each close to end the process within --exit-timeout;
#   a non-zero guard is step=exit-guard with its verdict line as the reason. A failure never changes the Android
#   verdict, the journal or the Linux line; the function always returns 0.
# context: BC_GUEST_DOMAIN must be in the environment (see guest_agent.py), else step=guest.
#   PB_WIN_HOMESERVER: homeserver URL as the guest reaches it (STAND_HOMESERVER of the Windows scenario).
#   Test seams: PB_WIN_PING_CMD, PB_WIN_AGENT_RESTART_CMD, PB_WIN_RETENTION_CMD, PB_WIN_PUBSEED_CMD, PB_WIN_BUILD_CMD, PB_WIN_SCREEN_CMD, PB_WIN_RESET_CMD, PB_WIN_SCENARIO_CMD, PB_WIN_EXIT_GUARD_CMD (each runs in the build tree),
#   PB_WIN_TIMEOUT (build seconds, default 6000). Logs in <branch dir>/windows/, line in windows.line.
#   STAND-SLOW: on a failed sign-in (step=login/login_a) PB_WIN_HOMESERVER is probed from this
#   host (/_matrix/client/versions x3, no proxy); the measurement rides in the line and any slow
#   or absent answer renames the verdict STAND-SLOW instead of FAIL (still a red verdict).
#   BUSY "stand silent": the guest did not answer (win_silent) - neither red nor green (YELLOW).
#   BUSY "stand not ready": a preparation step failed with the scenario's "env:" (win_prep_env).
# END_WINDOWS_STEP
win_ping() {
  if [ -n "${PB_WIN_PING_CMD:-}" ]; then $PB_WIN_PING_CMD; return $?; fi
  [ -n "${BC_GUEST_DOMAIN:-}" ] || { echo "BC_GUEST_DOMAIN is not set"; return 1; }
  timeout 60 python3 -c "import sys; sys.path.insert(0, 'tool/windows'); import guest_agent as G; G.agent({'execute': 'guest-ping'}, timeout=30)"
}
# START_WIN_SILENT
# purpose: rc 0 when the text carries the guest agent's own "no answer" error: the stand did not
#   answer, so what it was asked to check was not checked.
# intent: the one place that reads that error. tool/windows/guest_agent.py has no result code of
#   its own for a silent agent, so the marks are the ones it retries on, as virsh words them. Such a
#   stage is neither red (the tree was not shown broken) nor green: WINDOWS BUSY "stand silent".
# END_WIN_SILENT
win_silent() {
  printf '%s\n' "$1" | grep -qE 'qemu-agent-command: .*(not responding|not available for now)|guest agent did not answer guest-ping'
}
# START_WIN_PREP_ENV
# purpose: rc 0 when the SCENARIO line says a step that only prepares the guest failed on the
#   guest's own state: nothing of the app was checked.
# intent: the scenario marks such a fault itself, with a reason starting "env:" (stand_scenario.py);
#   only its preparation steps count, and a line that also names other failed steps stays red.
# END_WIN_PREP_ENV
win_prep_env() {
  case "$1" in
    *" other_failed="*) return 1 ;;
    "SCENARIO: FAIL step=keep_awake env: "*|"SCENARIO: FAIL step=reset_app env: "*|"SCENARIO: FAIL step=stand_reach env: "*) return 0 ;;
  esac
  return 1
}
windows_step() { # sha branch dir task
  local sha="$1" dir="$3" task="$4" wd="$3/windows" shown="${5:-$3}/windows" scn sline step="" reason="" prune=ok wipe=ok last="" v=OK rc=0 reused=""
  local bsrc bw=0
  [ "${PB_WINDOWS:-0}" = 1 ] || return 0
  mkdir -p "$wd"
  # the peer console of this sha, as the Android and Linux lanes get it (cached by native/ tree key; the
  # scenario below hands it to stand_scenario.py as BC_CONSOLE_BIN). Built before the lane so a rebuild never holds the guest.
  console_for_sha "$wd"
  # the single guest: one Windows stage at a time over all runs. Waiting is not part of any timeout below.
  supersede_stage windows "$wd/lane.log" && return 76
  lane_acquire windows-guest "$STATE/windows-guest.lock" ""
  echo "STAGE windows waited ${LANE_WAITED}s for windows-guest" > "$wd/lane.log"; say "LANE windows-guest: waited ${LANE_WAITED}s ${sha:0:12}"
  if supersede_stage windows "$wd/lane.log"; then lane_release windows-guest; return 76; fi
  # the guest build of an earlier run may have replaced the one this run planned to reuse: decide again now
  REUSE_windows="$(reuse_sha windows "$sha" "$dir")"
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
  # The agent restart is host harness, not part of the commit under test: it runs from this
  # script's own checkout. The tree under test may predate the helper (a master rerun with a
  # newer harness), and a missing file there failed every Windows stage at agent-restart.
  elif ! ( cd "$WT" && ${PB_WIN_AGENT_RESTART_CMD:-timeout 300 python3 "${SELF%/*}/guest_agent_restart.py"} ) > "$wd/agent-restart.log" 2>&1; then
    step=agent-restart; reason="$(grep -E '^(OK|FAIL) guest_agent_restart' "$wd/agent-restart.log" | tail -1 | tr -d '\n\t' | cutc 160)"; reason="${reason:-agent restart failed, see agent-restart.log}"
  else
    # The marker says which commit was built; the guest must still hold that bundle to reuse it.
    if [ -n "${REUSE_windows:-}" ] && ! ( cd "$WT" && ${PB_WIN_BUNDLE_CHECK_CMD:-win_bundle_present} ) > "$wd/bundle.log" 2>&1; then
      say "WINDOWS reuse of ${REUSE_windows:0:12} refused: bundle not in the guest ($(tail -1 "$wd/bundle.log" | tr -d '\n\t' | cutc 120))"
      REUSE_windows=""
    fi
    if [ -n "${REUSE_windows:-}" ] && ! pkg_restore windows "$REUSE_windows" "$wd/release"; then
      say "WINDOWS reuse of ${REUSE_windows:0:12} refused: its package is gone"
      REUSE_windows=""
    fi
    if [ -n "${REUSE_windows:-}" ]; then
      reused=" build=reused:${REUSE_windows:0:12}"
      echo "build reused from ${REUSE_windows:0:12} (tool/ only changed)" > "$wd/build.log"
    fi
    # A reused app build still needs the guest's input* leftovers from earlier runs removed.
    win_reclaim_stale "$wd/lane.log"
    # Remove one-off throwaway tree copies on E: (bc-guard-*/bc-p2-*/bcNNN) before build/retention.
    # They fill the disk (class: no ceiling, no creator cleanup) and break file generation. ewdk/bc-guest/bc-gb untouched.
    # Policy (win_disk_sweep_guest): exit 2 = leftovers the OS kept, E: still has room to build: a skip like
    # prune=SKIPPED, not a red step; any other non-zero = the sweep could not make room (or could not measure it).
    local sweep=ok
    if [ -n "${PB_WIN_DISK_SWEEP_CMD:-}" ] || [ -n "${BC_GUEST_DOMAIN:-}" ]; then
      ( cd "$WT" && ${PB_WIN_DISK_SWEEP_CMD:-win_disk_sweep_guest} ) > "$wd/disk-sweep.log" 2>&1; rc=$?
      case $rc in 0) ;; 2) sweep=skipped ;; *) sweep=FAIL ;; esac
    else
      echo "disk sweep skipped (no guest domain)" > "$wd/disk-sweep.log"
    fi
  ( cd "$WT" && ${PB_WIN_RETENTION_CMD:-python3 tool/windows/guest_retention.py --candidate bc-gb --state $STATE/windows-retention-locks.json --apply} ) > "$wd/retention.log" 2>&1; rc=$?
    case $rc in 0) ;; 2) prune=SKIPPED ;; *) prune=FAIL ;; esac
    if [ -z "${REUSE_windows:-}" ]; then
      # A build rewrites the guest's E:\bc-gb, so until it succeeds there is no reusable build
      # there: a red build (of any line) leaves a half-built bundle, and a later tool/-only
      # commit must not reuse it (13.12: barechat.exe "does not exist in the guest").
      rm -f "$STATE/built.windows"
      # Wipe the half-built bundle before the guest flutter_build, so an incremental build cannot
      # reuse a stale app.so. Only when building: a reused build IS that bundle. Non-fatal: a
      # failed wipe is named (wipe=FAIL) but the build still runs.
      ( cd "$WT" && ${PB_WIN_WIPE_CMD:-win_wipe_guest} ) > "$wd/wipe.log" 2>&1; rc=$?
      case $rc in 0) ;; *) wipe=FAIL ;; esac
      # The guest has no network and resolves with `pub get --offline`: a package the lock gained
      # since the last guest build is sent from the host pub cache first (guest_pub_seed.py), or
      # every Windows build fails in seconds with "could not find package ... in cache" (14.12,
      # rfw). Host harness like the agent restart: it runs from this script's checkout. Only on a
      # real guest build (PB_WIN_BUILD_CMD unset) or with its own seam, so tests never reach a guest.
      # Non-fatal: a FAIL is logged and the build then names the package itself.
      if [ -n "${PB_WIN_PUBSEED_CMD:-}" ] || [ -z "${PB_WIN_BUILD_CMD:-}" ]; then
        ( cd "$WT" && ${PB_WIN_PUBSEED_CMD:-timeout 900 python3 ${PB_PUBSEED_HELPER:-${SELF%/*}/guest_pub_seed.py} --lock pubspec.lock} ) > "$wd/pubseed.log" 2>&1
        say "WINDOWS pubseed: $(tail -1 "$wd/pubseed.log" | tr -d '\n\t' | cutc 160)"
      fi
      if ( cd "$WT" && BARECHAT_CORE_STORE="$CORE_STORE_DIR" PB_WIN_OUT="$wd/release" timeout "${PB_WIN_TIMEOUT:-6000}" ${PB_WIN_BUILD_CMD:-python3 tool/windows/guest_release.py --repo $CANON --rev $sha --core-store $CORE_STORE_DIR --out $wd/release} ) > "$wd/build.log" 2>&1; then
        pkg_built windows "$sha" "$wd/release"
      else
        step=build; reason="$(tail -1 "$wd/build.log" | tr -d '\n\t' | cutc 160)"
      fi
    fi
    last="$(tail -1 "$wd/build.log" 2>/dev/null | tr -d '\n\t' | cutc 160)"
  fi
  # the guest's screen before the scenario sees it, after the build: the guest may have rebooted meanwhile
  if [ -z "$step" ] && { [ -n "${PB_WIN_SCREEN_CMD:-}" ] || [ -n "${BC_GUEST_DOMAIN:-}" ]; }; then
    if ! ( cd "$WT" && ${PB_WIN_SCREEN_CMD:-win_screen_ensure} ) > "$wd/screen.log" 2>&1; then
      step=screen; reason="$(tail -1 "$wd/screen.log" | tr -d '\n\t' | cutc 300)"
    fi
  fi
  scn=none
  if [ -z "$step" ]; then
    # side B joins as this sha's Linux bundle: this run's own copy when the Linux
    # lane has published it ($dir/linux-bundle), else the slot-tree path as before.
    # The bounded wait sits here, after the guest build and before the scenario: only
    # the scenario needs side B, so a Linux build still running no longer holds the
    # Windows build back (the two overlap instead of following one another). No bundle
    # after the cap: the scenario runs as it always did and b_join names what it finds.
    bsrc="$dir/linux-bundle"
    if [ ! -d "$bsrc" ] && [ -z "${PB_LINUX_BUNDLE:-}" ] && [ "${PB_LINUX:-0}" = 1 ]; then
      local nap_ms=0 bw0=$SECONDS
      while [ ! -d "$bsrc" ] && [ ! -f "$dir/linux.line" ] \
            && [ "$((SECONDS - bw0))" -lt "${PB_WIN_BUNDLE_WAIT:-2400}" ]; do
        if [ -n "${PB_WIN_BUNDLE_POLL:-}" ]; then sleep "$PB_WIN_BUNDLE_POLL" 9>&-; else poll_nap 2000; fi
      done
      bw=$((SECONDS - bw0))
      [ -d "$bsrc" ] || say "windows: no side-B bundle after ${bw}s; scenario keeps the slot-tree path"
    fi
    [ -d "$bsrc" ] || bsrc="${PB_LINUX_BUNDLE:-$WT/build/linux/x64/release/bundle}"
    # An app that has never run (win_reset_app_data). A folder that stays is the guest's fault, not the
    # build's: the scenario does not run, and the row reads "stand not ready" (win_prep_env).
    if { [ -n "${PB_WIN_RESET_CMD:-}" ] || [ -n "${BC_GUEST_DOMAIN:-}" ]; } \
       && ! ( cd "$WT" && ${PB_WIN_RESET_CMD:-win_reset_app_data} ) > "$wd/app-reset.log" 2>&1; then
      step=reset_app
      sline="SCENARIO: FAIL step=reset_app env: $(tail -1 "$wd/app-reset.log" | tr -d '\r\n\t' | cutc 160)"
      reason="$sline"
    fi
  fi
  if [ -z "$step" ]; then
    # the scenario on the release just built, as Android's phase_scenario does: one SCENARIO line decides
    local wt0=$SECONDS
    ( cd "$WT" && STAND_HOMESERVER="${PB_WIN_HOMESERVER:-${PB_HOMESERVER:-}}" STAND_ACCOUNTS_FILE="$STAND_ACCOUNTS_FILE" STAND_OUT="$wd/scn" \
        BARECHAT_HS_SECOND="$HOMESERVER_B" WL_USER_B="$USER_B" \
        STAND_LINUX_BUNDLE="$bsrc" BC_CONSOLE_BIN="${BC_CONSOLE_BIN:-$CONSOLE_BIN}" STAND_WIN_EXE_DIR="${PB_WIN_EXE_DIR:-E:\bc-gb\build\windows\x64\runner\Release}" \
        SCENARIO_ROOM_PRECHECK="${SCENARIO_ROOM_PRECHECK:-1}" \
        WL_SEMANTICS_REGISTRY_WAIT="${WL_SEMANTICS_REGISTRY_WAIT:-10}" \
        timeout 3600 ${PB_WIN_SCENARIO_CMD:-python3 tool/windows/stand_scenario.py} ) > "$wd/scenario.log" 2>&1; rc=$?
    scenario_budget_note "$wd/scenario.log" $((SECONDS - wt0)) 3600
    sline="$(grep -E '^SCENARIO:' "$wd/scenario.log" | tail -1)"
    case "$sline" in
      "SCENARIO: OK"*) if [ "$rc" = 0 ]; then scn="OK $(printf '%s' "$sline" | grep -oE 'steps=[0-9/]+' | head -1)"; else step=scenario-rc; scn=FAIL; reason="scenario rc=$rc: $sline"; fi ;;
      "SCENARIO: FAIL"*) step="$(printf '%s' "$sline" | sed -nE 's/.* step=([^ ]+).*/\1/p')"; step="$(clean_step "$step")"; step="${step:-scenario}"; scn=FAIL; reason="$(printf '%s' "$sline" | tr -d '\t' | cutc 160)" ;;
      *) step=scenario-noline; scn=FAIL; reason="no SCENARIO line (rc=$rc)" ;;
    esac
  fi
  # The desktop exit guard on the release the scenario just drove: after a relaunch that
  # restores the session, closing the window must end the process within --exit-timeout.
  # A non-zero guard is a red step; its verdict line is the reason, never silenced.
  if [ -z "$step" ]; then
    local win_exe="${PB_WIN_EXE_DIR:-E:\bc-gb\build\windows\x64\runner\Release}\\barechat.exe"
    ( cd "$WT" && timeout "${PB_WIN_EXIT_GUARD_TIMEOUT:-600}" \
        ${PB_WIN_EXIT_GUARD_CMD:-python3 tool/scenario/desktop_exit_guard.py} \
        --exe "$win_exe" --exit-timeout 30 --rounds 2 ) > "$wd/exit-guard.log" 2>&1; rc=$?
    if [ "$rc" -ne 0 ]; then
      step=exit-guard; reason="$(grep -E '^EXIT-GUARD' "$wd/exit-guard.log" | tail -1 | tr -d '\n\t' | cutc 160)"
      reason="${reason:-exit guard failed rc=$rc, see exit-guard.log}"
    fi
  fi
  if [ -z "$step" ] && [ "$prune" = FAIL ]; then
    step=prune; reason="$(grep -E '^FAIL' "$wd/retention.log" | tail -1 | tr -d '\n\t' | cutc 160)"; reason="${reason:-prune failed, see retention.log}"
  fi
  if [ -z "$step" ] && [ "$wipe" = FAIL ]; then
    step=wipe; reason="$(tail -1 "$wd/wipe.log" | tr -d '\n\t' | cutc 160)"; reason="${reason:-wipe failed, see wipe.log}"
  fi
  if [ -z "$step" ] && [ "${sweep:-ok}" = FAIL ]; then
    step=disk-sweep; reason="$(tail -1 "$wd/disk-sweep.log" | tr -d '\n\t' | cutc 160)"; reason="${reason:-disk sweep failed, see disk-sweep.log}"
  fi
  [ -z "$step" ] || v=FAIL
  # START_STAND_PROBE_WINDOWS
  local probe="" ; local -a pc=()
  if [ "$v" = FAIL ] && case "$step" in login|login_a) true ;; *) false ;; esac; then
    if [ -n "${PB_WIN_PROBE_CMD:-}" ]; then pc=(${PB_WIN_PROBE_CMD})
    elif [ -n "${PB_WIN_HOMESERVER:-${PB_HOMESERVER:-}}" ]; then
      pc=(curl --noproxy '*' -sS -o /dev/null --max-time ${PB_STAND_PROBE_TIMEOUT:-6} -w '%{http_code} %{time_total}' "${PB_WIN_HOMESERVER:-${PB_HOMESERVER:-}}/_matrix/client/versions")
    fi
    if [ "${#pc[@]}" -gt 0 ]; then
      local prow; prow="$(stand_probe "${pc[@]}")"
      case "$prow" in SLOW:1*) v=STAND-SLOW ;; esac
      probe="stand:${prow#* stand:}"
    else
      probe="stand:unprobed"   # no address: FAIL stays, a dead URL must not read as a slow stand
    fi
    reason="$reason $probe"
  fi
  # END_STAND_PROBE_WINDOWS
  # START_SILENT_WINDOWS
  # A silent guest: the ping at the start got no answer (a missing BC_GUEST_DOMAIN is our own
  # configuration and stays red), the failing step ended on the agent's silence, or a passing
  # scenario skipped steps because of it.
  local silent="" skipsil=""
  if [ "$step" = guest ] && [ -n "${PB_WIN_PING_CMD:-}${BC_GUEST_DOMAIN:-}" ]; then silent=1
  elif [ "$v" != OK ] && win_silent "$reason"; then silent=1
  elif [ "$v" = OK ] && skipsil="$(grep -E '^SKIP ' "$wd/scenario.log" 2>/dev/null)" && win_silent "$skipsil"; then
    silent=1; step=scenario-skip; reason="guest stopped answering, steps skipped"
  fi
  [ -z "$silent" ] || { v=BUSY; reason="stand silent: $reason"; }
  # END_SILENT_WINDOWS
  [ "$v" != FAIL ] || ! win_prep_env "${sline:-}" || { v=BUSY; reason="stand not ready: $reason"; }
  printf 'WINDOWS %s step=%s prune=%s wipe=%s scenario=%s %s%s\n' "$v" "${step:--}" "$prune" "$wipe" "$scn" "${reason:-$last}" "$reused" > "$dir/windows.line"
  win_reclaim_stale "$wd/lane.log"
  lane_release windows-guest
  say "WINDOWS $v ${sha:0:12} step=${step:--} prune=$prune wipe=$wipe sweep=${sweep:-ok}"
  printf 'NOTE: #%s push_build windows %s: %s (step: %s, prune: %s, scenario: %s) %s. Log: %s\n' "$task" "${sha:0:12}" "$v" "${step:--}" "$prune" "$scn" "${reason:-$last}" "$shown" | hub_say
  return 0
}

# START_HEADLESS_STEP
# purpose: Run the headless gate (scripts/headless_gate.sh, no display, no OCR) for the sha just judged
#   and write one row to <branch dir>/headless.line. Logs go to <branch dir>/headless/.
# intent: Informational fourth row; it never changes the run verdict. Runs in tail_lane beside the platform stages,
#   so it never overlaps the stand scenarios. `off` when it could not run (PB_HEADLESS=0, gate script
#   missing, exit 2); FAIL on exit 1 or on timeout (PB_HEADLESS_TIMEOUT, default 5400 s).
#   The budget follows the measured parts plus a quarter: on 20.12 the core lib suite (810
#   tests, one thread) ran 3048 s for 752 of them under host load (about 3300 s for all), and
#   the app, console and build parts took 876 s before the first test: 4180 s measured, +1/4 =
#   5225 s, rounded up; 3900 s cut a loaded run that was still progressing.
#   --core console only when BC_CONSOLE_BIN is an executable. PB_HEADLESS_CMD replaces the gate (tests).
# END_HEADLESS_STEP
headless_step() { # dir
  local dir="$1" hd="$1/headless" gate="${PB_HEADLESS_CMD:-scripts/headless_gate.sh}" rc=0 last="" args=() v
  local budget="${PB_HEADLESS_TIMEOUT:-5400}"
  rm -f "$dir/headless.line"
  [ "${PB_HEADLESS:-1}" = 1 ] || { printf 'HEADLESS off step=- disabled (PB_HEADLESS=0)\n' > "$dir/headless.line"; return 0; }
  mkdir -p "$hd"
  if [ -z "${PB_HEADLESS_CMD:-}" ] && [ ! -x "$WT/$gate" ]; then
    printf 'HEADLESS off step=- gate script missing\n' > "$dir/headless.line"; return 0
  fi
  console_for_sha "$hd"
  # --core console is self-contained (scripts/headless_gate.sh run_console_selfcontained): it raises
  # its own matrix-hs on 127.0.0.1 and registers two fresh users, so it needs only the console binary.
  # It used to need the stand env (BARECHAT_HS, WL_USER_A/B) as well; without that env every run gave
  # core=skip and the console part never ran. --app run keeps the app part, which --core console
  # alone turns off.
  if [ -n "${BC_CONSOLE_BIN:-}" ] && [ -x "${BC_CONSOLE_BIN}" ]; then
    args=(--core console --app run)
  fi
  # one gate at a time over all runs (wait is outside its timeout)
  lane_acquire headless "$STATE/headless.lock" ""
  echo "STAGE headless waited ${LANE_WAITED}s for headless" > "$hd/lane.log"
  ( cd "$WT" && HG_OUT="$hd" flutter_lock timeout "$budget" $gate "${args[@]}" ) > "$hd/gate.out" 2> "$hd/gate.err" < /dev/null; rc=$?
  lane_release headless
  last="$(grep -v '^[[:space:]]*$' "$hd/gate.out" 2>/dev/null | tail -n 1 | tr -d '\t' | cutc 300)"
  case $rc in
    0) v=OK; [ -n "$last" ] || last="gate exit 0, no output" ;;
    124) v=FAIL; last="timeout after ${budget}s${last:+ ($last)}" ;;
    2) v=off; last="gate could not run (exit 2): ${last:-$(tail -n 1 "$hd/gate.err" 2>/dev/null | cutc 200)}" ;;
    *) v=FAIL; [ -n "$last" ] || last="gate exit $rc, no output" ;;
  esac
  printf 'HEADLESS %s step=- %s\n' "$v" "$last" > "$dir/headless.line"
}

# START_HUB_FIXTURE_STEP
# purpose: Run the self-contained hub fixtures of the tree under test with the bc_console built
#   from this run's sha, and write one HUBFIXTURE row to <branch dir>/hubfixture.line. Logs go
#   to <branch dir>/hubfixture/.
# intent: The nine generated *.hub.g.tsv step tables are otherwise never executed: the headless
#   gate (scripts/headless_gate.sh) and the widget test (test/barechat/schema_scenarios_test.dart)
#   run only *.headless.g.tsv. Each fixture seeds a fresh temp hub with the console's hub-local commands, runs the
#   whole scenario set through bc_console, exports the store and compares client view against
#   store with verify_kconfig.py. A fixture that fails, or a run with fewer than nine distinct
#   .hub.g.tsv tables executed, fails the build: a green row is proof the scenarios ran.
#   After them one_store.sh checks that the data is kept once: the hub's text only in the
#   hub folder, a room's only outside it; it starts a homeserver of its own.
# context: Runs in tail_lane beside the platform stages, next to headless_step. console_for_sha supplies this
#   run's own console (PB_CONSOLE_FROM_SHA=0 keeps the old fixed one); every fixture creates and
#   removes only its own temp hub directory - no shared stand, no permanent account. Only
#   one_store.sh needs a homeserver binary, and without one it fails, never passes.
#   PB_HUBFIXTURE_CMD replaces the fixture command (tests); PB_HUBFIXTURE=0 disables the stage;
#   PB_HUBFIXTURE_TIMEOUT bounds one fixture (default 900 s). A tree without the fixtures leaves
#   the row off, never a false green.
# END_HUB_FIXTURE_STEP
hub_fixture_step() { # dir
  local dir="$1" hd="$1/hubfixture" rc=0 last="" v config ok=1 tree one=""
  rm -f "$dir/hubfixture.line"
  [ "${PB_HUBFIXTURE:-1}" = 1 ] || { printf 'HUBFIXTURE off step=- disabled (PB_HUBFIXTURE=0)\n' > "$dir/hubfixture.line"; return 0; }
  mkdir -p "$hd"
  if [ -z "${PB_HUBFIXTURE_CMD:-}" ] && [ ! -f "$WT/tool/scenario/hub_fixtures/k3.sh" ]; then
    printf 'HUBFIXTURE off step=- no hub fixtures in this tree\n' > "$dir/hubfixture.line"; return 0
  fi
  console_for_sha "$hd"
  if [ -z "${PB_HUBFIXTURE_CMD:-}" ]; then mkdir -p "$hd/artifacts"; fi
  for config in k1 k2 k3 k4; do
    if [ -n "${PB_HUBFIXTURE_CMD:-}" ]; then
      ( cd "$WT" && bash -c "$PB_HUBFIXTURE_CMD" "$config" ) > "$hd/$config.log" 2>&1
    else
      # keep the fixture's temp dir until its two artefacts have been gathered below
      ( cd "$WT" && env "${config^^}_KEEP=1" timeout "${PB_HUBFIXTURE_TIMEOUT:-900}" bash "tool/scenario/hub_fixtures/$config.sh" ) > "$hd/$config.log" 2>&1
    fi
    rc=$?
    if [ "$rc" -ne 0 ]; then
      ok=0
      last="$config: $(grep -E 'FAIL|divergence|red:|fixture:' "$hd/$config.log" 2>/dev/null | tail -1 | cut -c1-200)"
      [ -n "$last" ] || last="$config: exit $rc, no verdict line"
      break
    fi
    # Keep each fixture's two artefacts until all configs ran: verify_kconfig compares
    # K1-K4 with its own parsers after the fixtures tore their temp hubs down.
    if [ -z "${PB_HUBFIXTURE_CMD:-}" ]; then
      tree="$(grep -m1 '^tree: ' "$hd/$config.log" | cut -d' ' -f2)"
      if [ -z "$tree" ] || [ ! -f "$tree" ] || [ ! -f "${tree%/*}/hub-$config.tsv" ]; then
        ok=0; last="$config: no artefacts to verify"; break
      fi
      cp "$tree" "$hd/artifacts/tree-$config.txt" || { ok=0; last="$config: cannot keep tree artefact"; break; }
      cp "${tree%/*}/hub-$config.tsv" "$hd/artifacts/hub-$config.tsv" || { ok=0; last="$config: cannot keep hub artefact"; break; }
      case "${tree%/*}" in
        "${TMPDIR:-/tmp}"/*|/tmp/*|/var/tmp/*) rm -rf -- "${tree%/*}" ;;
      esac
    fi
  done
  if [ "$ok" = 1 ] && { [ -n "${PB_HUBFIXTURE_CMD:-}" ] || [ -f "$WT/tool/scenario/hub_fixtures/one_store.sh" ]; }; then
    if [ -n "${PB_HUBFIXTURE_CMD:-}" ]; then
      ( cd "$WT" && bash -c "$PB_HUBFIXTURE_CMD" one_store ) > "$hd/one_store.log" 2>&1
    else
      ( cd "$WT" && timeout "${PB_HUBFIXTURE_TIMEOUT:-900}" bash tool/scenario/hub_fixtures/one_store.sh ) > "$hd/one_store.log" 2>&1
    fi
    rc=$?
    if [ "$rc" -eq 0 ]; then
      one=" one_store=OK"
    else
      ok=0
      last="one_store: $(grep -m1 -E '^red:|fixture:|negative:' "$hd/one_store.log" 2>/dev/null | cut -c1-200)"
      [ "$last" != "one_store: " ] || last="one_store: exit $rc, no verdict line"
    fi
  fi
  local n; n="$(grep -ohE '[a-z_]+\.hub\.g\.tsv' "$hd"/k*.log 2>/dev/null | sort -u | wc -l)"
  if [ "$ok" = 1 ]; then
    if [ -n "${PB_HUBFIXTURE_CMD:-}" ]; then
      # stub command prints its own verify row into its log
      grep -q 'verify_kconfig: OK' "$hd"/k*.log 2>/dev/null || { ok=0; last="verify_kconfig: OK line missing"; }
    else
      python3 "$WT/tool/scenario/verify_kconfig.py" "$hd/artifacts" > "$hd/verify_kconfig.log" 2>&1
      rc=$?
      if [ "$rc" -ne 0 ] || ! grep -q 'verify_kconfig: OK' "$hd/verify_kconfig.log"; then
        ok=0; last="verify_kconfig: $(tail -n 1 "$hd/verify_kconfig.log" | cut -c1-200)"
      fi
    fi
  fi
  if [ "$ok" = 1 ] && [ "$n" -ge 9 ]; then
    v=OK; last="verify_kconfig=OK scenarios=$n configs=k1,k2,k3,k4$one"
  else
    v=FAIL
    if [ "$ok" = 1 ] && [ "$n" -lt 9 ]; then last="only $n of 9 hub scenario tables ran"; fi
    [ -n "$last" ] || last="exit $rc, no verdict line"
  fi
  printf 'HUBFIXTURE %s step=- %s log=%s\n' "$v" "$last" "$hd" > "$dir/hubfixture.line"
}

# START_SCRIPT_TESTS_STEP
# purpose: Run every script and tool test of the tree under test (scripts/run_script_tests.sh)
#   and write one SCRIPTTESTS row to <branch dir>/scripttests.line; the log is
#   <branch dir>/scripttests/run.log.
# intent: These tests read lib/, schema/ and the scripts themselves, and nothing else runs the
#   whole set: acceptance runs only the tests a changed script names, so a test broken by a
#   change elsewhere stayed red on the trunk unseen. A red file fails the run and the row names
#   it. `off` when disabled (PB_SCRIPT_TESTS=0) or the tree has no runner, never a false green.
# context: Runs in tail_lane beside the platform stages, next to hub_fixture_step, in the tree the run built.
#   Proxy variables and the run's core store are not passed on. PB_SCRIPT_TESTS_TIMEOUT bounds
#   the whole set (default 1800 s, above the runner's own 900 s per file, so a hung file is
#   named by the runner).
# END_SCRIPT_TESTS_STEP
script_tests_step() { # dir
  local dir="$1" log="$1/scripttests/run.log" rc=0 sum red v last
  local budget="${PB_SCRIPT_TESTS_TIMEOUT:-1800}"
  rm -f "$dir/scripttests.line"
  [ "${PB_SCRIPT_TESTS:-1}" = 1 ] || { printf 'SCRIPTTESTS off step=- disabled (PB_SCRIPT_TESTS=0)\n' > "$dir/scripttests.line"; return 0; }
  [ -f "$WT/scripts/run_script_tests.sh" ] || { printf 'SCRIPTTESTS off step=- no runner in this tree\n' > "$dir/scripttests.line"; return 0; }
  mkdir -p "${log%/*}"
  ( cd "$WT" && env -u HTTP_PROXY -u HTTPS_PROXY -u ALL_PROXY -u http_proxy -u https_proxy -u all_proxy \
      -u BARECHAT_CORE_STORE timeout "$budget" bash scripts/run_script_tests.sh ) > "$log" 2>&1 < /dev/null; rc=$?
  sum="$(grep '^script-tests: ' "$log" | tail -n 1)"
  red="$(sed -n 's/^RED \([^ ]*\) rc=.*/\1/p' "$log" | paste -sd, - | cutc 300)"
  case $rc in
    0) v=OK; last="${sum:-runner exit 0, no summary}" ;;
    124) v=FAIL; last="timed out after ${budget}s${red:+ red=$red}" ;;
    *) v=FAIL; last="${sum:-runner exit $rc, no summary}${red:+ red=$red}" ;;
  esac
  printf 'SCRIPTTESTS %s step=- %s log=%s\n' "$v" "$last" "$log" > "$dir/scripttests.line"
}

# START_VERDICT3
# purpose: One verdict per sha with three platform rows, in <branch dir>/verdict3 and one hub NOTE.
# intent: Rows ANDROID, LINUX, WINDOWS, each with its reason (failed step, rc, the platform's own
#   line). A platform whose step is off (PB_LINUX / PB_WINDOWS not 1) shows `off`, never OK, so a
#   missing platform cannot read as a pass. Reads only what the steps wrote. Sets the run status
#   RUN_V/RUN_ST: a required platform (headless included) that failed, is off or ran only in part
#   makes it FAIL. What was not checked (a busy or silent stand, a skipped step no shared headless
#   scenario covered, an Android step the guest's system restarted under) makes an otherwise green run YELLOW.
# END_VERDICT3
verdict3() { # sha dir task android_verdict rc failed_step
  local sha="$1" dir="$2" task="$3" av="$4" arc="$5" ast="$6" l w a h hf="" hf_file="HUBFIXTURE off" sc="" sc_file="SCRIPTTESTS off"
  a="ANDROID $av step=${ast:--} rc=$arc"
  # a step that failed while the guest's own system restarted checked nothing of the app
  local fw=""
  if [ "$av" != OK ] && fw="$(framework_restarted "$dir")"; then
    av=BUSY; a="ANDROID BUSY step=${ast:--} rc=$arc system restarted: $fw"
  fi
  # the pipeline runs in a subshell: a reuse that fell back to a build (source gone) is read from its log
  [ -z "${REUSE_android:-}" ] || ! grep -q '^STAGE android REUSED build' "$dir/run.log" 2>/dev/null || a="$a build=reused:${REUSE_android:0:12}"
  if [ -f "$dir/linux.line" ]; then l="$(cat "$dir/linux.line")"; else l="LINUX off"; fi
  if [ -f "$dir/windows.line" ]; then w="$(cat "$dir/windows.line")"; else w="WINDOWS off"; fi
  if [ -f "$dir/headless.line" ]; then h="$(cat "$dir/headless.line")"; else h="HEADLESS off"; fi
  if [ -f "$dir/hubfixture.line" ]; then hf="$(cat "$dir/hubfixture.line")"; hf_file="$hf"; fi
  if [ -f "$dir/scripttests.line" ]; then sc="$(cat "$dir/scripttests.line")"; sc_file="$sc"; fi
  # a skipped scenario step: the row names it, the run below is green only if it is covered
  local ska skl skw
  ska="$(scn_skips "$dir/scenario.log")"; skl="$(scn_skips "$dir/linux/run.out")"; skw="$(scn_skips "$dir/windows/scenario.log")"
  [ -z "$ska" ] || a="$a skipped=$ska"
  [ -z "$skl" ] || l="$l skipped=$skl"
  [ -z "$skw" ] || w="$w skipped=$skw"
  printf '%s\n%s\n%s\n%s\n%s\n%s\n' "$a" "$l" "$w" "$h" "$hf_file" "$sc_file" > "$dir/verdict3"
  # The run status: OK only when every platform is OK. A FAIL fails the run; an `off` platform
  # that is required (required_set) fails it with step off/disabled. RUN_ST names platform and step.
  RUN_V=OK; RUN_ST=""; local busy=""
  case "$av" in
    OK) ;;
    BUSY) busy="android:system restarted" ;;
    *) RUN_V=FAIL; RUN_ST="android:${ast:--}" ;;
  esac
  local p line st state
  for p in linux windows; do
    if [ "$p" = linux ]; then line="$l"; else line="$w"; fi
    state="$(printf '%s' "$line" | awk '{print $2}')"
    case "$state" in
      OK) ;;
      FAIL|STAND-SLOW) st="$(printf '%s' "$line" | sed -nE 's/.* step=([^ ]+).*/\1/p')"; st="$(clean_step "$st")"; RUN_V=FAIL; RUN_ST="${RUN_ST:+$RUN_ST,}$p:${st:--}" ;;
      BUSY) st=busy; case "$line" in *" stand silent: "*) st="stand silent" ;; *" stand not ready: "*) st="stand not ready" ;; esac; busy="${busy:+$busy,}$p:$st" ;;
      *) case ",$(required_set)," in *",$p,"*) RUN_V=FAIL; RUN_ST="${RUN_ST:+$RUN_ST,}$p:off/disabled";; esac ;;
    esac
  done
  # A skipped step is not a failure; one no shared headless scenario checked in this run
  # (skip_uncovered) is not checked either, so the run cannot be green.
  local unc u
  for p in android linux windows; do
    case "$p" in android) st="$ska" ;; linux) st="$skl" ;; *) st="$skw" ;; esac
    unc="$(skip_uncovered "$p" "$st" "$dir/headless")"
    [ -z "$unc" ] || busy="${busy:+$busy,}$p:skip-$unc"
  done
  # HEADLESS counts like a platform when it is required (default): FAIL, off, or a part of the gate
  # that did not run (app=skip, core=...:skip) fails the run. It used to be informational, and every
  # run read OK with core=skip: the console part never ran and nobody saw it.
  case ",$(required_set)," in
    *",headless,"*)
      case "$h" in
        "HEADLESS OK "*app=skip*|"HEADLESS OK "*core=skip*|"HEADLESS OK "*:skip*) RUN_V=FAIL; RUN_ST="${RUN_ST:+$RUN_ST,}headless:part-skipped" ;;
        "HEADLESS OK "*) ;;
        "HEADLESS FAIL"*) RUN_V=FAIL; RUN_ST="${RUN_ST:+$RUN_ST,}headless:fail" ;;
        *) RUN_V=FAIL; RUN_ST="${RUN_ST:+$RUN_ST,}headless:off/disabled" ;;
      esac ;;
  esac
  # The hub fixture stage ran the nine .hub.g.tsv scenarios with this sha's console: a red
  # fixture (verify divergence, failed step or a missing table) is a real failure, not a note.
  # `off` (no fixture in the tree, stage disabled) stays unchecked and does not fake a green.
  case "$hf" in
    "HUBFIXTURE FAIL"*) RUN_V=FAIL; RUN_ST="${RUN_ST:+$RUN_ST,}hubfixture:fail" ;;
  esac
  case "$sc" in
    "SCRIPTTESTS FAIL"*) RUN_V=FAIL; RUN_ST="${RUN_ST:+$RUN_ST,}scripttests:fail" ;;
  esac
  # Something was not checked (busy screen, silent stand, uncovered skip): YELLOW - not green, not
  # red (nothing broke); a FAIL elsewhere keeps the run FAIL. already_done retries it once.
  if [ "$RUN_V" = OK ] && [ -n "$busy" ]; then RUN_V=YELLOW; RUN_ST="$busy"; fi
  say "VERDICT3 ${sha:0:12} $(printf '%s | %s | %s' "${a%% step*}" "${l%% step*}" "${w%% step*}")${h:+ | ${h%% step*}}${hf:+ | ${hf%% step*}}${sc:+ | ${sc%% step*}}"
  VERDICT_NOTE="$(printf 'NOTE: #%s push_build verdict %s: %s | %s | %s | %s. Log: %s%s' "$task" "${sha:0:12}" "$a" "$l" "$w" "$h" "$dir/verdict3" "${hf:+| $hf}${sc:+ | $sc}")"
}

# Publish a finished run as the "last verdict" ($STATE/$WATCH_BASE): a hard-link copy of the run directory with
# its own paths rewritten to the published path, swapped in under publish.lock, and only when no newer sha
# is published already (the published sha is in $WATCH_BASE/SHA). rc 0 = published, 1 = not (an older run that
# finished after a newer one). A run that is not published keeps its evidence in its own run-<sha12>/.
publish_run() { # sha rundir
  local sha="$1" w="$2" m="$STATE/$WATCH_BASE" tmp old rc
  tmp="$STATE/.publish.$$.${sha:0:12}"; old="$STATE/.${WATCH_BASE}-old.$$"
  printf '%s\n' "$sha" > "$w/SHA"
  rm -rf "$tmp"; cp -al "$w" "$tmp" 2>/dev/null || { rm -rf "$tmp"; cp -a "$w" "$tmp"; } || return 1
  # a run that failed before producing APKs (prepare/build fail) must not erase APKs that a previous
  # successful build of another sha already published: carry them forward with their provenance so the
  # published dir still offers both ABIs of one build (same sha in APK_SHA), while SHA/verdict stay this run's
  if [ ! -f "$tmp/app-x86_64-release.apk" ] && [ -f "$m/app-x86_64-release.apk" ]; then
    local _apk _prev_sha
    _prev_sha="$(cat "$m/APK_SHA" 2>/dev/null)"; [ -n "$_prev_sha" ] || _prev_sha="$(cat "$m/SHA" 2>/dev/null)"
    for _apk in "$m"/app-*-release.apk "$m"/app-*-release.apk.mode; do
      [ -f "$_apk" ] || continue
      cp -al "$_apk" "$tmp/${_apk##*/}" 2>/dev/null || cp "$_apk" "$tmp/${_apk##*/}" || true
    done
    [ -z "$_prev_sha" ] || printf '%s\n' "$_prev_sha" > "$tmp/APK_SHA"
    say "PUBLISH carry-forward APKs from previous publish (${_prev_sha:0:12}) into ${sha:0:12} (run produced no APKs)"
  elif [ -f "$tmp/app-x86_64-release.apk" ]; then
    printf '%s\n' "$sha" > "$tmp/APK_SHA"
  fi
  # every text file of the run that names its own directory now names the published one (sed -i writes a
  # new file, so the hard link to the run directory's copy is broken and that one stays as it was)
  grep -rIlF -- "$w/" "$tmp" 2>/dev/null | while IFS= read -r f; do sed -i "s#$w/#$m/#g" "$f"; done
  (
    flock 5
    cur="$(cat "$m/SHA" 2>/dev/null)"
    if [ -n "$cur" ] && [ "$cur" != "$sha" ] && git --git-dir="$CANON_GIT" merge-base --is-ancestor "$sha" "$cur" 2>/dev/null; then
      exit 1
    fi
    save_pinned_scn "$m"
    rm -rf "$old"; [ ! -e "$m" ] || mv -T "$m" "$old"
    mv -T "$tmp" "$m" || { mkdir -p "$m"; exit 2; }
    exit 0
  ) 5> "$STATE/publish.lock"
  rc=$?
  rm -rf "$old"
  if [ "$rc" != 0 ]; then
    rm -rf "$tmp"
    [ "$rc" != 1 ] || { say "PUBLISH skipped ${sha:0:12}: a newer sha is published (${w##*/} keeps this run)"; save_pinned_scn "$w"; }
    return 1
  fi
  return 0
}

# START_TAIL_LANE
# purpose: headless, hub fixtures and script tests run beside the platform stages, not after them.
# intent: none of them needs the device, the spare node or the guest, and after the platforms they cost
#   11-18 min of every run (23.12). They start when this run's Android and Linux builds are over (marks
#   <dir>/android.built and <dir>/linux.built, or the stage process is gone), so no `flutter test` of the
#   tree meets its flutter build or an output still being copied out; the gate still holds flutter_lock.
#   A red part is said at once; the verdict waits for every part. A superseded or killed run ends this
#   lane's process tree with the other stages.
tail_built() { # dir android_pid linux_pid
  { [ -e "$1/android.built" ] || ! kill -0 "$2" 2>/dev/null; } \
    && { [ -e "$1/linux.built" ] || [ -z "$3" ] || ! kill -0 "$3" 2>/dev/null; }
}
tail_lane() { # dir sha branch task android_pid linux_pid
  local dir="$1" sha="$2" br="$3" task="$4" part name row nap_ms=0
  while ! tail_built "$dir" "$5" "$6"; do
    [ ! -e "$dir/superseded" ] || return 0
    if [ -n "${PB_POLL:-}" ]; then sleep "$PB_POLL" 9>&-; else poll_nap 1000; fi
  done
  for part in headless:headless_step hubfixture:hub_fixture_step scripttests:script_tests_step; do
    [ ! -e "$dir/superseded" ] || return 0
    name="${part%:*}"
    "${part#*:}" "$dir"
    row="$(head -1 "$dir/$name.line" 2>/dev/null)"
    case "$row" in
      "${name^^} FAIL "*)
        say "RED $br ${sha:0:12}: ${row:0:300}"
        printf 'NOTE: #%s push_build %s %s %s (the other stages of the run go on)\n' "$task" "$br" "${sha:0:12}" "${row:0:300}" | hub_say ;;
    esac
  done
}
# END_TAIL_LANE

process() { # sha branch
  local sha="$1" br="$2" dir run t0 rc why used task msg
  dir="$STATE/run-${sha:0:12}"; run="$dir"   # this run's own directory; $STATE/master is only the published copy
  msg="$(git --git-dir="$CANON_GIT" log -1 --format=%B "$sha" 2>/dev/null)"
  task="$(task_of "$msg" "$br")"
  why="$(mem_ok)" || { say "DEFER $br ${sha:0:12}: $why"; return 0; }
  why="$(disk_ok)" || { disk_stop_note "$br" "$why (no build started, retried when there is room)"; say "DEFER $br ${sha:0:12}: $why"; return 0; }
  bt_clean "$br"
  # The new run is built in its own directory; the published directory (master, the last verdict's
  # run.log) is replaced only when the new verdict is published, never at the start.
  rm -rf "$run"
  used="$(du -sk --exclude=build-base "$STATE" | cut -f1)"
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
  stand_watch_start "$run"
  t0=$SECONDS
  say "START $br ${sha:0:12} task=$task slot=$SLOT_NUM"; RAN_BRANCH=1
  # Android (build + scenario), Linux and Windows run side by side: the Android pipeline starts at
  # once, the two desktop stages as soon as it has the cores in the store ($run/cores.done), or
  # when it ends without them. Each stage keeps its own log and verdict line; the run waits for
  # all three and one failing stage never stops the others.
  local ppid lpid wpid tpid="" rp p ppid_waited="" desktop_skip=""
  RUN_SHA="$sha"; RUN_DIR="$run"
  for rp in android linux windows; do   # tool/-only change since a platform's last build: reuse it
    printf -v "REUSE_$rp" '%s' "$(reuse_sha "$rp" "$sha" "$dir")"
  done
  [ "${PB_WINDOWS:-0}" = 1 ] || REUSE_windows=""; [ "${PB_LINUX:-0}" = 1 ] || REUSE_linux=""
  [ -z "${PB_PIPELINE_CMD:-}" ] || REUSE_android=""   # a stubbed pipeline builds nothing here
  ( pipeline "$sha" "$br" "$run" ) > "$run/run.log" 2>&1 &
  ppid=$!; lpid=""; wpid=""
  trap 'kill_tree "$ppid" $lpid $wpid $tpid >/dev/null 2>&1; win_reclaim_stale "$run/windows/lane.log" >/dev/null 2>&1; kill $STAND_WATCH_PID 2>/dev/null; rm -f "$CORE_STORE_DIR"/core/*/pins/run-${sha:0:12}; exit 143' TERM INT HUP   # a killed run takes its stages with it, and drops its core pins
  local nap_ms=0
  while [ ! -e "$run/cores.done" ] && [ ! -e "$run/superseded" ] && kill -0 "$ppid" 2>/dev/null; do
    if [ -n "${PB_POLL:-}" ]; then sleep "$PB_POLL" 9>&-; else poll_nap 1000; fi
  done
  # The desktop stages build from the cores of this run's prepare. A pipeline that ended without cores.done
  # and not with rc 0 (prepare, source-id, schema or core build failed) has nothing to give them: they do
  # not start, and their lines name the run's real stage failure instead of a build that cannot work.
  if [ ! -e "$run/cores.done" ] && [ ! -e "$run/superseded" ]; then
    wait "$ppid"; rc=$?; ppid_waited=1
    if [ "$rc" = 75 ]; then desktop_skip=1   # deferred: the run is discarded below, nothing to start
    elif [ "$rc" != 0 ]; then
      local pst; pst="$(failed_step "$run")"; pst="$(clean_step "$pst")"
      [ "${PB_LINUX:-0}" != 1 ] || printf 'LINUX FAIL step=%s not started: the run failed before the cores were ready (rc=%s)\n' "${pst:--}" "$rc" > "$run/linux.line"
      [ "${PB_WINDOWS:-0}" != 1 ] || printf 'WINDOWS FAIL step=%s prune=skipped wipe=skipped scenario=- not started: the run failed before the cores were ready (rc=%s)\n' "${pst:--}" "$rc" > "$run/windows.line"
      desktop_skip=1
    fi
  fi
  if [ ! -e "$run/superseded" ] && [ -z "$desktop_skip" ]; then
    linux_step "$sha" "$br" "$run" "$task" "$dir" & lpid=$!
    windows_step "$sha" "$br" "$run" "$task" "$dir" & wpid=$!
    tail_lane "$dir" "$sha" "$br" "$task" "$ppid" "$lpid" > "$run/tail.log" 2>&1 & tpid=$!
    # wait for the stages, but notice a superseded mark of any of them at once and stop the others
    nap_ms=0
    while [ ! -e "$run/superseded" ]; do
      p=""; for rp in "$ppid" $lpid $wpid $tpid; do kill -0 "$rp" 2>/dev/null && p=1; done
      [ -n "$p" ] || break
      # short: this loop sits on the run's normal end path and must not add whole seconds
      if [ -n "${PB_SUPERSEDE_POLL:-}" ]; then sleep "$PB_SUPERSEDE_POLL" 9>&-; else poll_nap 200; fi
    done
  elif [ ! -e "$run/superseded" ] && [ "${rc:-0}" != 75 ]; then
    # the run failed before the cores: no desktop stage, the three tree checks still report
    tail_lane "$dir" "$sha" "$br" "$task" "$ppid" "" > "$run/tail.log" 2>&1 & tpid=$!
  fi
  if [ -e "$run/superseded" ]; then
    local stip; stip="$(head -1 "$run/superseded" 2>/dev/null)"
    # the whole tree of every stage is ended and waited for before anything of the next run touches the build tree
    if ! kill_tree "$ppid" $lpid $wpid $tpid; then
      say "DEFER $br ${sha:0:12}: superseded run's processes are still alive after ${PB_KILL_WAIT:-30}s, the next run waits (build tree stays untouched)"
      trap - TERM INT HUP; stand_watch_stop
      return 0
    fi
    wait "$ppid" 2>/dev/null; [ -z "$lpid" ] || wait "$lpid" 2>/dev/null; [ -z "$wpid" ] || wait "$wpid" 2>/dev/null; [ -z "$tpid" ] || wait "$tpid" 2>/dev/null
    rm -f "$CORE_STORE_DIR"/core/*/pins/run-${sha:0:12}
    win_reclaim_stale "$run/windows/lane.log"
    trap - TERM INT HUP
    stand_watch_stop
    say "SUPERSEDED $br ${sha:0:12} -> ${stip:0:12}: master moved before a long step, the run starts again from the tip"
    echo $(( $(cat "$STATE/superseded-streak" 2>/dev/null || echo 0) + 1 )) > "$STATE/superseded-streak"
    record "$sha" "$br" SUPERSEDED "$((SECONDS - t0))" "$task" "superseded by ${stip:0:12}"
    rm -rf "$run"
    return 0
  fi
  [ -n "$ppid_waited" ] || { wait "$ppid"; rc=$?; }
  [ -z "$lpid" ] || wait "$lpid"; [ -z "$wpid" ] || wait "$wpid"
  if [ -n "$tpid" ]; then
    [ "$rc" != 75 ] || kill_tree "$tpid" >/dev/null 2>&1   # the run is discarded below
    wait "$tpid" 2>/dev/null
  fi
  rm -f "$CORE_STORE_DIR"/core/*/pins/run-${sha:0:12}   # the stages are done with the cores
  trap - TERM INT HUP
  if [ "$rc" = 75 ]; then rm -rf "$run"; say "DEFER $br ${sha:0:12}: heavy step could not start (rc 75)"; return 0; fi
  local v=OK; [ "$rc" = 0 ] || v=FAIL
  local st=-; [ "$v" = OK ] || st="$(failed_step "$run")"
  local dl; dl="$(step_delays "$run")"
  # Every stage and the tail lane have finished; the journal row and the hub line carry the status of all of them.
  stand_watch_stop
  verdict3 "$sha" "$dir" "$task" "$v" "$rc" "$st"
  # the step result for the pins: a step the system restarted under proves nothing about the app, but
  # its evidence is the only record of why the system went down, so the run is still kept
  local av="$v" kv="$RUN_V"
  if grep -q '^ANDROID BUSY ' "$dir/verdict3" 2>/dev/null; then av=BUSY; kv=FAIL; fi
  local fv="$RUN_V" fst="$RUN_ST" fnote="" pubd="" jnote="rc=$rc" sdspan=""
  case "$fv" in OK) ;; YELLOW) fnote=" Not checked: $fst." ;; *) fnote=" Failed: $fst." ;; esac
  if [ "$fv" = FAIL ] && sdspan="$(stand_down_span "$dir/stand-watch.tsv")"; then
    jnote="rc=$rc stand=down:$sdspan"
    rm -f "$STATE/stand-up-since"   # the stand died in this run: an up streak seen before it does not count
    fnote="$fnote Stand down inside the run window ${sdspan}: the tip is re-run when the stand answers."
  fi
  # the verdict replaces the published directory unless a newer sha was published already
  publish_run "$sha" "$dir" && pubd=1
  # pins name evidence directories by path: pin in the published copy when this run is it, else in its own dir
  if [ -n "$pubd" ]; then scn_pin_step "$STATE/master" "$br" "$sha" "$av"; else scn_pin_step "$dir" "$br" "$sha" "$av"; fi
  printf '%s\n' "$VERDICT_NOTE" | hub_say
  local logd="$dir"; [ -z "$pubd" ] || logd="$STATE/master"
  # an Android-only failure keeps the plain step name in the journal (as before); others are platform:step
  local jst="$fst"; [ "$fst" != "android:${st:--}" ] || jst="$st"
  record "$sha" "$br" "$fv" "$((SECONDS - t0))" "$task" "$jnote" "${jst:--}" "$dl"
  echo 0 > "$STATE/superseded-streak"
  pb_keep_failed_run "$kv" "$sha" "$dir" "$(bdir_of "$br")"
  say "$fv $br ${sha:0:12} rc=$rc"
  printf 'NOTE: #%s push_build %s %s: %s (rc=%s, %ss).%s Log: %s (stages: %s)\n' "$task" "$br" "${sha:0:12}" "$fv" "$rc" "$((SECONDS - t0))" "$fnote" "$logd/run.log" "$(grep -E '^STAGE' "$dir/run.log" | tr '\n' ';' | cutc 400)" | hub_say
  if [ "$fv" = OK ]; then after_ok "$sha" "$br"; fi
  return 0
}

# ---- publish step: the master tip's Android build into PB_PUBLISH_ROOT ---------
pub_say() { if [ "${PUB_DRY:-0}" = 1 ]; then echo "publish: $*"; else say "publish: $*"; fi; }

# prints the APK of a branch directory whose LAST journal run is sha $1 with OK
pub_find_apk() {
  local b m d
  [ -f "$JOURNAL" ] || return 1
  for b in $(awk -F'\t' -v s="$1" '$4!="BASELINE" {sh[$3]=$2; v[$3]=$4} END {for (b in sh) if (sh[b]==s && v[b]=="OK") print b}' "$JOURNAL"); do
    # the published directory first when it is this sha's (stable path, hard link of the run dir's file)
    # or an older one without SHA file; the run directory otherwise
    local pd="$(bdir_of "$b")" ps; ps="$(cat "$pd/SHA" 2>/dev/null)"; set -- "$1" "$ps"
    for d in $( { [ -z "$2" ] || [ "$2" = "$1" ]; } && echo "$pd"; echo "$STATE/run-${1:0:12}"); do
      if [ -f "$d/app-x86_64-release.apk" ]; then
        m="$(cat "$d/app-x86_64-release.apk.mode" 2>/dev/null)"
        if [ "$m" = tag ]; then printf '%s' "$d/app-x86_64-release.apk"; return 0; fi
        pub_say "refused the APK of ${1:0:12} in $d: build mode is ${m:-unknown (no marker)}, only tag builds are published" >&2
        break   # the published copy is a hard link of the run directory's: one refusal is enough
      fi
    done
  done
  return 1
}

publish_step() { # DRY(0|1)
  local m dest apk tmp apk64 extra=""
  PUB_DRY="$1"
  [ -n "${PB_PUBLISH_ROOT:-}" ] || { pub_say "off"; return 0; }
  [ "$WATCH_BASE" = master ] || { pub_say "off (publish follows master only; watch base is $WATCH_BASE)"; return 0; }
  [ -d "$PB_PUBLISH_ROOT" ] || { pub_say "root $PB_PUBLISH_ROOT is not a directory, nothing published"; return 0; }
  m="$(git -C "$CANON" rev-parse -q --verify "$WATCH_REF" 2>/dev/null)" || { pub_say "cannot read $WATCH_BASE of the canon, nothing published"; return 0; }
  dest="$PB_PUBLISH_ROOT/android-${m:0:8}-release"
  [ ! -e "$dest" ] || { pub_say "android-${m:0:8}-release is already there, nothing to do"; return 0; }
  { [ -f "$JOURNAL" ] && awk -F'\t' -v s="$m" '$2==s && $4=="OK" {f=1} END {exit f?0:1}' "$JOURNAL"; } \
    || { pub_say "no OK for $WATCH_BASE ${m:0:12} in the journal, nothing published"; return 0; }
  if ! apk="$(pub_find_apk "$m")"; then
    if already_done "$m" "$WATCH_BASE"; then pub_say "$WATCH_BASE ${m:0:12} has a run of its own without an APK, not queued again"; return 0; fi
    if [ "$PUB_DRY" = 1 ]; then pub_say "would queue ${m:0:12} for a build as branch $WATCH_BASE, then put it out as android-${m:0:8}-release"; return 0; fi
    pub_say "no APK of ${m:0:12} left, building it as branch $WATCH_BASE"
    run_foreground "$m" "$WATCH_BASE" tag   # a published build is always a tag (release profile) build; runs in a slot of its own shell
    apk="$(pub_find_apk "$m")" || { pub_say "$WATCH_BASE ${m:0:12} has no APK after its build, nothing published"; return 0; }
  fi
  if [ "$PUB_DRY" = 1 ]; then pub_say "would put out android-${m:0:8}-release from $apk"; return 0; fi
  tmp="$(mktemp -d "$PB_PUBLISH_ROOT/.publish.XXXXXX")" || { pub_say "cannot make a temporary directory in the root"; return 0; }
  # the phone ABI rides along when this build produced it (older tag builds have x86_64 only)
  apk64="${apk%app-x86_64-release.apk}app-arm64-v8a-release.apk"
  [ ! -f "$apk64" ] || extra=" with app-arm64-v8a-release.apk"
  if { [ ! -f "$apk64" ] || cp "$apk64" "$tmp/app-arm64-v8a-release.apk"; } \
     && cp "$apk" "$tmp/app-x86_64-release.apk" && printf '%s\n' "$m" > "$tmp/BASE.txt" && chmod 755 "$tmp" && mv -T "$tmp" "$dest"; then
    pub_say "put out android-${m:0:8}-release from $apk$extra"
  else
    rm -rf "$tmp"; pub_say "put out of android-${m:0:8}-release failed, temporary directory removed"
  fi
  return 0
}

# One run in the foreground (publish step, --full-rerun): a free slot, the run in its own shell.
run_foreground() { # sha branch [mode]
  local k rc i
  RAN_BRANCH=1
  while :; do
    for i in $(seq 1 120); do pick_slot && break; sleep 1 9>&-; done
    [ -n "$FREE_SLOT" ] || { say "no free build slot for ${1:0:12}, not run"; return 0; }
    k="$FREE_SLOT"; SLOTUSED[$k]=1
    ( run_child "$1" "$2" "$k" "${3:-}" ); rc=$?
    unset 'SLOTUSED[$k]'
    [ "$rc" = 3 ] && [ "$k" -ge 2 ] && { SLOTDEAD[$k]=1; continue; }
    return 0
  done
}

# Hand over to master's push_build.sh in THIS process (exec): the pid stays, so systemd (Type=oneshot, main pid)
# keeps the service active and the cgroup alive, and runs in flight (children of this pid, running the old
# code from their own memory and from the old private copy) go on. The new code is taken with
# `git cat-file blob` from the canon into a private copy under $STATE, NOT by updating PB_SRC_DIR: a run reads
# ${PB_SRC_DIR}/../workdir_cleanup/keep_one.py at its end (after_ok), so that worktree must not move under it.
# PB_SRC_DIR stays as it is (keep_one.py is read from there until the next service start). Returns only when
# the handover is not possible (the caller then drains as before); never execs an unverified copy.
handover_exec() { # old-blob new-blob
  local old="$1" new="$2" n="${PB_HANDOVER_N:-0}" copy nf
  copy="$STATE/run.${PB_DISPATCH_ID:-$$}.h$((n + 1)).sh"
  if [ "$n" -ge 20 ] || ! git -C "$CANON" cat-file blob "$new" > "$copy" 2>/dev/null \
     || [ "$(git hash-object "$copy" 2>/dev/null)" != "$new" ] || ! bash -n "$copy" 2>/dev/null; then
    rm -f "$copy"
    say "handover to the new code (${new:0:12}) failed: not readable, not the expected blob, not valid bash or handed over too often; draining, the timer restarts it on the new code"
    return 1
  fi
  chmod +x "$copy"
  nf="$(inflight_shas | wc -l)"
  say "dispatcher code is behind master (${old:0:12} -> ${new:0:12}): handing over to the new code, $nf run(s) in flight keep running"
  shopt -s execfail
  PB_HANDOVER_FROM="$old" PB_HANDOVER_N=$((n + 1)) PB_HANDOVER_N0="${n0:-}" exec "$copy"
  shopt -u execfail
  rm -f "$copy"
  say "handover to the new code (${new:0:12}) failed: exec refused; draining, the timer restarts it on the new code"
  return 1
}

# The dispatcher: every POLL_SEC read the master tip; a tip without a verdict that is not running starts at
# once in a free slot as a background run; finished runs are reaped. Exits when no run is left and the tip
# is done or could not start (deferred: the timer starts the next dispatcher a minute later).
dispatch() {
  local -A CHSHA=() CHSLOT=() DEFERAT=() ADOPT=()
  local last=-100000 reaped pid sha k rc tip cand d warned="" mycode newcode behind="" polled="" hotried="" f sgate_last=-100000 sgate_warned="" sgate_ok="" sgate_why="" sgate_up=0 nap_ms=0
  # blob id of the code this process runs: hash of $SELF (the run copy, byte-identical to the started file),
  # not HEAD of PB_SRC_DIR, which can be dirty, moved or not a git tree at all
  mycode="$(git hash-object "$SELF" 2>/dev/null)" || mycode=""
  # runs of an earlier incarnation of this dispatcher (exec handover): live markers in running/. They are
  # children of this pid that it did not fork, so it cannot wait on them; it watches the markers and does not
  # end while one is live
  for f in "$STATE/running"/*; do
    [ -f "$f" ] || continue
    pid_live "$(cat "$f" 2>/dev/null)" && ADOPT[${f##*/}]=1
  done
  [ "${#ADOPT[@]}" -eq 0 ] || { RAN_BRANCH=1; say "dispatcher adopts ${#ADOPT[@]} run(s) in flight: ${!ADOPT[*]}"; }
  trap 'for pid in "${!CHSHA[@]}"; do kill "$pid" 2>/dev/null; done
        for sha in "${!ADOPT[@]}"; do pid="$(cat "$STATE/running/$sha" 2>/dev/null)"; [ -z "$pid" ] || [ "$pid" = "$$" ] || kill "$pid" 2>/dev/null; done
        wait; exit 143' TERM INT HUP
  while :; do
    reaped=0
    for sha in "${!ADOPT[@]}"; do
      pid="$(cat "$STATE/running/$sha" 2>/dev/null)"
      if [ -n "$pid" ] && pid_live "$pid"; then continue; fi
      rm -f "$STATE/running/$sha"; unset 'ADOPT[$sha]'
      already_done "$sha" "$WATCH_BASE" || DEFERAT[$sha]=$SECONDS
      reaped=1
    done
    for pid in "${!CHSHA[@]}"; do
      kill -0 "$pid" 2>/dev/null && continue
      wait "$pid"; rc=$?
      sha="${CHSHA[$pid]}"; k="${CHSLOT[$pid]}"
      unset 'CHSHA[$pid]' 'CHSLOT[$pid]' 'SLOTUSED[$k]'
      rm -f "$STATE/running/$sha"
      if [ "$rc" = 3 ] && [ "$k" -ge 2 ]; then SLOTDEAD[$k]=1      # slot unavailable: use the others
      elif ! already_done "$sha" "$WATCH_BASE"; then DEFERAT[$sha]=$SECONDS; fi
      reaped=1
    done
    [ "$reaped" = 0 ] || nap_ms=0
    if [ "$reaped" = 1 ] || [ $((SECONDS - last)) -ge "$POLL_SEC" ]; then
      last=$SECONDS
      # not ls-remote: upload-pack refuses a linked worktree whose admin directory has another owner
      tip="$(git -C "$CANON" rev-parse -q --verify "$WATCH_REF" 2>/dev/null)" || tip=""
      cand=""
      # code behind master: no new run, drain the running ones, exit; the timer restarts on the new code (master only)
      # not at the first poll: a tree that differs from master at start is today's behaviour (builds), only drift
      # while the dispatcher lives means it is stale
      if [ -n "$mycode" ] && [ -n "$polled" ]; then
        newcode="$(git -C "$CANON" rev-parse -q --verify master:tool/push_build/push_build.sh 2>/dev/null)" || newcode=""
        if [ -n "$newcode" ] && [ "$newcode" != "$mycode" ]; then
          # A tip is waiting to start: hand over in this process (once per new blob) instead of making it wait for
          # the runs in flight. Returns only when it did not work: then drain as before. With no tip waiting
          # nothing is stalled: no exec, today's behaviour (the timer starts the new code once the runs are over).
          # (waiting = it would start now: a deferred tip is retried only after RETRY_SEC while other runs go)
          if [ "$WATCH_BASE" = master ] && [ -n "$tip" ] && ! already_done "$tip" "$WATCH_BASE" && [ ! -e "$STATE/running/$tip" ] && [ "$hotried" != "$newcode" ] \
             && { [ -z "${DEFERAT[$tip]:-}" ] || { [ $((${#CHSHA[@]} + ${#ADOPT[@]})) -gt 0 ] && [ $((SECONDS - ${DEFERAT[$tip]})) -ge "$RETRY_SEC" ]; }; }; then
            hotried="$newcode"; handover_exec "$mycode" "$newcode"
          fi
          if [ -z "$behind" ]; then
            behind=1
            if [ "$WATCH_BASE" = master ]; then
              say "dispatcher code is behind master (${mycode:0:12} -> ${newcode:0:12}): draining, the timer restarts it on the new code"
            else
              say "dispatcher code differs from master (${mycode:0:12} -> ${newcode:0:12}) but watch base is $WATCH_BASE: no handover"
            fi
          fi
          tip=""
        else behind=""; fi
      fi
      polled=1
      if [ -n "$tip" ] && ! already_done "$tip" "$WATCH_BASE" && [ ! -e "$STATE/running/$tip" ]; then
        d="${DEFERAT[$tip]:-}"
        # a deferred tip is retried while other runs are going; with none the dispatcher ends and the timer retries
        if [ -z "$d" ] || { [ $((${#CHSHA[@]} + ${#ADOPT[@]})) -gt 0 ] && [ $((SECONDS - d)) -ge "$RETRY_SEC" ]; }; then cand="$tip"; fi
      fi
      # a tip that is not done only because its earlier runs were red with the stand down: start it
      # once the stand has answered 200 for PB_STAND_UP_SEC (at most one probe per PB_STAND_WATCH_SEC);
      # a new commit is not gated
      if [ -n "$cand" ] && [ "$(stand_down_rows "$cand" "$WATCH_BASE")" -gt 0 ]; then
        if [ $((SECONDS - sgate_last)) -ge "${PB_STAND_WATCH_SEC:-30}" ]; then
          sgate_last=$SECONDS
          sgate_ok=""; sgate_why="stand down"
          if stand_probe_once; then
            [ -s "$STATE/stand-up-since" ] || date +%s > "$STATE/stand-up-since"
            sgate_up=$(( $(date +%s) - $(cat "$STATE/stand-up-since" 2>/dev/null || date +%s) ))
            if [ "$sgate_up" -ge "${PB_STAND_UP_SEC:-300}" ]; then sgate_ok="$cand"
            else sgate_why="stand up ${sgate_up}s of ${PB_STAND_UP_SEC:-300}s"; fi
          else
            rm -f "$STATE/stand-up-since"
          fi
        fi
        if [ "$sgate_ok" != "$cand" ]; then
          [ "$sgate_warned" = "$cand:$sgate_why" ] || { sgate_warned="$cand:$sgate_why"; say "tip ${cand:0:12} waits: $sgate_why (re-run after an environment red)"; }
          cand=""
        fi
      fi
      if [ -n "$cand" ]; then
        if pick_slot; then
          k="$FREE_SLOT"; warned=""
          # the run is labelled with its line (WATCH_BASE): journal rows, hub notes and already_done all
          # read that label; a fixed "master" made a trunk run a master row and its own line never saw it
          printf '%s\n' "$$" > "$STATE/running/$cand"
          ( run_child "$cand" "$WATCH_BASE" "$k" ) 9>&- &   # fd 9 = the dispatcher lock: a run must not hold it (it outlives an exec handover)
          pid=$!; CHSHA[$pid]="$cand"; CHSLOT[$pid]="$k"; SLOTUSED[$k]="$pid"; RAN_BRANCH=1
          unset 'DEFERAT[$cand]'; nap_ms=0
        elif [ "$warned" != "$cand" ]; then warned="$cand"; say "tip ${cand:0:12} waits: no free build slot"; fi
      fi
      [ "${#CHSHA[@]}" -gt 0 ] || [ "${#ADOPT[@]}" -gt 0 ] || break
    fi
    poll_nap 200
  done
  trap - TERM INT HUP
}

tick() {
  mkdir -p "$STATE"
  # after an exec handover fd 9 is the very lock description this process already holds: keep it (reopening it
  # would release the lock for a moment, and a re-take fails while anything else holds the old description)
  if [ -n "${PB_HANDOVER_FROM:-}" ] && [ "$(stat -L -c %d:%i /proc/$$/fd/9 2>/dev/null)" = "$(stat -c %d:%i "$STATE/lock" 2>/dev/null)" ]; then
    flock -n 9 || exit 0
  else
    exec 9> "$STATE/lock"
    flock -n 9 || exit 0
  fi
  local sha n0 nok
  sha="$(git -C "$CANON" rev-parse -q --verify "$WATCH_REF" 2>/dev/null)" || sha=""
  # First tick ever: the tip that exists now is baseline, nothing is built.
  if [ ! -f "$JOURNAL" ]; then
    [ -z "$sha" ] || record "$sha" master BASELINE 0 - "first tick"
    touch "$JOURNAL"; say "BASELINE: master tip ${sha:0:12} recorded, nothing built"
    return 0
  fi
  mkdir -p "$STATE/running"
  slots_cleanup
  [ "${FULL_RERUN:-0}" = 1 ] || base_refresh_start
  # the leftover task_* directories go first, so they cannot hold the state above the ceiling
  prune_state 0 > /dev/null 2>&1 || true
  if [ "${FULL_RERUN:-0}" = 1 ]; then
    # one-shot measurement: the tip is run again whatever the journal says, nothing else of a tick
    if [ -n "$sha" ]; then say "full rerun of $WATCH_BASE ${sha:0:12}: reuse off, already_done ignored"; run_foreground "$sha" "$WATCH_BASE"; fi
    return 0
  fi
  n0="${PB_HANDOVER_N0:-$(wc -l < "$JOURNAL")}"; unset PB_HANDOVER_N0   # kept across an exec handover: verdicts of the whole dispatcher
  dispatch
  nok="$(tail -n +$((n0 + 1)) "$JOURNAL" | awk -F'\t' '$4=="OK"' | wc -l)"
  # housekeeping, once per dispatcher (prune_state ran at its start)
  publish_step 0
  # after an OK verdict (or with the flag on, which also takes what the limit left over) the merged branches
  if [ "${BRANCHES_DONE:-0}" != 1 ] && { [ "$nok" -gt 0 ] || [ "${PB_DELETE_MERGED:-0}" = 1 ]; }; then BRANCHES_DONE=1; branches_step; fi
  base_refresh_step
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
  # intent: the state-dir copy of this script (run.$$.sh) sits next to no helper, and its own
  #   readlink -f turns SELF%/* into the state dir (a symlinked path), so the agent-restart
  #   default below misses the file there. Resolve the seam once here, while SELF still names
  #   the checkout the script came from; an operator-set PB_WIN_AGENT_RESTART_CMD wins.
  #   The helper is a plain file (git mode 100644, no exec bit): it runs through python3 under the
  #   same 300 s bound as the in-script default; naming the path alone failed with "Permission denied".
  export PB_WIN_AGENT_RESTART_CMD="${PB_WIN_AGENT_RESTART_CMD:-timeout 300 python3 ${SELF%/*}/guest_agent_restart.py}"
  # the same for the guest pub-cache seed helper (windows_step), resolved while SELF names the checkout
  export PB_PUBSEED_HELPER="${PB_PUBSEED_HELPER:-${SELF%/*}/guest_pub_seed.py}"
  mkdir -p "$STATE"; cp "$SELF" "$STATE/run.$$.sh" && chmod +x "$STATE/run.$$.sh"
  # the dispatcher may exec into later copies (run.$$.h<n>.sh, handover); this shell stays as the parent
  PB_DISPATCH_ID=$$ PB_SELF_COPY=1 "$STATE/run.$$.sh" "$@"; rc=$?; rm -f "$STATE/run.$$.sh" "$STATE"/run.$$.h[0-9]*.sh; exit "$rc"
fi

case "${1:-}" in
  --phase-build) shift; phase_build "$@"; exit $? ;;
  --full-rerun)
    # a rerun writes a verdict, so it needs the service's environment (stand accounts, pinned
    # archives); a hand run without it records a false red (accounts, preflight). systemd sets
    # INVOCATION_ID for the service; the service takes an order from $STATE/full_rerun.request.
    if [ -z "${INVOCATION_ID:-}" ] && [ "${PB_HAND_RERUN:-0}" != 1 ]; then
      echo "push_build: --full-rerun runs only inside the service; order it: echo refs/heads/<line> > $STATE/full_rerun.request" >&2; exit 2
    fi
    export PB_REUSE_BUILD=0; FULL_RERUN=1; BRANCHES_DONE=1; tick ;;
  "") tick ;;
  *) echo "usage: push_build.sh" >&2; exit 2 ;;
esac
