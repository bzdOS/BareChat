#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_WINDOWS_TEST_LIB
# purpose: Common setup of the test_push_build_windows*.sh files: a throwaway canon, stubs for the
#   guest, the check counter and, on lanes_setup, the Linux + Windows lanes. No guest is touched.
# intent: One place for the stubs, so the files that run side by side cannot drift apart.
# context: Sourced, not run. The caller sets HERE to its own directory first; $1, when given, is the
#   push_build.sh under test. finish prints the one summary line and sets the exit status.
# END_WINDOWS_TEST_LIB
set -u
# the test starts a newer tip while an older run waits for a lane; supersede is covered by test_push_build_supersede.sh
export PB_SUPERSEDE=0
SCRIPT="${1:-$HERE/push_build.sh}"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0; total=0; names=""
chk() { total=$((total+1)); if [ "$2" != "$3" ]; then fail=$((fail+1)); names="$names [$1]"; printf 'FAIL %s: want [%s] got [%s]\n' "$1" "$3" "$2" >&2; fi; }

C="$T/canon.git"; S="$T/state"
git -c init.defaultBranch=master init -q --bare "$C"
newm() {
  local p t n
  if p="$(git -C "$C" rev-parse -q --verify refs/heads/master)"; then
    t="$(git -C "$C" rev-parse "$p^{tree}")"
    n="$(GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t git -C "$C" commit-tree "$t" -p "$p" -m "m $RANDOM")"
  else
    t="$(git -C "$C" hash-object -t tree -w /dev/null)"
    n="$(GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t git -C "$C" commit-tree "$t" -m root)"
  fi
  git -C "$C" update-ref refs/heads/master "$n"; printf '%s' "$n"
}
printf '#!/bin/sh\n: > "$3/cores.done"\necho "STAGE stub $1"\nexit "$(cat "%s/android_rc" 2>/dev/null || echo 0)"\n' "$T" > "$T/pipe.sh"
printf '#!/bin/sh\ncat >> "%s/hub"\n' "$T" > "$T/hubcap.sh"
# guest stubs: each logs its name to $T/winlog
printf 'echo ping >> "%s/winlog"\nif [ -f "%s/ping_fail" ]; then echo "virsh: timed out"; exit 1; fi\n' "$T" "$T" > "$T/ping.sh"
printf 'echo agent >> "%s/winlog"\nif [ -f "%s/agent_fail" ]; then echo "FAIL guest_agent_restart: QEMU-GA pid 4588 unchanged after 120s"; exit 1; fi\necho "OK guest_agent_restart: pid 1 -> 2 in 9s"\n' "$T" "$T" > "$T/agent.sh"
printf 'echo retention >> "%s/winlog"\n[ ! -f "%s/prune_fail" ]\n' "$T" "$T" > "$T/ret.sh"
printf 'echo wipe >> "%s/winlog"\n[ ! -f "%s/wipe_fail" ]\n' "$T" "$T" > "$T/wipe.sh"
printf 'echo bundle >> "%s/winlog"\nif [ -f "%s/bundle_gone" ]; then echo "missing: barechat.exe"; exit 1; fi\necho present\n' "$T" "$T" > "$T/bundle.sh"
printf 'echo build >> "%s/winlog"\nif [ -f "%s/build_fail" ]; then echo "FAIL guest_release: build.ps1 exited 1"; exit 1; fi\nif [ -n "${PB_WIN_OUT:-}" ] && [ ! -f "%s/no_zip" ]; then mkdir -p "$PB_WIN_OUT"; echo zip > "$PB_WIN_OUT/barechat.zip"; fi\necho "OK guest_release: sha=abc zip=z sha256=00"\n' "$T" "$T" "$T" > "$T/winbuild.sh"
printf 'x\n' > "$T/stand.acc"   # stand accounts file stand-in; content is never read by the stubs
export STAND_ACCOUNTS_FILE="$T/stand.acc"
printf 'echo scenario >> "%s/winlog"\nprintf "%%s" "$STAND_HOMESERVER" > "%s/scn_hs"\nprintf "%%s" "$STAND_ACCOUNTS_FILE" > "%s/scn_acc"\nprintf "%%s" "$STAND_WIN_EXE_DIR" > "%s/scn_exe"\nprintf "%%s" "$STAND_LINUX_BUNDLE" > "%s/scn_bundle"\nm="$(cat "%s/scn_mode" 2>/dev/null || echo ok)"\ncase "$m" in ok) echo "OK sign-in"; echo "SCENARIO: OK steps=7/7"; exit 0;; silent) echo "SKIP media_send_voice reset failed after media_send_archive: guest_launch: virsh qemu-agent-command: error: Guest agent is not responding: Guest agent not available for now"; echo "SCENARIO: OK steps=5/7 skipped=1"; exit 0;; prepenv|loginenv) s=keep_awake; [ "$m" = prepenv ] || s=chat_open; echo "SCENARIO: FAIL step=$s env: Windows Settings window (SystemSettings) covers the guest session and could not be closed skipped=58 table=/x/scn/20261222T210121Z-3850535/steps.tsv"; exit 1;; fail) echo "SCENARIO: FAIL step=restart app did not return"; exit 1;; rcfail) echo "SCENARIO: OK steps=7/7"; exit 3;; none) echo "crashed"; exit 1;; esac\n' "$T" "$T" "$T" "$T" "$T" "$T" "$T" > "$T/winscn.sh"
printf 'echo guard >> "%s/winlog"\nprintf "%%s\\n" "$@" > "%s/guard_args"\nif [ -f "%s/guard_fail" ]; then echo "EXIT-GUARD FAIL round=1: barechat still running after 30s"; exit 1; fi\necho "EXIT-GUARD round=1 exit_s=1.0"\necho "EXIT-GUARD OK relaunch_rounds=2 max_exit_s=1.0"\n' "$T" "$T" "$T" > "$T/winguard.sh"
printf 'MemAvailable: 20000000 kB\nSwapFree: 40000000 kB\n' > "$T/mem.ok"
export PB_REQUIRED_PLATFORMS=android   # these checks look at the Windows step alone; the run status is in test_push_build_gate3.sh
export PB_DEFAULT_TASK=tk-0001 PB_CANON="$C" PB_STATE="$S" PB_BUILD_TREE="$T/wt" PB_PIPELINE_CMD="bash $T/pipe.sh" PB_HUB_CMD="bash $T/hubcap.sh" PB_MEMINFO="$T/mem.ok"
export PB_WIN_PING_CMD="bash $T/ping.sh" PB_WIN_AGENT_RESTART_CMD="bash $T/agent.sh" PB_WIN_RETENTION_CMD="bash $T/ret.sh" PB_WIN_WIPE_CMD="bash $T/wipe.sh" PB_WIN_BUNDLE_CHECK_CMD="bash $T/bundle.sh" PB_WIN_BUILD_CMD="bash $T/winbuild.sh" PB_WIN_SCENARIO_CMD="bash $T/winscn.sh" PB_WIN_EXIT_GUARD_CMD="bash $T/winguard.sh"
export PB_WIN_SCREEN_CMD=true PB_WIN_RESET_CMD=true   # guest screen check and app data reset: pass unless a test sets its own stub
J="$S/journal.tsv"
# the Android row of the run's verdict3 (the journal status now covers all platforms)
verdict() { sed -n 1p "$S/master/verdict3" | cut -d' ' -f2; }
winlog() { [ -f "$T/winlog" ] && tr '\n' ' ' < "$T/winlog"; }
wline() { cut -d' ' -f1,2,3,4 "$S/master/windows.line"; }
reset() { rm -f "$T/winlog" "$T/hub" "$T/ping_fail" "$T/agent_fail" "$T/prune_fail" "$T/build_fail" "$T/android_rc" "$T/scn_mode" "$T/scn_bundle" "$T/guard_fail" "$T/guard_args"; }

