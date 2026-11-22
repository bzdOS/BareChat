#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Safety wrapper for building on a shared workstation where a camera
# recorder (NVR) matters more than the build. It does not build anything
# itself: it checks, then runs the command given after `--` at low priority
# with bounded memory and parallelism, then checks again.
#
#   tool/linux/guarded_build.sh [options] -- <build command...>
#
# Options (each also settable by the env var in brackets):
#   --nvr-parent REGEX   args pattern of an NVR parent process; repeat for
#                        each parent. At least one is required.   [GUARD_NVR_PARENTS, newline separated]
#   --min-parent-age S   a parent must have run at least S seconds, so a
#                        young look-alike (this very command line) never
#                        counts as a parent.                    [GUARD_MIN_AGE, 3600]
#   --min-ffmpeg N       at least N ffmpeg processes must be running.
#                        ffmpeg children restart, so only their COUNT is
#                        checked; identity is checked on the parents.
#                                                               [GUARD_MIN_FFMPEG, 1]
#   --canary FILE        the file's existence means mains power is out;
#                        nothing starts while it exists and a running build
#                        is stopped as a whole (SIGSTOP to its process group)
#                        and continued, from the live cache, once it is gone
#                                                               [GUARD_CANARY, /run/ups-guard.canary]
#   --max-temp C         package temperature above which the build is
#                        stopped the same way; below C-5 it continues
#                                                               [GUARD_MAX_TEMP, 80]
#   --wait-max S         how long to wait before start for the canary or
#                        the temperature to clear                 [GUARD_WAIT_MAX, 1800]
#   --poll S             seconds between canary/temperature checks while
#                        building                                 [GUARD_POLL, 30]
#   --mem-gb G           address-space limit for the build, GiB   [GUARD_MEM_GB, 6]
#   --jobs N             cargo/cmake/ninja parallelism            [GUARD_JOBS, all cores]
#   --rust-version V     refuse unless `rustc --version` reports V; PATH gets
#                        $HOME/.cargo/bin first                   [GUARD_RUST_VERSION]
#   --where NAME         value of the "where" column              [GUARD_WHERE, host name]
#   --log FILE           stage journal (TSV)                      [GUARD_LOG, guarded_build.stages.tsv]
#
# Journal: one line per stage, tab separated: stage, started_at (UTC), seconds,
# where, temp_start, temp_max (package degrees C, n/a when unreadable). Pauses are
# journaled as stages named pause-canary / pause-temp with their own seconds.
# The build runs in its own session (setsid) so one signal reaches every process of it.
# Exit: 0 build ok and NVR parents unchanged; 2 refused before start;
# 3 build failed; 4 NVR parents changed or gone (the summary line is RED).
set -u

parents=()
[ -n "${GUARD_NVR_PARENTS:-}" ] && while IFS= read -r p; do [ -n "$p" ] && parents+=("$p"); done <<<"$GUARD_NVR_PARENTS"
min_age=${GUARD_MIN_AGE:-3600}; min_ff=${GUARD_MIN_FFMPEG:-1}; canary=${GUARD_CANARY:-/run/ups-guard.canary}
max_temp=${GUARD_MAX_TEMP:-80}
wait_max=${GUARD_WAIT_MAX:-1800}; poll=${GUARD_POLL:-30}; mem_gb=${GUARD_MEM_GB:-6}; jobs=${GUARD_JOBS:-$(nproc)}
rust_v=${GUARD_RUST_VERSION:-}; where=${GUARD_WHERE:-$(hostname -s 2>/dev/null || echo unknown)}
log=${GUARD_LOG:-guarded_build.stages.tsv}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --nvr-parent) parents+=("$2"); shift 2 ;;
    --min-parent-age) min_age=$2; shift 2 ;;
    --min-ffmpeg) min_ff=$2; shift 2 ;;
    --canary) canary=$2; shift 2 ;;
    --max-temp) max_temp=$2; shift 2 ;;
    --wait-max) wait_max=$2; shift 2 ;;
    --poll) poll=$2; shift 2 ;;
    --mem-gb) mem_gb=$2; shift 2 ;;
    --jobs) jobs=$2; shift 2 ;;
    --rust-version) rust_v=$2; shift 2 ;;
    --where) where=$2; shift 2 ;;
    --log) log=$2; shift 2 ;;
    --) shift; break ;;
    *) echo "guarded_build: unknown option $1" >&2; exit 2 ;;
  esac
