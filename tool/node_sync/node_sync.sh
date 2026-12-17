#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_NODE_SYNC
# purpose: Carry a build of one revision to the test node (push) and bring a scenario
#   run's evidence back (pull); keep only a few builds on the node and a few runs here.
# intent: `push <sha> <bundle-dir>`: the bundle goes through the standard
#   `build.sh deliver-only` (BASE.txt, MANIFEST.sha256) into a scratch store, is copied to
#   <node bundles>/<sha>, is checked there with `sha256sum -c MANIFEST.sha256` (a mismatch is rc 1
#   and nothing else is touched), the sources of the revision (`git archive <sha>`) go to
#   <node sources>/wl-scn-src-<sha>, and the launcher of that revision (taken from the
#   unpacked sources) is installed. It must run in the checkout that holds
#   <sha> (build.sh stamps the checkout's HEAD, which must equal <sha>).
#   Pruning on the node keeps three builds: the new one, the previous one (newest other by
#   mtime) and the last green one. Green marker: the file <node bundles>/GREEN holds one line,
#   the full sha of the last build whose gates were all green. Only the `run` verb writes it,
#   and only when the gates are green; push only reads it. Everything else goes, together with
#   its source directory. Pruning is a dry run (lines printed) unless `--apply` is given.
#   `pull <scn-id>`: the run directory <node runs>/<scn-id>, the app B log and the wl_input log
#   are copied to <runs>/<scn-id>/ (run/, app-b.log, wl_input.log); only the 5 newest run
#   directories stay here. Every removal appends "name<TAB>sha<TAB>reason" to
#   <state dir>/<journal name>. Every command to the node goes through the single function
#   `node` (ssh or scp; BC_NODE_SSH and BC_NODE_SCP override the commands, for the test).
# context: Settings come from the file named by BC_NODE_CONF (outside the repository), which
#   sets these variables (placeholders):
#     BC_NODE_HOST=<node host as ssh knows it>
#     BC_NODE_BUNDLES=<node dir for builds>   BC_NODE_SRC=<node dir for sources>
#     BC_NODE_LAUNCHER=<node path of the launcher>
#     BC_NODE_RUNS=<node dir holding the run directories>
#     BC_NODE_APPB_LOG=<node path of the app B log, $BC_NODE_RUNS/<scn-id>/app-b.log if unset>
#     BC_NODE_INPUT_LOG=<same for the wl_input log, .../wl_input.log if unset>
#     BC_RUNS=<dir here for pulled runs>   BC_STATE_DIR=<dir here for the journal>
#     BC_LAUNCHER_SRC=<path of the launcher inside the revision's sources>
#   Optional: BC_STATE_JOURNAL=<journal file name, default node.journal>
#   BC_BUILD_SH=<the builder, default tool/linux/build.sh of this checkout>
#   Test hook: BC_NODE_RUN_SRC (a launcher file used instead of the one in the sources).
#   Usage: node_sync.sh push <sha> <bundle-dir> [--apply] | pull <scn-id> [--apply]
#   Output: result lines; rc 0 on success, 1 on any failure.
# sideEffects: writes on the node (bundles, sources, launcher, removals with --apply) and here
#   (runs, journal).
# END_NODE_SYNC
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"

die() { printf 'node_sync: %s\n' "$*" >&2; exit 1; }

[ -n "${BC_NODE_CONF:-}" ] || die "BC_NODE_CONF is not set (path of the settings file)"
[ -r "$BC_NODE_CONF" ] || die "BC_NODE_CONF is not a readable file: $BC_NODE_CONF"
# shellcheck source=/dev/null
. "$BC_NODE_CONF"
for v in BC_NODE_HOST BC_NODE_BUNDLES BC_NODE_SRC BC_NODE_LAUNCHER BC_NODE_RUNS BC_RUNS BC_STATE_DIR; do
  [ -n "${!v:-}" ] || die "$v is not set in $BC_NODE_CONF"
done
build_sh="${BC_BUILD_SH:-$repo/tool/linux/build.sh}"

# purpose: The only way to reach the node. input: ssh <command> | scp <scp args>.
node() {
  local kind="$1"; shift
  case "$kind" in
    ssh) ${BC_NODE_SSH:-ssh} "$BC_NODE_HOST" "$1" ;;
    scp) ${BC_NODE_SCP:-scp} -q "$@" ;;
    *) die "node: unknown kind $kind" ;;
  esac
}
q() { printf '%q' "$1"; }

journal="$BC_STATE_DIR/${BC_STATE_JOURNAL:-node.journal}"
# purpose: One removal line. input: $1 name, $2 sha, $3 reason.
jline() { mkdir -p "$BC_STATE_DIR" && printf '%s\t%s\t%s\n' "$1" "$2" "$3" >>"$journal"; }

# purpose: Choose the builds to remove on the node. input: $1 the new sha. output: name<TAB>reason lines.
builds_to_remove() {
  local new="$1" listing green prev="" keep name
  listing="$(node ssh "cd $(q "$BC_NODE_BUNDLES") && ls -1t")" || return 1
  green="$(node ssh "cat $(q "$BC_NODE_BUNDLES")/GREEN 2>/dev/null" | head -n1)"
  while IFS= read -r name; do
    [[ "$name" =~ ^[0-9a-f]{40}$ ]] || continue
    [ "$name" = "$new" ] && continue
    prev="$name"; break
  done <<<"$listing"
  while IFS= read -r name; do
    [[ "$name" =~ ^[0-9a-f]{40}$ ]] || continue
    keep=""
    [ "$name" = "$new" ] && keep=1
    [ "$name" = "$prev" ] && keep=1
    [ -n "$green" ] && [ "$name" = "$green" ] && keep=1
    [ -n "$keep" ] || printf '%s\t%s\n' "$name" "not the new, previous or last green build"
  done <<<"$listing"
}

