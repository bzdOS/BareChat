#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_RUN_UNIT
# purpose: Run one command as its own transient systemd service, so that when the command ends nothing it
#   started is left alive on the node.
# intent: A scenario step starts desktop daemons (the session bus, gvfs and its wsdd) that nobody stops. In a
#   `systemd-run --scope` the scope lives until its last process exits, so those daemons stay forever: 147
#   orphaned wsdd processes (1.9 GB) piled up on the spare node in four days. A service is reaped as a whole
#   (KillMode=control-group): when its main process ends systemd kills every process left in its cgroup. This
#   script is the one place that decides how a run is confined; there is no scope mode and no fallback to one.
# input: run_unit.sh [--unit NAME] [--as USER] [--detach] [--mem SIZE] [--nice N] -- command [args...]
#   --unit NAME  the unit name (default: systemd's own run-<id>). Names must start with run-: the node's polkit
#                rule lets the run user manage only run-* units.
#   --as USER    run as USER (default: the caller; only root may name another user).
#   --detach     start the service and return at once (a long-lived server that must outlive the caller);
#                without it the script waits for the service and returns its exit status.
#   --mem SIZE   MemoryMax of the service (default 6G, the fleet's per-run limit).   --nice N  (default 19).
# output: the command's stdout/stderr pass through; exit status is the command's (systemd-run's own failures,
#   such as a refused start, give rc 1 with its message on stderr).
# sideEffects: one transient unit. The caller's exported environment is carried into the service through a
#   mode 0600 file that the service sources and deletes at once, so no value passes through the unit's
#   properties (`systemctl show`) or the command line. The service runs as the caller's user (or --as USER) and that user's group,
#   never as root unless asked: a transient service started by an unprivileged user would otherwise default to root.
# context: FR_SYSTEMD_RUN replaces the systemd-run binary (tests). Needs systemd >= 233 (--working-directory).
# END_RUN_UNIT
set -uo pipefail
unit=""; user=""; detach=0; mem=6G; nice_n=19
while [ $# -gt 0 ]; do
  case "$1" in
    --unit) unit="${2:?run_unit: --unit needs a name}"; shift 2 ;;
    --as) user="${2:?run_unit: --as needs a user}"; shift 2 ;;
    --detach) detach=1; shift ;;
    --mem) mem="${2:?run_unit: --mem needs a size}"; shift 2 ;;
    --nice) nice_n="${2:?run_unit: --nice needs a number}"; shift 2 ;;
    --) shift; break ;;
    *) echo "usage: run_unit.sh [--unit NAME] [--as USER] [--detach] [--mem SIZE] [--nice N] -- command [args...]" >&2; exit 2 ;;
  esac
done
[ $# -gt 0 ] || { echo "usage: run_unit.sh [--unit NAME] [--as USER] [--detach] [--mem SIZE] [--nice N] -- command [args...]" >&2; exit 2; }
case "$unit" in ""|run-*) ;; *) echo "run_unit: unit name '$unit' must start with run-" >&2; exit 2 ;; esac
envf="$(mktemp "${TMPDIR:-/tmp}/run_unit-env.XXXXXX")" || exit 1
trap 'rm -f "$envf"' EXIT
chmod 600 "$envf"; export -p > "$envf"
[ -n "$user" ] || user="$(id -un)"
# another user may not enter the caller's directory
wd="$PWD"; [ "$user" = "$(id -un)" ] || wd=/
opts=(--collect --quiet --uid="$user" --gid="$(id -g "$user")" --working-directory="$wd" -p "MemoryMax=$mem" -p "Nice=$nice_n")
[ -z "$unit" ] || opts+=(--unit="$unit")
[ "$detach" = 1 ] || opts+=(--wait --pipe)
# the service sources the caller's environment, deletes the file, then becomes the command
"${FR_SYSTEMD_RUN:-systemd-run}" "${opts[@]}" bash -c '. "$1"; rm -f "$1"; shift; exec "$@"' run_unit "$envf" "$@" 9>&-
rc=$?
# a detached service reads the file after systemd-run has returned: leave only once it has deleted it
if [ "$detach" = 1 ] && [ "$rc" = 0 ]; then
  for _ in $(seq 100); do [ -e "$envf" ] || break; sleep 0.1; done
  [ ! -e "$envf" ] || { echo "run_unit: the detached service did not read its environment in 10s" >&2; exit 1; }
fi
exit "$rc"
