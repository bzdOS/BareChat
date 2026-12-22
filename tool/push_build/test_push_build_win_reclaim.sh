#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_PUSH_BUILD_WIN_RECLAIM_TEST
# purpose: Check that push_build.sh drains stale qemu-ga file handles around the
#   Windows lane so a killed run cannot leave the guest's core locked.
# intent: Fakes only (stub pipeline, stub guest commands, temp canon/state). The
#   reclaim seam (PB_WIN_RECLAIM_CMD) records the window it was asked to drain.
#   Covers: (a) normal windows step drains before retention and again before the
#   lane is released (two calls, window from PB_WIN_STALE_WINDOW); (b) PB_WINDOWS=0
#   never drains; (c) a superseded run drains during teardown after the stage tree
#   is killed (supersede path). No guest, no virsh, no reboot.
# context: Usage: tool/push_build/test_push_build_win_reclaim.sh [script]
# END_PUSH_BUILD_WIN_RECLAIM_TEST
set -u
export PB_SUPERSEDE=0
HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="${1:-$HERE/push_build.sh}"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0; total=0
chk() { total=$((total+1)); if [ "$2" != "$3" ]; then fail=$((fail+1)); printf 'FAIL %s: want [%s] got [%s]\n' "$1" "$3" "$2"; else printf 'PASS %s\n' "$1"; fi; }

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
# reclaim seam: record every call (window arg) and its order relative to winlog
cat > "$T/reclaim.sh" <<RS
#!/bin/sh
echo "reclaim \$1" >> "$T/reclaim.log"
echo "reclaim \$1" >> "$T/winlog"
RS
chmod +x "$T/reclaim.sh"

export PB_REQUIRED_PLATFORMS=android PB_DEFAULT_TASK=tk-0001 PB_CANON="$C" PB_STATE="$S" PB_BUILD_TREE="$T/wt"
export PB_PIPELINE_CMD="bash $T/pipe.sh" PB_HUB_CMD="bash $T/hubcap.sh" PB_MEMINFO="$T/mem.ok"
export PB_WIN_PING_CMD="bash $T/ping.sh" PB_WIN_AGENT_RESTART_CMD=true PB_WIN_RETENTION_CMD="bash $T/ret.sh" PB_WIN_WIPE_CMD=true PB_WIN_BUNDLE_CHECK_CMD=true PB_WIN_BUILD_CMD="bash $T/winbuild.sh" PB_WIN_EXIT_GUARD_CMD=true PB_WIN_SCENARIO_CMD="bash $T/winscn.sh"
export STAND_ACCOUNTS_FILE="$T/stand.acc" PB_WINDOWS=1
export PB_WIN_RECLAIM_CMD="bash $T/reclaim.sh" PB_WIN_STALE_WINDOW=777
export PB_PUBLISH_ROOT="$T/pub" PB_KEEP_ONE_ROOT="$T/ko" PB_KEEP_ONE_ROLES=x PB_KEEP_ONE_TOOL="$T/keepone.py"
mkdir -p "$T/pub" "$T/bin"
printf '#!/bin/sh\ncase "$1" in *keepone.py) shift;; *) exec /usr/bin/python3 "$@";; esac\n' > "$T/bin/python3"; chmod +x "$T/bin/python3"
export PATH="$T/bin:$PATH"
export PB_DEVICE=dev PB_DEVICE_LOCK="$T/dev.lock" PB_HOMESERVER=http://hs.example PB_CONSOLE_BIN=x PB_SLOT_NAME=s ANDROID_HOME=x FLUTTER_ROOT=x

reset() { rm -f "$T/winlog" "$T/reclaim.log" "$T/hub" "$T/android_rc"; }

newm >/dev/null; bash "$SCRIPT" >/dev/null 2>&1   # baseline (first tick records BASELINE)

# (a) normal windows step: drain before retention and again at the end (before lane release)
reset; newm >/dev/null
bash "$SCRIPT" >/dev/null 2>&1
chk "(a) reclaim called twice on normal step" "$(wc -l < "$T/reclaim.log" | tr -d ' ')" 2
chk "(a) window passed through" "$(sort -u "$T/reclaim.log")" "reclaim 777"
chk "(a) drain happens before retention and before release" "$(tr '\n' ' ' < "$T/winlog")" "ping reclaim 777 retention build scenario reclaim 777 "