cmd_push() {
  local sha="$1" bundle="$2" apply="$3" full store inc dst src
  [ -d "$bundle" ] || die "no such bundle directory: $bundle"
  full="$(git rev-parse --verify "$sha^{commit}" 2>/dev/null)" || die "unknown revision: $sha"
  store="$(mktemp -d)"; trap 'rm -rf "$store"' RETURN
  BARECHAT_BUNDLE_STORE="$store" bash "$build_sh" deliver-only "$bundle" >/dev/null || die "build.sh deliver-only failed"
  grep -q "^commit:  $full\$" "$store/latest/BASE.txt" || die "BASE.txt does not carry $full (run in the checkout of that revision)"
  [ -f "$store/latest/MANIFEST.sha256" ] || die "deliver-only produced no MANIFEST.sha256"
  dst="$BC_NODE_BUNDLES/$full"; inc="$BC_NODE_BUNDLES/.incoming-$full"
  node ssh "rm -rf $(q "$inc") && mkdir -p $(q "$inc")" || die "cannot prepare the node"
  node scp -r "$store/latest/." "$BC_NODE_HOST:$inc/" || die "copy of the bundle failed"
  if node ssh "cd $(q "$inc") && sha256sum -c --quiet MANIFEST.sha256 >/dev/null"; then
    echo "manifest: OK $full"
  else
    node ssh "rm -rf $(q "$inc")"
    die "manifest: FAIL $full"
  fi
  node ssh "rm -rf $(q "$dst") && mv $(q "$inc") $(q "$dst")" || die "cannot place the bundle"
  src="$BC_NODE_SRC/wl-scn-src-$full"
  node ssh "rm -rf $(q "$src") && mkdir -p $(q "$src")" || die "cannot prepare the sources dir"
  git archive "$full" | node ssh "tar -x -C $(q "$src")" || die "source copy failed"
  echo "sources: $src"
  if [ -n "${BC_NODE_RUN_SRC:-}" ]; then
    node scp "$BC_NODE_RUN_SRC" "$BC_NODE_HOST:$BC_NODE_LAUNCHER" || die "launcher copy failed"
  else
    [ -n "${BC_LAUNCHER_SRC:-}" ] || die "BC_LAUNCHER_SRC is not set (path of the launcher inside the sources)"
    node ssh "cp $(q "$src/$BC_LAUNCHER_SRC") $(q "$BC_NODE_LAUNCHER")" || die "no $BC_LAUNCHER_SRC in $full"
  fi
  node ssh "chmod +x $(q "$BC_NODE_LAUNCHER")" || die "cannot mark the launcher"
  echo "launcher: installed"
  local lines name reason
  lines="$(builds_to_remove "$full")" || die "cannot list the node's builds"
  [ -n "$lines" ] || { echo "prune: nothing to remove"; return 0; }
  while IFS=$'\t' read -r name reason; do
    if [ "$apply" = 1 ]; then
      node ssh "rm -rf $(q "$BC_NODE_BUNDLES/$name") $(q "$BC_NODE_SRC/wl-scn-src-$name")" || die "cannot remove $name"
      jline "$name" "$name" "$reason"
      echo "removed: $name ($reason)"
    else
      echo "would remove: $name ($reason)"
    fi
  done <<<"$lines"
}

cmd_pull() {
  local id="$1" dest="$BC_RUNS/$1" bad=0 appb inp old
  [[ "$id" =~ ^[A-Za-z0-9._-]+$ ]] || die "bad scenario id: $id"
  appb="${BC_NODE_APPB_LOG:-$BC_NODE_RUNS/$id/app-b.log}"
  inp="${BC_NODE_INPUT_LOG:-$BC_NODE_RUNS/$id/wl_input.log}"
  mkdir -p "$dest" || die "cannot create $dest"
  rm -rf "$dest/run"
  node scp -r "$BC_NODE_HOST:$BC_NODE_RUNS/$id" "$dest/run" || { echo "pull: run directory missing" >&2; bad=1; }
  node scp "$BC_NODE_HOST:$appb" "$dest/app-b.log" || { echo "pull: app B log missing" >&2; bad=1; }
  node scp "$BC_NODE_HOST:$inp" "$dest/wl_input.log" || { echo "pull: wl_input log missing" >&2; bad=1; }
  touch "$dest"
  [ "$bad" = 0 ] && echo "pulled: $dest"
  # keep the 5 newest runs; removal here is the retention, not optional
  while IFS= read -r old; do
    [ -n "$old" ] || continue
    rm -rf -- "${BC_RUNS:?}/$old"
    jline "$old" "-" "run beyond the 5 newest"
    echo "removed: $old (run beyond the 5 newest)"
  done < <(ls -1t "$BC_RUNS" | tail -n +6)
  return "$bad"
}

verb="${1:-}"; [ "$#" -gt 0 ] && shift
apply=0; args=()
for a in "$@"; do if [ "$a" = --apply ]; then apply=1; else args+=("$a"); fi; done
case "$verb" in
  push) [ "${#args[@]}" -eq 2 ] || die "usage: node_sync.sh push <sha> <bundle-dir> [--apply]"; cmd_push "${args[0]}" "${args[1]}" "$apply" ;;
  pull) [ "${#args[@]}" -eq 1 ] || die "usage: node_sync.sh pull <scn-id>"; cmd_pull "${args[0]}" ;;
  *) die "usage: node_sync.sh push <sha> <bundle-dir> [--apply] | pull <scn-id>" ;;
esac
