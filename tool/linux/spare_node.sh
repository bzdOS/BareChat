#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_SPARE_NODE
# purpose: Move one Linux build and its scenario to the spare node and bring one
#   run's evidence back. Verbs: push <sha>, run <sha>, pull <scn-id>. run starts spare_node_run.sh
#   for an already pushed build over $SPARE_SSH, shows its output on stderr, prints its last
#   `GATE=.. REPEAT=.. SCENARIO=..` line on stdout and returns the run's exit code.
# intent: push delivers SPARE_BUNDLE through the standard `build.sh deliver-only` (BASE.txt
#   and MANIFEST.sha256 come from there, not from here), refuses when the commit in BASE.txt
#   is not <sha>, copies the tree to $SPARE_STORE/<sha8>, ships the scenario sources of <sha>
#   (git archive of tool/linux, tool/scenario, tool/showcase, lib/l10n/intl_{en,ru}.arb, scripts/stand_accounts.sh, scripts/leftover_check.py) to $SPARE_SRC_ROOT/wl-scn-src-<sha8>, checks MANIFEST on the node, installs
#   spare_node_run.sh next to the store, and leaves at most 3 builds on the node: the new one, the
#   previous one and the last green (file GREEN, written by spare_node_run.sh). Each removal prints
#   `removed: <name>, <sha>, <reason>`. pull copies $SPARE_RUNS/<scn-id> to $SPARE_PULL_DIR
#   (scenario log, app logs, input log, steps.tsv, frames) and keeps the last 5 pulled runs.
#   When BC_CONSOLE_BIN (else PB_CONSOLE_BIN) names an executable file, push ships it as $SPARE_STORE/<sha8>/bc_console
#   inside the same MANIFEST-checked placement (spare_node_run.sh exports it as WL_CONSOLE_BIN); neither set: no
#   console is shipped; set but not an executable file: push fails naming the variable.
# context: Env: SPARE_MODE (run only: lite|full, passed to spare_node_run.sh; unset = its default), SPARE_SSH (required, no default, e.g. "ssh <node>"; called as $SPARE_SSH "<remote shell>", stdin
#   is passed through; tests put a stub that runs the command locally), SPARE_BUNDLE (bundle
#   dir, default build/linux/x64/release/bundle), SPARE_STORE, SPARE_SRC_ROOT, SPARE_RUNS,
#   SPARE_PULL_DIR, SPARE_KEEP_RUNS (5). Run from a checkout whose HEAD is <sha>. Runs
#   nothing on the node but file operations; the run itself is spare_node_run.sh.
# END_SPARE_NODE
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
SSH="${SPARE_SSH:-}"
STORE="${SPARE_STORE:-/var/tmp/barechat-builds}"
SRC_ROOT="${SPARE_SRC_ROOT:-/var/tmp}"
RUNS="${SPARE_RUNS:-/var/tmp/wl-runs}"
PULL_DIR="${SPARE_PULL_DIR:-/var/tmp/barechat/spare-runs}"
KEEP_RUNS="${SPARE_KEEP_RUNS:-5}"
# placing a build waits for the node run lock: replacing STORE/<sha8> under a running app breaks the run
LOCK_WAIT="${SPARE_PUSH_LOCK_WAIT:-2400}"
# scenario on/off switches cmd_run forwards to the node when set in the caller's environment (each must be 0 or 1)
RUN_SWITCHES="WL_MEDIA WL_MEDIA_LARGE WL_AGENT"
die() { echo "spare_node.sh: $*" >&2; exit 1; }
rsh() { [ -n "$SSH" ] || die "SPARE_SSH is not set (the ssh command that reaches the spare node)"; $SSH "$@"; }

usage() { echo "usage: spare_node.sh push <sha> | run <sha> | pull <scn-id>" >&2; exit 2; }

# Remote retention. Args: store src_root new_name. Prints one line per removal.
RETAIN='
store="$1"; srcroot="$2"; new="$3"; cd "$store" || exit 1
green=""; [ -f GREEN ] && green="$(tr -d "\n" < GREEN)"
prev=""
for d in $(ls -1t); do
  [ -d "$d" ] && [ -f "$d/BASE.txt" ] || continue
  [ "$d" = "$new" ] && continue
  prev="$d"; break
