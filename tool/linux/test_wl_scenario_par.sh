#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_TEST_WL_SCENARIO_PAR
# purpose: Runs tool/linux/test_wl_scenario.sh in parallel shards (the serial run is ~35 min), same cases, same verdicts.
# intent: Each shard is one run of test_wl_scenario.sh with WL_TEST_SECTIONS=<sections>: its own mktemp $tmp, its own stub
#   ports and pids (the test keeps no global state: ports are bound on 0, pid files live in $tmp). Sections are split by the
#   measured cost below (greedy, longest first). Prints the same final line as the serial test, `TEST: OK n/n` or
#   `TEST: FAIL k of n: names`, exit 0/1. A shard that crashed, printed no SHARD line, saw another case total, or a
#   section list that does not cover every case is a FAIL, never a silent pass. Refuses to start while another
#   test_wl_scenario.sh runs. WL_PAR_SHARDS=<n> sets the shard count (default nproc/2, at most 8).
# END_TEST_WL_SCENARIO_PAR
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
test_sh="${WL_PAR_TEST:-$here/test_wl_scenario.sh}"

# measured seconds per section (position of the `sec` call in test_wl_scenario.sh, 1..N); regenerate with WL_PAR_PROFILE=1
WEIGHTS=(17 19 17 19 17 21 39 132 17 16 17 30 17 21 16 0 3 33 4 17 52 2 45 25 80 16 1 0 3 4 16 20 2 31 1 31 0 27 65 105 71 77 23 70 70 72 16 52 63 1 130 33)
nsec=${#WEIGHTS[@]}

# refuse a second run: read-only look at the process table (the runner's own name does not contain test_wl_scenario.sh)
mine=" $$ $PPID "
for p in $(pgrep -f 'test_wl_scenario\.sh' 2>/dev/null); do
  case "$mine" in *" $p "*) continue;; esac
  echo "TEST: FAIL another test_wl_scenario.sh run is in progress (pid $p); not starting"; exit 1
done

nproc_n="$(nproc 2>/dev/null || echo 4)"
shards="${WL_PAR_SHARDS:-$((nproc_n / 2))}"
[ "$shards" -gt 8 ] && [ -z "${WL_PAR_SHARDS:-}" ] && shards=8
[ "$shards" -lt 1 ] && shards=1
[ "$shards" -gt "$nsec" ] && shards=$nsec

# sections that read what an earlier section left ($table1, $ev, $tmp/stdin, the last run's pids): they must run in the SAME
# shard, in order. Each entry "a b" = section b needs section a (found by the first parallel profile run: 8 needs 1,
# 16 needs 15, 50 needs 49). Everything else is independent.
COUPLES=("1 8" "15 16" "49 50")

# items = a section, or a coupled set of sections; greedy longest-first split of the items into $shards groups
declare -A part
for ((i = 1; i <= nsec; i++)); do part[$i]="$i"; done
for c in "${COUPLES[@]}"; do set -- $c; part[$1]="$1,$2"; unset "part[$2]"; done
declare -a load grp
for ((s = 0; s < shards; s++)); do load[s]=0; grp[s]=""; done
items="$(for k in "${!part[@]}"; do w=0; for x in ${part[$k]//,/ }; do w=$((w + ${WEIGHTS[x-1]})); done; echo "$w $k"; done | sort -k1,1nr -k2,2n)"
while read -r w k; do
  best=0
  for ((s = 1; s < shards; s++)); do [ "${load[s]}" -lt "${load[best]}" ] && best=$s; done
  load[best]=$((load[best] + w + 1)); grp[best]="${grp[best]:+${grp[best]},}${part[$k]}"
done <<<"$items"

work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
t0=$SECONDS
pids=()
for ((s = 0; s < shards; s++)); do
  WL_TEST_SECTIONS="${grp[s]}" nice -n19 ionice -c3 bash "$test_sh" >"$work/s$s.out" 2>"$work/s$s.err" &
  pids[s]=$!
done
declare -a rc
for ((s = 0; s < shards; s++)); do wait "${pids[s]}"; rc[s]=$?; done

total=""; ran_sum=0; bad=""; crashed=""
for ((s = 0; s < shards; s++)); do
  line="$(grep -a '^SHARD: ' "$work/s$s.out" | tail -1)"
  if [ -z "$line" ]; then crashed="$crashed shard$s(no_SHARD_line,rc=${rc[s]})"; continue; fi
  m="${line#*marks=}"; m="${m%% *}"; r="${line#*ran=}"; r="${r%% *}"; tt="${line#*total=}"; tt="${tt%% *}"
  b="${line#*bad=}"; b="${b%% *}"
  if [ "$m" != "$nsec" ]; then crashed="$crashed shard$s(marks_${m}_expected_${nsec})"; continue; fi
  if [ -z "$total" ]; then total=$tt; elif [ "$total" != "$tt" ]; then crashed="$crashed shard$s(total_${tt}_vs_${total})"; continue; fi
  ran_sum=$((ran_sum + r))
  if [ -n "$b" ]; then bad="$bad ${b//,/ }"; [ "${rc[s]}" = 0 ] && crashed="$crashed shard$s(bad_but_rc0)"
  else [ "${rc[s]}" != 0 ] && crashed="$crashed shard$s(rc=${rc[s]}_without_bad)"; fi
  if [ -n "${WL_PAR_PROFILE:-}" ]; then echo "shard$s: ${line#*secs=}" >&2; fi
done
[ -n "${WL_PAR_VERBOSE:-}" ] && echo "shards=$shards wall=$((SECONDS - t0))s groups: ${grp[*]}" >&2
if [ -z "$crashed" ] && [ "$ran_sum" != "${total:-x}" ]; then crashed="$crashed cases_run_${ran_sum}_of_${total:-none}"; fi

if [ -n "$crashed" ]; then
  echo "TEST: FAIL shard problem:$crashed${bad:+ failed cases:$bad}"; exit 1
fi
if [ -z "$bad" ]; then echo "TEST: OK $total/$total"; exit 0; fi
echo "TEST: FAIL $(echo $bad | wc -w) of $total:$bad"; exit 1
