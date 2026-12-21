#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_PUSH_BUILD_WIN_DISK_RETENTION_TEST
# purpose: Check that push_build.sh sweeps one-off throwaway tree copies
#   (bc-guard-*/bc-p2-*/bcNNN) off the guest E: drive before the Windows build.
# intent: Class guard for the E: disk-full failure (media_send_file_large,
#   21.12): stale copies fill E: and break file generation. Fakes only (stub
#   pipeline/guest commands, temp canon/state, no guest/virsh). The sweep seam
#   (PB_WIN_DISK_SWEEP_CMD) records that it ran and its order relative to
#   retention/build. Covers: (a) sweep runs before retention and build on a
#   normal windows step; (b) a failed sweep is named (sweep=FAIL, step=disk-sweep)
#   but the build still runs (same as prune); (c) the sweep script keeps the
#   class filter (bc-guard-*/bc-p2-*/bcNNN only) and never names ewdk/bc-guest/bc-gb
#   as removal targets; (d) a leftover the OS keeps (locked file, sweep exit 2)
#   with room on E: is a skip, not a red step: verdict OK and "sweep-skipped"
#   in the log. No guest touched.
# context: Usage: tool/push_build/test_push_build_win_disk_retention.sh [script]
# END_PUSH_BUILD_WIN_DISK_RETENTION_TEST
set -u
export PB_SUPERSEDE=0
HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="${1:-$HERE/push_build.sh}"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0; total=0
chk() { total=$((total+1)); if [ "$2" != "$3" ]; then fail=$((fail+1)); printf 'FAIL %s: want [%s] got [%s]\n' "$1" "$3" "$2"; else printf 'PASS %s\n' "$1"; fi; }
chk_contains() { total=$((total+1)); if printf '%s' "$2" | grep -Fq "$3"; then printf 'PASS %s\n' "$1"; else fail=$((fail+1)); printf 'FAIL %s: missing [%s] in [%s]\n' "$1" "$3" "$2"; fi; }
chk_not_contains() { total=$((total+1)); if printf '%s' "$2" | grep -Fq "$3"; then fail=$((fail+1)); printf 'FAIL %s: unexpected [%s] in [%s]\n' "$1" "$3" "$2"; else printf 'PASS %s\n' "$1"; fi; }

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
printf 'echo ping >> "%s/winlog"\n' "$T" > "$T/ping.sh"
printf 'echo retention >> "%s/winlog"\n' "$T" > "$T/ret.sh"
printf 'echo build >> "%s/winlog"\necho "OK guest_release: sha=abc zip=z sha256=00"\n' "$T" > "$T/winbuild.sh"
printf 'x\n' > "$T/stand.acc"
printf 'echo scenario >> "%s/winlog"\necho "SCENARIO: OK steps=1/1"\n' "$T" > "$T/winscn.sh"
printf 'MemAvailable: 20000000 kB\nSwapFree: 40000000 kB\n' > "$T/mem.ok"
# sweep seam: record call and order relative to winlog; fail or skip when asked
cat > "$T/sweep.sh" <<SW
#!/bin/sh
echo sweep >> "$T/winlog"
mode="\$(cat "$T/sweep_mode" 2>/dev/null || echo ok)"
case "\$mode" in
  fail) echo "sweep removed= failed=1 free=123"; echo "sweep-fail: bc-guard-red: access denied"; exit 1 ;;
  locked) echo "sweep removed= failed=1 free=4113448960"; echo "sweep-fail: bc-guard-red: used by another process"; echo "sweep-skipped: 1 leftover(s), free=4113448960 >= 1073741824"; exit 2 ;;
esac
echo "sweep removed=bc-guard-red,bc245 failed=0 free=9999999999"
SW
chmod +x "$T/sweep.sh"
printf 'echo guard >> "%s/winlog"\necho "EXIT-GUARD OK relaunch_rounds=1 max_exit_s=0.1"\n' "$T" > "$T/winguard.sh"
chmod +x "$T/winguard.sh"