done
for d in $(ls -1t); do
  [ -d "$d" ] && [ -f "$d/BASE.txt" ] || continue
  if [ "$d" = "$new" ] || [ "$d" = "$prev" ] || [ "$d" = "$green" ]; then continue; fi
  sha="$(sed -n "s/^commit:[[:space:]]*\([0-9a-f]*\).*/\1/p" "$d/BASE.txt" | head -1)"
  rm -rf -- "$store/$d" "$srcroot/wl-scn-src-$d"
  echo "removed: $d, ${sha:-unknown}, not the new build, the previous one or the last green"
done
'

cmd_push() {
  local sha="${1:-}" full bundle stage s8 repo
  [[ "$sha" =~ ^[0-9a-f]{7,40}$ ]] || die "push: <sha> must be a hex commit id"
  repo="$(git -C "$here" rev-parse --show-toplevel)" || die "not in a git checkout"
  full="$(git -C "$repo" rev-parse "$sha^{commit}")" || die "push: unknown commit $sha"
  [ "$(git -C "$repo" rev-parse HEAD)" = "$full" ] || die "push: HEAD of $repo is not $sha (deliver-only records HEAD)"
  s8="${full:0:8}"
  bundle="${SPARE_BUNDLE:-$repo/build/linux/x64/release/bundle}"
  [ -x "$bundle/barechat" ] || die "push: $bundle has no barechat executable"
  stage="$(mktemp -d)"; trap 'rm -rf "$stage"' RETURN
  (cd "$repo" && BARECHAT_BUNDLE_STORE="$stage" bash tool/linux/build.sh deliver-only "$bundle") >&2 \
    || die "push: build.sh deliver-only failed"
  [ -f "$stage/latest/BASE.txt" ] && [ -f "$stage/latest/MANIFEST.sha256" ] || die "push: no BASE.txt/MANIFEST.sha256 after deliver-only"
  grep -q "^commit:[[:space:]]*$full" "$stage/latest/BASE.txt" || die "push: BASE.txt does not carry commit $full"
  # the peer console of the media steps travels in the same checked placement: it is added to the build
  # and to MANIFEST.sha256, so the node's manifest check covers it
  local cvar="" cbin=""
  if [ -n "${BC_CONSOLE_BIN:-}" ]; then cvar=BC_CONSOLE_BIN; cbin="$BC_CONSOLE_BIN"
  elif [ -n "${PB_CONSOLE_BIN:-}" ]; then cvar=PB_CONSOLE_BIN; cbin="$PB_CONSOLE_BIN"; fi
  if [ -n "$cvar" ]; then
    [ -f "$cbin" ] && [ -x "$cbin" ] || die "push: $cvar ($cbin) is not an executable file"
    cp -- "$cbin" "$stage/latest/bc_console" || die "push: copying $cvar failed"
    chmod 755 "$stage/latest/bc_console"
    (cd "$stage/latest" && sha256sum ./bc_console >> MANIFEST.sha256) || die "push: adding the console to MANIFEST.sha256 failed"
  fi
  # each push stages under its own name: a second push of the same sha must not delete the
  # staging of the first one between its manifest check and its move
  local in=".in-$s8.$$.$(date +%s)"
  tar -C "$stage/latest" -cf - . | rsh "set -e; rm -rf '$STORE/$in'; mkdir -p '$STORE/$in'; tar -C '$STORE/$in' -xf -" \
    || die "push: copying the build failed"
  rsh "cd '$STORE/$in' && sha256sum -c --quiet MANIFEST.sha256" >&2 \
    || { rsh "rm -rf '$STORE/$in'"; die "push: MANIFEST.sha256 does not match on the node; build not kept"; }
  rsh "set -e; mkdir -p '$RUNS'; exec 9>'$RUNS/.run.lock'; flock -w '$LOCK_WAIT' 9 || { echo 'a run holds the node lock' >&2; exit 4; }; rm -rf '$STORE/$s8'; mv '$STORE/$in' '$STORE/$s8'; touch '$STORE/$s8'" \
    || { rsh "rm -rf '$STORE/$in'"; die "push: placing the build failed (a run held the node lock for ${LOCK_WAIT}s, or the move failed)"; }
  # tool/linux, the stand-shared tables and stubs it reads from ../scenario (media_steps.json, agent_stub.py), the design tokens its pixel checks read (schema/design_tokens.xml),
  # the app's en/ru strings every UI needle is built from (lib/l10n, read by tool/linux/l10n_needle.py), plus the two scripts wl_scenario.sh calls from <repo>/scripts
  git -C "$repo" archive "$full" tool/linux tool/scenario tool/showcase schema/design_tokens.xml lib/l10n/intl_en.arb lib/l10n/intl_ru.arb scripts/stand_accounts.sh scripts/leftover_check.py | rsh "set -e; d='$SRC_ROOT/wl-scn-src-$s8'; rm -rf \"\$d\"; mkdir -p \"\$d\"; tar -C \"\$d\" -xf -" \
    || die "push: copying the scenario sources failed"
  rsh "cat > '$STORE/.spare_node_run.sh.new' && mv '$STORE/.spare_node_run.sh.new' '$STORE/spare_node_run.sh'" \
    < "$here/spare_node_run.sh" || die "push: installing spare_node_run.sh failed"
  # retention deletes builds a run may be using: it runs under the node run lock, like the placement
  rsh "mkdir -p '$RUNS'; exec 9>'$RUNS/.run.lock'; flock -w '$LOCK_WAIT' 9 || { echo 'a run holds the node lock' >&2; exit 4; }; bash -s -- '$STORE' '$SRC_ROOT' '$s8'" <<<"$RETAIN" \
    || die "push: retention failed (a run held the node lock for ${LOCK_WAIT}s, or the cleanup failed)"
  echo "pushed: $s8 -> $STORE/$s8"
}

