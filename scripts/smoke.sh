#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# purpose: fast acceptance smoke for a change: generation gate, dart analyze on touched files, core unit tests if native/ was touched. No flutter test.
# input: <patch-file | git-range> [--dry]; patch file = unified diff, range = e.g. main..HEAD. --dry prints the plan and runs nothing.
# output: one summary line "smoke: ... OK|FAIL <secs>s"; rc 0 ok, 1 a step failed, 2 usage.
set -u
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT" || exit 2
DRY=0; SRC=""
for a in "$@"; do case "$a" in --dry) DRY=1;; *) SRC="$a";; esac; done
[ -n "$SRC" ] || { echo "usage: scripts/smoke.sh <patch-file|git-range> [--dry]" >&2; exit 2; }

if [ -f "$SRC" ]; then
  FILES="$(sed -n 's#^+++ b/##p' "$SRC" | sort -u)"
else
  FILES="$(git diff --name-only --diff-filter=d "$SRC" 2>/dev/null)" || { echo "smoke: bad range $SRC" >&2; exit 2; }
fi
[ -n "$FILES" ] || { echo "smoke: no touched files in $SRC" >&2; exit 2; }
DART="$(printf '%s\n' "$FILES" | grep '\.dart$' || true)"
NATIVE=0; printf '%s\n' "$FILES" | grep -q '^native/' && NATIVE=1

echo "touched: $(printf '%s\n' "$FILES" | wc -l) file(s), $(printf '%s\n' "$DART" | grep -c .) dart, native=$NATIVE"
printf '%s\n' "$FILES" | sed 's/^/  /'
if [ "$DRY" = 1 ]; then
  echo "plan: check_generated.sh"
  [ -n "$DART" ] && echo "plan: dart analyze (touched dart files)"
  [ "$NATIVE" = 1 ] && echo "plan: cargo test -p barechat_core --lib"
  exit 0
fi

t0=$(date +%s); fail=""
step() { local name=$1; shift; if "$@"; then echo "step ok: $name"; else echo "step FAILED: $name"; fail="$fail $name"; fi; }
step generated scripts/check_generated.sh
if [ -n "$DART" ]; then
  EXIST="$(for f in $DART; do [ -f "$f" ] && echo "$f"; done)"
  # shellcheck disable=SC2086
  [ -n "$EXIST" ] && step analyze dart analyze --fatal-infos $EXIST
fi
if [ "$NATIVE" = 1 ]; then
  step core-tests env -u http_proxy -u https_proxy -u HTTP_PROXY -u HTTPS_PROXY NO_PROXY='*' no_proxy='*' \
    cargo test -p barechat_core --lib --manifest-path native/barechat_core/Cargo.toml
fi
t1=$(date +%s)
if [ -z "$fail" ]; then echo "smoke: OK $((t1 - t0))s"; exit 0; fi
echo "smoke: FAIL$fail $((t1 - t0))s"; exit 1