# START_LANES_SETUP
# purpose: Switch the run to the build and scenario stubs of all three platforms, Linux and
#   Windows as parallel lanes, and define their helpers (newc, rreset, nb, v3, overlap).
# intent: Each file starts from the same stubs; a section that replaces one does it in its own file.
# context: Call after sourcing, before the first run that needs a platform build.
# END_LANES_SETUP
lanes_setup() {
# a commit that adds one file at the given path on top of master's tree
newc() {
  local p t n b ix="$T/ix"
  p="$(git -C "$C" rev-parse refs/heads/master)"; b="$(printf '%s' "$RANDOM" | git -C "$C" hash-object -w --stdin)"
  rm -f "$ix"; GIT_INDEX_FILE="$ix" git -C "$C" read-tree "$p"
  GIT_INDEX_FILE="$ix" git -C "$C" update-index --add --cacheinfo "100644,$b,$1"
  t="$(GIT_INDEX_FILE="$ix" git -C "$C" write-tree)"
  n="$(GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t git -C "$C" commit-tree "$t" -p "$p" -m "c $1")"
  git -C "$C" update-ref refs/heads/master "$n"; printf '%s' "$n"
}
unset PB_PIPELINE_CMD; export PB_LINUX=1 PB_WINDOWS=1
export PB_DEVICE=dev PB_DEVICE_LOCK="$T/dev.lock" PB_HOMESERVER=http://hs.example PB_CONSOLE_BIN=x PB_SLOT_NAME=s ANDROID_HOME=x FLUTTER_ROOT=x PB_WIN_HOMESERVER=http://hs.example
# the run checks the device's screen before the scenario: this adb names the expected one
printf '#!/bin/sh\ncase "$*" in *"shell wm size"*) echo "Physical size: 400x898" ;; *"shell wm density"*) echo "Physical density: 156" ;; esac\n' > "$T/adb.sh"; chmod +x "$T/adb.sh"; export PB_ADB="$T/adb.sh"
mkdir -p "$T/bundle"; echo bin > "$T/bundle/barechat"; export PB_LINUX_BUNDLE="$T/bundle"
printf 'echo abuild >> "%s/alog"\necho apk > "$3/app-x86_64-release.apk"\necho apk > "$3/app-arm64-v8a-release.apk"\n' "$T" > "$T/abuild.sh"
printf 'echo ascn >> "%s/alog"\n' "$T" > "$T/ascn.sh"
printf 'echo lbuild >> "%s/llog"\n' "$T" > "$T/lbuild2.sh"
printf 'exec "$@"\n' > "$T/guard2.sh"
cat > "$T/fed2.sh" <<FEDEOF
echo "\$1" >> "$T/llog"
case "\$1" in
  run) sh "$T/par.sh" l w; echo "GATE=1 REPEAT=3 SCENARIO=OK steps=9 table=/x/scn-1/steps.tsv"; exit "\$(cat "$T/lrc" 2>/dev/null || echo 0)" ;;