cmd_pull() {
  local id="${1:-}" dest n d
  [[ "$id" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ ]] || die "pull: bad scn-id"
  mkdir -p "$PULL_DIR"
  dest="$PULL_DIR/$id"
  rm -rf "$dest.part"; mkdir -p "$dest.part"
  rsh "cd '$RUNS/$id' && tar -cf - ." | tar -C "$dest.part" -xf - || { rm -rf "$dest.part"; die "pull: nothing to fetch for $id"; }
  [ -f "$dest.part/steps.tsv" ] || { rm -rf "$dest.part"; die "pull: $id has no steps.tsv"; }
  rm -rf "$dest"; mv "$dest.part" "$dest"
  n=0
  PIN="${SPARE_PIN_FILE:-/var/lib/fleet/state/pinned-runs.txt}"
  for d in $(ls -1 "$PULL_DIR" | sort -r); do
    n=$((n+1)); [ "$n" -gt "$KEEP_RUNS" ] || continue
    # investigations need old runs
    grep -qxF -- "$d" "$PIN" 2>/dev/null && { echo "kept (pinned): $d"; continue; }
    rm -rf -- "${PULL_DIR:?}/$d"; echo "removed: $d, run older than the last $KEEP_RUNS"
  done
  echo "pulled: $id -> $dest"
}

cmd_run() {
  local sha="${1:-}" full s8 rc last
  [[ "$sha" =~ ^[0-9a-f]{7,40}$ ]] || die "run: <sha> must be a hex commit id"
  case "${SPARE_MODE:-}" in ""|lite|full) ;; *) die "run: SPARE_MODE must be lite or full" ;; esac
  local sw fwd=""
  for sw in $RUN_SWITCHES; do
    [ -n "${!sw:-}" ] || continue
    case "${!sw}" in 0|1) fwd="$fwd $sw='${!sw}'" ;; *) die "run: $sw must be 0 or 1" ;; esac
  done
  full="$(git -C "$here" rev-parse "$sha^{commit}")" || die "run: unknown commit $sha"
  s8="${full:0:8}"
  rsh "test -d '$STORE/$s8' || { echo 'spare_node.sh: run: $s8 is not pushed' >&2; exit 3; }" || die "run: $s8 is not on the node (push first)"
  rsh "SPARE_STORE='$STORE' SPARE_SRC_ROOT='$SRC_ROOT' SPARE_RUNS='$RUNS' ${SPARE_MODE:+SPARE_MODE='$SPARE_MODE'}$fwd ${FR_ENV_FILE:+FR_ENV_FILE='$FR_ENV_FILE'} bash '$STORE/spare_node_run.sh' $s8" > "${TMPDIR:-/tmp}/spare-run.$$" 2>&1
  rc=$?
  cat "${TMPDIR:-/tmp}/spare-run.$$" >&2
  last="$(grep '^GATE=' "${TMPDIR:-/tmp}/spare-run.$$" | tail -1)"
  rm -f "${TMPDIR:-/tmp}/spare-run.$$"
  [ -n "$last" ] || die "run: no GATE= line from the node (rc=$rc)"
  printf '%s\n' "$last"
  return "$rc"
}

case "${1:-}" in
  run) shift; cmd_run "$@" ;;
  push) shift; cmd_push "$@" ;;
  pull) shift; cmd_pull "$@" ;;
  *) usage ;;
esac
