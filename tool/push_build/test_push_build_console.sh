#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_PUSH_BUILD_CONSOLE_TEST
# purpose: Check that push_build.sh builds the peer console (bc_console) from the run's own sha.
# intent: Covers: first run builds once and the spare push gets "$STATE/console/bc_console"; a run with the
#   same native/ tree reuses it (no second build); a changed file under native/ rebuilds; a failing build
#   falls back to PB_CONSOLE_BIN without failing the run; PB_CONSOLE_FROM_SHA=0 builds nothing and the
#   push gets PB_CONSOLE_BIN. Stubs only: no cargo, no network.
# context: Usage: tool/push_build/test_push_build_console.sh [script]   (a falsification passes a mutated copy).
# END_PUSH_BUILD_CONSOLE_TEST
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="${1:-$HERE/push_build.sh}"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0; total=0; names=""
chk() { total=$((total+1)); if [ "$2" != "$3" ]; then fail=$((fail+1)); names="$names [$1]"; printf 'FAIL %s: want [%s] got [%s]\n' "$1" "$3" "$2" >&2; fi; }

C="$T/canon.git"; S="$T/state"
git -c init.defaultBranch=master init -q --bare "$C"
G() { GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t git -C "$C" "$@"; }
newm() { # new master commit; $1 = path to add/change a file at (content random), none = tree unchanged
  local p t n b ix="$T/ix"
  if p="$(git -C "$C" rev-parse -q --verify refs/heads/master)"; then
    t="$(git -C "$C" rev-parse "$p^{tree}")"
    if [ -n "${1:-}" ]; then
      b="$(printf '%s' "$RANDOM$RANDOM" | git -C "$C" hash-object -w --stdin)"
      rm -f "$ix"; GIT_INDEX_FILE="$ix" git -C "$C" read-tree "$p"
      GIT_INDEX_FILE="$ix" git -C "$C" update-index --add --cacheinfo "100644,$b,$1"
      t="$(GIT_INDEX_FILE="$ix" git -C "$C" write-tree)"
    fi
    n="$(G commit-tree "$t" -p "$p" -m "m $RANDOM")"
  else
    t="$(git -C "$C" hash-object -t tree -w /dev/null)"; n="$(G commit-tree "$t" -m root)"
  fi
  git -C "$C" update-ref refs/heads/master "$n"; printf '%s' "$n"
}
printf '#!/bin/sh\necho "STAGE stub $1"\nexit 0\n' > "$T/pipe.sh"
printf '#!/bin/sh\ncat >> "%s/hub"\n' "$T" > "$T/hubcap.sh"
printf '#!/bin/sh\nexit 0\n' > "$T/lbuild.sh"
printf 'exec "$@"\n' > "$T/guard.sh"
# console build stub: counts, honours CARGO_TARGET_DIR, fails when $T/cbuild_fail exists
cat > "$T/cbuild.sh" <<EOF
echo x >> "$T/cbuild_count"
[ ! -f "$T/cbuild_fail" ] || exit 1
mkdir -p "\$CARGO_TARGET_DIR/release"
printf '#!/bin/sh\n' > "\$CARGO_TARGET_DIR/release/bc_console"; chmod +x "\$CARGO_TARGET_DIR/release/bc_console"
EOF
# spare stub: records the console path the real spare_node.sh push would ship (BC_CONSOLE_BIN else PB_CONSOLE_BIN)
cat > "$T/fed.sh" <<EOF
[ "\$1" != push ] || echo "\${BC_CONSOLE_BIN:-\$PB_CONSOLE_BIN}" >> "$T/pushed"
case "\$1" in run) echo "GATE=1 REPEAT=3 SCENARIO=OK steps=9 table=/var/tmp/wl-runs/scn-20260101-101010/steps.tsv";; esac
exit 0
EOF
printf 'MemAvailable: 20000000 kB\nSwapFree: 40000000 kB\n' > "$T/mem.ok"
: > "$T/prebuilt"; chmod +x "$T/prebuilt"
export PB_REQUIRED_PLATFORMS=android PB_DEFAULT_TASK=tk-0001 PB_CANON="$C" PB_STATE="$S" PB_BUILD_TREE="$T/wt" PB_PIPELINE_CMD="bash $T/pipe.sh" PB_HUB_CMD="bash $T/hubcap.sh" PB_MEMINFO="$T/mem.ok"
export PB_LINUX=1 PB_LINUX_BUILD_CMD="bash $T/lbuild.sh" PB_SPARE_CMD="bash $T/fed.sh" PB_LINUX_GUARD_CMD="bash $T/guard.sh"
export PB_CONSOLE_BIN="$T/prebuilt" PB_CONSOLE_BUILD_CMD="bash $T/cbuild.sh" PB_HEADLESS=0
unset BC_CONSOLE_BIN PB_CONSOLE_FROM_SHA
verdict() { sed -n 1p "$S/master/verdict3" | cut -d' ' -f2; }
cnt() { [ -f "$T/cbuild_count" ] && wc -l < "$T/cbuild_count" || echo 0; }
last() { tail -1 "$T/pushed" 2>/dev/null; }

newm native/barechat_core/a.rs >/dev/null; bash "$SCRIPT"   # baseline

M1="$(newm native/barechat_core/a.rs)"; bash "$SCRIPT"
chk "first run: one build" "$(cnt)" 1
chk "first run: push gets the cached console" "$(last)" "$S/console/bc_console"
chk "first run: run verdict" "$(verdict)" OK
chk "first run: cached file executable" "$([ -x "$S/console/bc_console" ] && echo y)" y

M2="$(newm)"; bash "$SCRIPT"   # same native/ tree
chk "same tree: no second build" "$(cnt)" 1
chk "same tree: push still gets the cached console" "$(last)" "$S/console/bc_console"

M3="$(newm native/barechat_core/b.rs)"; bash "$SCRIPT"
chk "changed native/: rebuilt" "$(cnt)" 2
chk "changed native/: push gets the cached console" "$(last)" "$S/console/bc_console"

: > "$T/cbuild_fail"; M4="$(newm native/barechat_core/c.rs)"; bash "$SCRIPT"
chk "build fails: tried" "$(cnt)" 3
chk "build fails: push gets PB_CONSOLE_BIN" "$(last)" "$T/prebuilt"
chk "build fails: run verdict not failed" "$(verdict)" OK
chk "build fails: linux line not failed" "$(cut -d' ' -f1,2 "$S/master/linux.line")" "LINUX OK"
rm -f "$T/cbuild_fail"

export PB_CONSOLE_FROM_SHA=0; M5="$(newm native/barechat_core/d.rs)"; bash "$SCRIPT"
chk "FROM_SHA=0: no build" "$(cnt)" 3
chk "FROM_SHA=0: push gets PB_CONSOLE_BIN" "$(last)" "$T/prebuilt"
chk "FROM_SHA=0: run verdict" "$(verdict)" OK

echo "push_build console: $((total-fail))/$total passed${names:+ FAILED:$names}"
[ "$fail" = 0 ]