# (b) windows off: never drained
reset; PB_WINDOWS=0 bash "$SCRIPT" >/dev/null 2>&1
chk "(b) windows off: no reclaim" "$( (wc -l < "$T/reclaim.log" 2>/dev/null || echo 0) 2>/dev/null | tr -d ' ')" 0
export PB_WINDOWS=1

# (c) superseded run: reclaim happens during teardown (after kill_tree) while lane still exclusive.
export PB_SUPERSEDE=1 PB_SUPERSEDE_MAX=5 PB_LINUX=1 PB_REQUIRED_PLATFORMS=android,linux
cat > "$T/lbuild.sh" <<LB
#!/bin/sh
echo lbuild >> "$T/llog"
if [ ! -e "$T/moved" ]; then bash "$T/mv.sh" > "$T/moved"; fi
LB
cat > "$T/mv.sh" <<MVEOF
#!/bin/bash
C="$C"; T="$T"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
b="\$(printf '%s' "\$RANDOM\$RANDOM" | git -C "\$C" hash-object -w --stdin)"
ix="\$T/ix.\$\$"; rm -f "\$ix"
if p="\$(git -C "\$C" rev-parse -q --verify refs/heads/master)"; then
  GIT_INDEX_FILE="\$ix" git -C "\$C" read-tree "\$p"
  GIT_INDEX_FILE="\$ix" git -C "\$C" update-index --add --cacheinfo "100644,\$b,lib/f\$RANDOM.txt"
  t="\$(GIT_INDEX_FILE="\$ix" git -C "\$C" write-tree)"; n="\$(git -C "\$C" commit-tree "\$t" -p "\$p" -m "c \$RANDOM")"
else
  GIT_INDEX_FILE="\$ix" git -C "\$C" update-index --add --cacheinfo "100644,\$b,lib/r.txt"
  t="\$(GIT_INDEX_FILE="\$ix" git -C "\$C" write-tree)"; n="\$(git -C "\$C" commit-tree "\$t" -m "root")"
fi
rm -f "\$ix"; git -C "\$C" update-ref refs/heads/master "\$n"; printf '%s' "\$n"
MVEOF
printf 'echo "$1" >> "%s/fedlog"\necho "GATE=1 REPEAT=1 SCENARIO=OK steps=1 table=/x"\n' "$T" > "$T/fed.sh"
printf 'exec "$@"\n' > "$T/guard.sh"
export PB_LINUX_BUILD_CMD="bash $T/lbuild.sh" PB_SPARE_CMD="bash $T/fed.sh" PB_LINUX_GUARD_CMD="bash $T/guard.sh"
# windows build sleeps long enough to be running when supersede hits
cat > "$T/winbuild.sh" <<'WB'
#!/bin/sh
echo build >> "$T/winlog"
sleep 30
echo "OK guest_release: sha=abc zip=z sha256=00"
WB
# pipeline must keep running until supersede is noticed
cat > "$T/pipe.sh" <<'PP'
#!/bin/sh
: > "$3/cores.done"
echo "STAGE stub $1"
sleep 30
exit 0
PP
reset; rm -f "$T/moved" "$T/llog" "$T/fedlog"
newm >/dev/null
bash "$SCRIPT" >/dev/null 2>&1
reclaims=$( (wc -l < "$T/reclaim.log" 2>/dev/null || echo 0) | tr -d ' ')
chk "(c) reclaim ran during superseded run" "$([ "${reclaims:-0}" -ge 1 ] && echo yes || echo no)" yes
sup=$(grep -c $'\tSUPERSEDED\t' "$S/journal.tsv" 2>/dev/null || true)
chk "(c) run was superseded (teardown path exercised)" "$([ "${sup:-0}" -ge 1 ] && echo yes || echo no)" yes

if [ "$fail" = 0 ]; then echo "PASS: $total checks"; exit 0; fi
echo "FAIL: $fail of $total checks"; exit 1
