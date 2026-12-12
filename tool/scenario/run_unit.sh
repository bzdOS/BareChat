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
#   The service belongs to the caller's own systemd user manager (`systemd-run --user`): it needs no polkit rule
#   and can never run as root. (The system manager would need a rule letting the run user start units, and a
#   transient service started that way runs as root unless --uid is given: a way to become root.)
# input: run_unit.sh [--unit NAME] [--as USER] [--detach] [--mem SIZE] [--nice N] -- command [args...]
#   --unit NAME  the unit name (default: systemd's own run-<id>). Names must start with run-, so that a run's
#                units are told apart from the node's own.
#   --as USER    root only: start the service in the system manager as USER. Without it the service lives in the
#                caller's own user manager and runs as the caller.
#   --detach     start the service and return at once (a long-lived server that must outlive the caller);
#                without it the script waits for the service and returns its exit status. A detached service
#                of a user manager lives only while that manager runs, so the caller's user must have lingering
#                on (`loginctl enable-linger USER`, a one-time setup of the node); without it the script refuses.
#   --mem SIZE   MemoryMax of the service (default 6G, the fleet's per-run limit).   --nice N  (default 19).
# output: the command's stdout/stderr pass through; exit status is the command's (systemd-run's own failures,
#   such as a refused start, give rc 1 with its message on stderr).
# sideEffects: one transient unit. The caller's exported environment is carried into the service through a
#   mode 0600 file that the service sources and deletes at once, so no value passes through the unit's
#   properties (`systemctl show`) or the command line. The service runs as the caller (or, for root, as --as USER
#   and that user's group), never as root unless root asked for it.
# context: FR_SYSTEMD_RUN replaces the systemd-run binary, FR_LOGINCTL the loginctl binary (tests). Needs
#   systemd >= 233 (--working-directory). The user manager is always reached at /run/user/UID (its runtime
#   directory and bus), whatever bus address the caller inherited (a desktop session's bus is not the manager's).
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
opts=(--collect --quiet -p "MemoryMax=$mem" -p "Nice=$nice_n")
if [ -n "$user" ]; then
  # the system manager: only root may start a service as somebody else, and it must not enter the caller's directory
  [ "$(id -u)" = 0 ] || { echo "run_unit: --as is for root; a service of $(id -un) runs as $(id -un)" >&2; exit 2; }
  opts+=(--uid="$user" --gid="$(id -g "$user")" --working-directory=/)
else
  # the caller's own user manager
  opts+=(--user --working-directory="$PWD")
  uid="$(id -u)"
  export XDG_RUNTIME_DIR="/run/user/$uid" DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$uid/bus"
  if [ "$detach" = 1 ] && [ "$("${FR_LOGINCTL:-loginctl}" show-user "$uid" -p Linger --value 2>/dev/null)" != yes ]; then
    echo "run_unit: a detached service of $(id -un) dies with the user manager; run once on this node: loginctl enable-linger $(id -un)" >&2
    exit 1
  fi
fi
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