done
[ "$#" -ge 1 ] || { echo "guarded_build: no build command after --" >&2; exit 2; }
[ "${#parents[@]}" -ge 1 ] || { echo "guarded_build: REFUSED: no --nvr-parent given" >&2; exit 2; }

refuse() { echo "guarded_build: REFUSED: $*" >&2; exit 2; }
now() { date -u +%Y-%m-%dT%H:%M:%SZ; }
stage_t0=0; stage_name=; stage_at=
stage_begin() { stage_name=$1; stage_at=$(now); stage_t0=$SECONDS; }
temp_max=n/a; temp_start=n/a
stage_end() { printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$stage_name" "$stage_at" "$((SECONDS - stage_t0))" "$where" "$temp_start" "$temp_max" | tee -a "$log"; }

# ps rows: pid etimes lstart(5 words) comm args...
ps_rows() { LC_ALL=C ps -eo pid=,etimes=,lstart=,comm=,args=; }
ffmpeg_count() { ps_rows | awk '$8=="ffmpeg"{n++} END{print n+0}'; }
# "pid@lstart" of every long-running process whose args match REGEX, sorted.
parent_ids() {
  ps_rows | awk -v re="$1" -v age="$min_age" -v me="$$" '
    $1!=me && $2>=age { a=""; for(i=9;i<=NF;i++) a=a (i>9?" ":"") $i
      if (a ~ re) print $1 "@" $3" "$4" "$5" "$6" "$7 }' | sort
}
snapshot() { local p; for p in "${parents[@]}"; do printf '%s => %s\n' "$p" "$(parent_ids "$p" | paste -sd, -)"; done; }
load1() { LC_ALL=C uptime | sed -n 's/.*load average[s]*: *\([0-9.]*\).*/\1/p'; }
# Package temperature, whole degrees; "n/a" when no sensor can be read.
temp() {
  local t
  t=$(LC_ALL=C sensors 2>/dev/null | sed -n 's/^Package id 0: *+\{0,1\}\([0-9]*\).*/\1/p' | head -1)
  if [ -z "$t" ]; then
    local z
    for z in "${GUARD_THERMAL_ROOT:-/sys/class/thermal}"/thermal_zone*; do
      [ "$(cat "$z/type" 2>/dev/null)" = x86_pkg_temp ] && { t=$(( $(cat "$z/temp") / 1000 )); break; }
    done
  fi
  echo "${t:-n/a}"
}
over_temp() { [ "$1" != n/a ] && [ "$1" -gt "$max_temp" ]; }
note_temp() { [ "$1" = n/a ] && return 0; if [ "$temp_max" = n/a ] || [ "$1" -gt "$temp_max" ]; then temp_max=$1; fi; }

# --- preflight -------------------------------------------------------------
stage_begin preflight
before=$(snapshot)
while IFS= read -r line; do
  case "$line" in *"=> ") refuse "NVR parent not found (pattern: ${line%% =>*}); not starting" ;; esac
done <<<"$before"
ff=$(ffmpeg_count)
[ "$ff" -ge "$min_ff" ] || refuse "only $ff ffmpeg running, need $min_ff; not starting"
if [ -n "$rust_v" ]; then
  PATH="$HOME/.cargo/bin:$PATH"; export PATH
  got=$(rustc --version 2>/dev/null | awk '{print $2}')
  [ "$got" = "$rust_v" ] || refuse "rustc is '${got:-none}', need $rust_v; install it with rustup first"
