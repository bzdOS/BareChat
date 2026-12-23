#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_NODE_CMD
# purpose: The controller push_build calls for the Linux lane (PB_SPARE_CMD): `push <sha>`, `run <sha>`,
#   `pull <scn-id>` against the spare node reached by SPARE_SSH.
# intent: push and pull are the unchanged spare_node.sh; run starts node_run.sh, which the push has already shipped
#   to the node inside the build's scenario sources (tool/scenario is part of them), so a step is confined by
#   run_unit.sh and leaves nothing behind. Same environment, same output (the node's GATE=... line, rc 0 only on a
#   green scenario) as spare_node.sh run.
# input: node_cmd.sh run <sha>; push and pull as in spare_node.sh. Env: SPARE_SSH, SPARE_STORE, SPARE_SRC_ROOT,
#   SPARE_RUNS, SPARE_MODE (lite|full), WL_MEDIA WL_MEDIA_LARGE WL_AGENT (0|1, forwarded), FR_ENV_FILE.
#   run keeps the remote command's stdin open and silent (SPARE_WATCH_STDIN=1): it ends only when this script or its
#   ssh dies, and node_run.sh then stops the run on the node. SPARE_SSH must forward stdin (push already pipes through it).
# output: run prints the node's GATE= line on stdout and the node's whole output on stderr.
# context: spare_node.sh lives in tool/linux (frozen, being removed); push and pull move here when it goes.
# END_NODE_CMD
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
SSH="${SPARE_SSH:-}"
STORE="${SPARE_STORE:-/var/tmp/barechat-builds}"
SRC_ROOT="${SPARE_SRC_ROOT:-/var/tmp}"
RUNS="${SPARE_RUNS:-/var/tmp/wl-runs}"
RUN_SWITCHES="WL_MEDIA WL_MEDIA_LARGE WL_AGENT"
die() { echo "node_cmd.sh: $*" >&2; exit 1; }

cmd_run() {
  local sha="${1:-}" full s8 rc last out sw fwd="" pipe hold rd
  [[ "$sha" =~ ^[0-9a-f]{7,40}$ ]] || die "run: <sha> must be a hex commit id"
  case "${SPARE_MODE:-}" in ""|lite|full) ;; *) die "run: SPARE_MODE must be lite or full" ;; esac
  [ -n "$SSH" ] || die "SPARE_SSH is not set (the ssh command that reaches the spare node)"
  for sw in $RUN_SWITCHES; do
    [ -n "${!sw:-}" ] || continue
    case "${!sw}" in 0|1) fwd="$fwd $sw='${!sw}'" ;; *) die "run: $sw must be 0 or 1" ;; esac
  done
  full="$(git -C "$here" rev-parse "$sha^{commit}")" || die "run: unknown commit $sha"
  s8="${full:0:8}"
  $SSH "test -d '$STORE/$s8' || { echo 'node_cmd.sh: run: $s8 is not pushed' >&2; exit 3; }" || die "run: $s8 is not on the node (push first)"
  out="$(mktemp "${TMPDIR:-/tmp}/node-run.XXXXXX")"
  # a pipe nobody writes to, held open by this shell: its far end on the node sees EOF only when this side is gone
  # (a killed ssh does not end the remote command by itself)
  pipe="$out.stdin"; mkfifo "$pipe" || die "run: cannot make $pipe"
  exec {hold}<>"$pipe" {rd}<"$pipe"; rm -f "$pipe"
  $SSH "SPARE_WATCH_STDIN=1 SPARE_STORE='$STORE' SPARE_SRC_ROOT='$SRC_ROOT' SPARE_RUNS='$RUNS' ${SPARE_MODE:+SPARE_MODE='$SPARE_MODE'}$fwd ${FR_ENV_FILE:+FR_ENV_FILE='$FR_ENV_FILE'} bash '$SRC_ROOT/wl-scn-src-$s8/tool/scenario/node_run.sh' $s8" <&"$rd" {hold}>&- > "$out" 2>&1
  rc=$?
  exec {hold}>&- {rd}<&-
  cat "$out" >&2
  last="$(grep '^GATE=' "$out" | tail -1)"
  rm -f "$out"
  [ -n "$last" ] || die "run: no GATE= line from the node (rc=$rc)"
  printf '%s\n' "$last"
  return "$rc"
}

case "${1:-}" in
  run) shift; cmd_run "$@" ;;
  push|pull) exec bash "$here/../linux/spare_node.sh" "$@" ;;
  *) echo "usage: node_cmd.sh push <sha> | run <sha> | pull <scn-id>" >&2; exit 2 ;;
esac