export PB_REQUIRED_PLATFORMS=android PB_DEFAULT_TASK=tk-0001 PB_CANON="$C" PB_STATE="$S" PB_BUILD_TREE="$T/wt"
export PB_PIPELINE_CMD="bash $T/pipe.sh" PB_HUB_CMD="bash $T/hubcap.sh" PB_MEMINFO="$T/mem.ok"
export PB_WIN_PING_CMD="bash $T/ping.sh" PB_WIN_AGENT_RESTART_CMD=true PB_WIN_RETENTION_CMD="bash $T/ret.sh" PB_WIN_WIPE_CMD=true PB_WIN_BUNDLE_CHECK_CMD=true PB_WIN_BUILD_CMD="bash $T/winbuild.sh" PB_WIN_SCENARIO_CMD="bash $T/winscn.sh" PB_WIN_EXIT_GUARD_CMD="bash $T/winguard.sh"
export STAND_ACCOUNTS_FILE="$T/stand.acc" PB_WINDOWS=1
export PB_WIN_DISK_SWEEP_CMD="bash $T/sweep.sh"
export PB_PUBLISH_ROOT="$T/pub" PB_KEEP_ONE_ROOT="$T/ko" PB_KEEP_ONE_ROLES=x PB_KEEP_ONE_TOOL="$T/keepone.py"
mkdir -p "$T/pub" "$T/bin"
printf '#!/bin/sh\ncase "$1" in *keepone.py) shift;; *) exec /usr/bin/python3 "$@";; esac\n' > "$T/bin/python3"; chmod +x "$T/bin/python3"
export PATH="$T/bin:$PATH"
export PB_DEVICE=dev PB_DEVICE_LOCK="$T/dev.lock" PB_HOMESERVER=http://hs.example PB_CONSOLE_BIN=x PB_SLOT_NAME=s ANDROID_HOME=x FLUTTER_ROOT=x

reset() { rm -f "$T/winlog" "$T/hub" "$T/android_rc" "$T/sweep_mode"; }

newm >/dev/null; bash "$SCRIPT" >/dev/null 2>&1   # baseline

# (a) sweep runs before retention and build on a normal windows step
reset; newm >/dev/null
bash "$SCRIPT" >/dev/null 2>&1
chk "(a) sweep ran before retention and build" "$(tr '\n' ' ' < "$T/winlog")" "ping sweep retention build scenario guard "
chk "(a) verdict still OK" "$(cut -d' ' -f2 "$S/master/windows.line")" "OK"

# (b) failed sweep is named but build still runs (class: like prune)
reset; echo fail > "$T/sweep_mode"; newm >/dev/null
bash "$SCRIPT" >/dev/null 2>&1
chk "(b) build still ran after failed sweep" "$(tr '\n' ' ' < "$T/winlog")" "ping sweep retention build scenario guard "
chk "(b) line names step=disk-sweep" "$(grep -o 'step=[^ ]*' "$S/master/windows.line")" "step=disk-sweep"
chk "(b) verdict FAIL" "$(cut -d' ' -f2 "$S/master/windows.line")" "FAIL"

# (d) locked leftover with room on E: is a skip, not a red step (class: prune=SKIPPED)
reset; echo locked > "$T/sweep_mode"; newm >/dev/null
bash "$SCRIPT" >/dev/null 2>&1
chk "(d) build still ran after skipped sweep" "$(tr '\n' ' ' < "$T/winlog")" "ping sweep retention build scenario guard "
chk "(d) no step named" "$(grep -o 'step=[^ ]*' "$S/master/windows.line")" "step=-"
chk "(d) verdict OK" "$(cut -d' ' -f2 "$S/master/windows.line")" "OK"
chk_contains "(d) log names the skip" "$(cat "$S"/run-*/windows/disk-sweep.log 2>/dev/null)" "sweep-skipped"

# (c) the sweep function keeps the class filter and never targets ewdk/bc-guest/bc-gb
body="$(sed -n '/# START_WIN_DISK_SWEEP_GUEST/,/# END_WIN_DISK_SWEEP_GUEST/p' "$SCRIPT")"
chk_contains "(c) class filter bc-guard-*" "$body" "bc-guard-"
chk_contains "(c) class filter bc-p2-*" "$body" "bc-p2-"
chk_contains "(c) class filter bcNNN" "$body" "bc[0-9]"
# "ewdk" may appear in comments as "never touched"; the removal filter must not match it
filter_line="$(printf '%s' "$body" | grep 'match' | head -1)"
chk_not_contains "(c) filter does not target ewdk" "$filter_line" "ewdk"
chk_not_contains "(c) does not target bc-guest as removal target" "$body" "remove.*bc-guest"
chk_not_contains "(c) does not target bc-gb as removal target" "$body" "remove.*bc-gb"
chk_contains "(c) sweep wired before retention in windows_step" "$(sed -n '/win_disk_sweep_guest/,/PB_WIN_RETENTION_CMD/p' "$SCRIPT")" "PB_WIN_DISK_SWEEP_CMD"

if [ "$fail" -eq 0 ]; then
  echo "ok $total checks"
  exit 0
else
  echo "FAIL $fail/$total"
  exit 1
fi