fi
l0=$(load1); waited=0; temp_start=$(temp); note_temp "$temp_start"
while [ -e "$canary" ] || over_temp "$temp_start"; do
  [ "$waited" -lt "$wait_max" ] || refuse "power canary present or temperature $temp_start above $max_temp after ${waited}s; not starting"
  echo "guarded_build: waiting (canary: $([ -e "$canary" ] && echo present || echo absent), temp $temp_start)" >&2
  sleep "$poll"; waited=$((waited + poll)); temp_start=$(temp); note_temp "$temp_start"
done
stage_end
echo "guarded_build: before: load1=$l0 temp=$temp_start ffmpeg=$ff"; echo "$before"

# --- build -------------------------------------------------------------------
stage_begin build
temp_max=$temp_start
export CARGO_BUILD_JOBS=$jobs CMAKE_BUILD_PARALLEL_LEVEL=$jobs MAKEFLAGS="-j$jobs"
pidfile=$(mktemp)
# Own session: the child is its process-group leader, so -PID reaches the whole build.
setsid bash -c 'echo $$ >"$1"; shift; ulimit -v $(( $1 * 1024 * 1024 )) || exit 125; shift; exec nice -n 19 ionice -c3 "$@"' _ "$pidfile" "$mem_gb" "$@" &
bpid=$!
while [ ! -s "$pidfile" ] && kill -0 "$bpid" 2>/dev/null; do sleep 0.05; done
pg=$(cat "$pidfile"); rm -f "$pidfile"
trap 'kill -CONT -- "-$pg" 2>/dev/null; kill -TERM -- "-$pg" 2>/dev/null' INT TERM
paused=; pause_at=; pause_t0=0; since=0
while kill -0 "$bpid" 2>/dev/null; do
  sleep 1; since=$((since + 1))
  [ "$since" -ge "$poll" ] || continue
  since=0
  t=$(temp); note_temp "$t"
  why=
  [ -e "$canary" ] && why=canary
  if over_temp "$t"; then why=temp
  elif [ "$paused" = temp ] && [ "$t" != n/a ] && [ "$t" -gt $((max_temp - 5)) ]; then why=temp; fi
  if [ -n "$why" ] && [ -z "$paused" ]; then
    kill -STOP -- "-$pg" 2>/dev/null
    paused=$why; pause_at=$(now); pause_t0=$SECONDS
    echo "guarded_build: STOP whole build ($why, temp $t)"
  elif [ -z "$why" ] && [ -n "$paused" ]; then
    kill -CONT -- "-$pg" 2>/dev/null
    printf 'pause-%s\t%s\t%s\t%s\t%s\t%s\n' "$paused" "$pause_at" "$((SECONDS - pause_t0))" "$where" "$t" "$temp_max" | tee -a "$log"
    echo "guarded_build: CONTINUE build (temp $t)"; paused=
  fi
done
wait "$bpid"; rc=$?
trap - INT TERM
stage_end

# --- postflight ----------------------------------------------------------------
stage_begin postcheck
after=$(snapshot); ff2=$(ffmpeg_count); l1=$(load1); temp_start=$(temp); temp_max=$temp_start
stage_end
echo "guarded_build: after: load1=$l1 temp=$temp_start ffmpeg=$ff2"; echo "$after"
nvr=ok
[ "$after" = "$before" ] || nvr=CHANGED
[ "$ff2" -ge "$min_ff" ] || nvr=CHANGED
if [ "$nvr" != ok ]; then
  echo "guarded_build: RED: NVR parents or ffmpeg changed during the build (build rc=$rc)"; exit 4
fi
if [ "$rc" -ne 0 ]; then echo "guarded_build: RED: build failed rc=$rc, NVR parents unchanged"; exit 3; fi
echo "guarded_build: GREEN: build ok, NVR parents unchanged (load1 $l0 -> $l1, ffmpeg $ff -> $ff2)"
