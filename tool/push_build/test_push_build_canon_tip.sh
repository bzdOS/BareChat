#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_PUSH_BUILD_CANON_TIP_TEST
# purpose: Prove that a tick reads the canon master tip without git ls-remote.
# intent: ls-remote goes through upload-pack, which refuses a linked worktree whose admin
#   directory has another owner ("detected dubious ownership") even when safe.directory is
#   set. That cannot be reproduced without a second owner, so a git wrapper first in PATH
#   exits 128 with that message on ls-remote and passes everything else to the real git.
#   The canon is a normal repository made with git init --separate-git-dir (non-bare); the
#   tick must still baseline and then build the new master tip.
# context: Usage: tool/push_build/test_push_build_canon_tip.sh [script]
# END_PUSH_BUILD_CANON_TIP_TEST
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="${1:-$HERE/push_build.sh}"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0; total=0
chk() { total=$((total+1)); if [ "$2" = "$3" ]; then :; else fail=$((fail+1)); printf 'FAIL %s: want [%s] got [%s]\n' "$1" "$3" "$2" >&2; fi; }
REAL="$(command -v git)"
mkdir -p "$T/bin"
printf '#!/bin/sh\nfor a in "$@"; do\n  if [ "$a" = ls-remote ]; then echo "fatal: detected dubious ownership in repository" >&2; exit 128; fi\ndone\nexec %s "$@"\n' "$REAL" > "$T/bin/git"
chmod +x "$T/bin/git"
R="$T/canon"; mkdir -p "$R"
"$REAL" -c init.defaultBranch=master init -q --separate-git-dir "$T/canon.gitdir" "$R"
g() { "$REAL" -C "$R" -c user.email=t@t -c user.name=t "$@"; }
g commit -q --allow-empty -m base
printf '#!/bin/sh\necho "$1 $2" >> "%s/runs"\necho "STAGE stub OK"\n' "$T" > "$T/pipe.sh"
printf '#!/bin/sh\ncat >> "%s/hub"\n' "$T" > "$T/hubcap.sh"; chmod +x "$T/pipe.sh" "$T/hubcap.sh"
printf 'MemAvailable: 20000000 kB\nSwapFree: 40000000 kB\n' > "$T/mem.ok"
export PB_REQUIRED_PLATFORMS=android PB_DEFAULT_TASK=tk-0001 PB_CANON="$R" PB_STATE="$T/state" PB_BUILD_TREE="$T/wt" PB_PIPELINE_CMD="$T/pipe.sh" PB_HUB_CMD="$T/hubcap.sh" PB_MEMINFO="$T/mem.ok"
tick() { PATH="$T/bin:$PATH" bash "$SCRIPT" > "$T/out" 2>&1; }
tick
B="$(g rev-parse master)"
chk "baseline names the master tip" "$(grep -c "BASELINE: master tip ${B:0:12}" "$T/state/tick.log")" 1
g commit -q --allow-empty -m next; M="$(g rev-parse master)"
tick
chk "the new master tip was built" "$(cut -d' ' -f1 "$T/runs" 2>/dev/null | grep -c "$M")" 1
printf 'total %s, failed %s\n' "$total" "$fail"
[ "$fail" = 0 ] && echo "PASS test_push_build_canon_tip" || { echo "FAIL test_push_build_canon_tip"; exit 1; }