esac
FEDEOF
printf 'sh "%s/par.sh" w l\nexec bash "%s/winscn.sh"\n' "$T" "$T" > "$T/winscn2.sh"
# the two lane stubs mark their own start and end in $T/par; each ends only after it saw the other
# one start (or gave up), so overlap of the two intervals is what shows they ran side by side
cat > "$T/par.sh" <<EOP
[ -f "$T/par_on" ] || exit 0
echo "\$1 start" >> "$T/par"; i=0
while ! grep -qx "\$2 start" "$T/par" && [ "\$i" -lt 1200 ]; do sleep 0.1; i=\$((i+1)); done
echo "\$1 end" >> "$T/par"
EOP
overlap() { awk '$2=="end" {e=1} $2=="start" {n++; if (e) late=1} END {print (n==2 && !late) ? "yes" : "no"}' "$T/par" 2>/dev/null; }
export PB_ANDROID_BUILD_CMD="bash $T/abuild.sh" PB_SCENARIO_CMD="bash $T/ascn.sh" PB_LINUX_BUILD_CMD="bash $T/lbuild2.sh" PB_LINUX_GUARD_CMD="bash $T/guard2.sh" PB_SPARE_CMD="bash $T/fed2.sh" PB_WIN_SCENARIO_CMD="bash $T/winscn2.sh"
rreset() { reset; rm -f "$T/alog" "$T/llog" "$T/par_on" "$T/par" "$T/lrc"; }
nb() { grep -c "^$2\$" "$1" 2>/dev/null || true; }
v3() { cat "$S/master/verdict3"; }
}

finish() {
  if [ "$fail" = 0 ]; then echo "TEST: OK $total/$total"; exit 0; fi
  echo "TEST: FAIL $fail of $total:$names"; exit 1
}
