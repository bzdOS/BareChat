#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_TEST_NODE_SYNC
# purpose: Offline test of node_sync.sh: the node is a set of local directories behind a stub ssh and scp.
# intent: Runs the real build.sh deliver-only on a tiny bundle; prints `TEST: OK n/n` or
#   `TEST: FAIL k of n: <names>`, exit 0/1. Run from anywhere; the checkout of this file is the repository.
# context: NODE_TEST_DIR points at another copy of tool/node_sync (default: this one).
# END_TEST_NODE_SYNC
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"; dir="${NODE_TEST_DIR:-$here}"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
cd "$here/../.." || exit 1
unset http_proxy https_proxy
n=0; bad=""
t() { local name="$1"; shift; n=$((n + 1)); "$@" >/dev/null 2>&1 || bad="$bad $name"; }
fin() { if [ -z "$bad" ]; then echo "TEST: OK $n/$n"; exit 0; fi; echo "TEST: FAIL $(echo $bad | wc -w) of $n:$bad"; exit 1; }

mkdir "$tmp/bin" "$tmp/node" "$tmp/runs" "$tmp/state"
# stub ssh: host, then one command string, run locally
printf '#!/bin/sh\nshift\nexec sh -c "$1"\n' >"$tmp/bin/ssh"
# stub scp: drops options, strips the "test-node:" prefix, copies; SHIM_CORRUPT=1 damages a copied bundle
cat >"$tmp/bin/scp" <<'S'
#!/bin/sh
args=""
for a in "$@"; do case "$a" in -q|-r) ;; *) args="$args ${a#test-node:}" ;; esac; done
set -- $args
cp -r "$1" "$2" || exit 1
if [ "${SHIM_CORRUPT:-}" = 1 ] && [ -f "$2/MANIFEST.sha256" ]; then echo tamper >>"$2/barechat"; fi
S
chmod +x "$tmp/bin/ssh" "$tmp/bin/scp"
export PATH="$tmp/bin:$PATH"
printf '#!/bin/sh\necho stub launcher\n' >"$tmp/stub_run.sh"
conf="$tmp/node.conf"
cat >"$conf" <<C
BC_NODE_HOST=test-node
BC_NODE_BUNDLES=$tmp/node/bundles
BC_NODE_SRC=$tmp/node/src
BC_NODE_LAUNCHER=$tmp/node/launcher.sh
BC_NODE_RUNS=$tmp/node/runs
BC_RUNS=$tmp/runs
BC_STATE_DIR=$tmp/state
C
mkdir -p "$tmp/node/bundles" "$tmp/node/src" "$tmp/node/runs"
export BC_NODE_CONF="$conf" BC_NODE_RUN_SRC="$tmp/stub_run.sh"
F="$dir/node_sync.sh"
mkdir "$tmp/bundle"; printf '#!/bin/sh\necho 0.0.0\n' >"$tmp/bundle/barechat"; chmod +x "$tmp/bundle/barechat"; echo data >"$tmp/bundle/data.bin"
sha="$(git rev-parse HEAD)"
B="$tmp/node/bundles"

# broken manifest: rc != 0, nothing placed, no launcher
SHIM_CORRUPT=1 bash "$F" push "$sha" "$tmp/bundle" >"$tmp/o0" 2>&1; rc0=$?
t bad_manifest_rc test "$rc0" -ne 0
t bad_manifest_message grep -q "manifest: FAIL" "$tmp/o0"
t bad_manifest_nothing_placed bash -c '! [ -e "$0/$1" ] && ! [ -e "$2" ]' "$B" "$sha" "$tmp/node/launcher.sh"

# old builds: b1 (the green one) .. b4, oldest first, one of them with a sources dir
for i in 1 2 3 4; do
  h="$(printf '%040d' "$i")"; mkdir "$B/$h" "$tmp/node/src/wl-scn-src-$h"
  touch -d "2020-01-0$i" "$B/$h"
done
printf '%040d\n' 1 >"$B/GREEN"
bash "$F" push "$sha" "$tmp/bundle" >"$tmp/o1" 2>&1; rc1=$?
t push_rc test "$rc1" -eq 0
t push_manifest_ok grep -q "manifest: OK $sha" "$tmp/o1"
t push_bundle_placed test -f "$B/$sha/barechat" -a -f "$B/$sha/MANIFEST.sha256" -a -f "$B/$sha/BASE.txt"
t push_manifest_checks bash -c 'cd "$0" && sha256sum -c --quiet MANIFEST.sha256' "$B/$sha"
t push_sources_placed test -f "$tmp/node/src/wl-scn-src-$sha/pubspec.yaml"
t push_launcher test "$(cat "$tmp/node/launcher.sh")" = "$(cat "$tmp/stub_run.sh")"
t dry_run_prints_two test "$(grep -c '^would remove: ' "$tmp/o1")" -eq 2
# the old revisions are told by their zeros: the pushed revision may start with a 0 itself
t dry_run_removes_nothing bash -c 'ls "$0" | grep -c "^0\{30\}" | grep -qx 4' "$B"
t no_journal_on_dry_run bash -c '! [ -e "$0/node.journal" ]' "$tmp/state"

bash "$F" push "$sha" "$tmp/bundle" --apply >"$tmp/o2" 2>&1; rc2=$?
t apply_rc test "$rc2" -eq 0
t apply_keeps_exactly_three test "$(ls "$B" | grep -v GREEN | sort | tr '\n' ' ')" = "$(printf '%040d\n%040d\n%s\n' 1 4 "$sha" | sort | tr '\n' ' ')"
t apply_removes_sources test ! -e "$tmp/node/src/wl-scn-src-$(printf '%040d' 2)"
t apply_journal_two_lines test "$(grep -c "^$(printf '%040d' 2)	$(printf '%040d' 2)	.\+" "$tmp/state/node.journal")" -eq 1 -a "$(wc -l <"$tmp/state/node.journal")" -eq 2

# pull: three objects, then only the 5 newest runs stay
mkdir "$tmp/node/runs/scn-1"; echo x >"$tmp/node/runs/scn-1/steps.tsv"; echo b >"$tmp/node/runs/scn-1/app-b.log"; echo i >"$tmp/node/runs/scn-1/wl_input.log"
bash "$F" pull scn-1 >"$tmp/o3" 2>&1; rc3=$?
t pull_rc test "$rc3" -eq 0
t pull_run_dir test -f "$tmp/runs/scn-1/run/steps.tsv"
t pull_appb_log test "$(cat "$tmp/runs/scn-1/app-b.log")" = b
t pull_input_log test "$(cat "$tmp/runs/scn-1/wl_input.log")" = i
for i in 2 3 4 5 6 7; do
  mkdir "$tmp/node/runs/scn-$i"; echo b >"$tmp/node/runs/scn-$i/app-b.log"; echo i >"$tmp/node/runs/scn-$i/wl_input.log"
  sleep 0.05; bash "$F" pull "scn-$i" >/dev/null 2>&1
done
t pull_keeps_five test "$(ls "$tmp/runs" | tr '\n' ' ')" = "scn-3 scn-4 scn-5 scn-6 scn-7 "
t pull_missing_run_fails bash -c '! bash "$0" pull scn-nope' "$F"

# no settings file: a clear error, rc != 0
env -u BC_NODE_CONF bash "$F" pull scn-1 >"$tmp/o4" 2>&1; rc4=$?
t no_conf_rc test "$rc4" -ne 0
t no_conf_message grep -q "BC_NODE_CONF is not set" "$tmp/o4"
fin
