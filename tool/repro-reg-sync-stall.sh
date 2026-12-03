#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Diagnostic probe for the post-registration stall: a registration that
# succeeds server-side (the account exists, the session is on disk) while the
# login screen never leaves the form. The login audit named
# `BareChatBackend().startSync()` as the most likely place execution stalls.
#
# This probe runs exactly the FFI sequence the login screen runs after a
# successful registration, each step behind its own hard timeout, so a stall
# names the step it happened on instead of looking like a slow machine:
#
#   versions   the reachability the form checks first
#   register   barechat_register + its auth poll (what _attemptRegister awaits)
#   sync       barechat_sync, the one-shot sync call behind the sync loop
#   sync2      the same call again — the loop repeats it on every poll tick
#
# Repeatable command:
#
#   export BARECHAT_HS=http://<stand-host>:<port>
#   export no_proxy='*' NO_PROXY='*'
#   bash tool/repro-reg-sync-stall.sh [BIN] [LOG]
#
# BIN defaults to the debug core binary, LOG to a per-run file under $TMPDIR.
#
# What it does and does not prove:
#   * a green run proves the FFI half of the register/sync path answers within
#     the budget on a clean store — it does NOT prove the widget navigates;
#   * a stall proves the FFI half hangs at the named step, which is a real
#     isolate-blocking hazard because these calls run on the UI isolate;
#   * the stand address comes from the environment only. Nothing in this
#     repository reads a server address.
#
# Store state is created fresh per run under $TMPDIR and removed on exit, so
# the run is on a clean profile. Nothing is opened to listen.

set -u
set -o pipefail

# Registration-then-first-sync needs a brand-new account. Owner rule: no new
# accounts are ever registered on the stand, so this probe cannot run there.
# It runs only against a throwaway homeserver, and only on explicit opt-in.
if [ "${REG_SYNC_THROWAWAY_HS:-}" != 1 ]; then
  echo "SKIP: repro-reg-sync-stall needs a brand-new account (registration then first sync)," >&2
  echo "SKIP: which is never allowed on the stand. It needs a throwaway homeserver;" >&2
  echo "SKIP: set REG_SYNC_THROWAWAY_HS=1 and point BARECHAT_HS at one to run it." >&2
  exit 77
fi

: "${BARECHAT_HS:?set BARECHAT_HS, e.g. export BARECHAT_HS=http://127.0.0.1:PORT}"

BIN="${1:-${BC_CONSOLE_BIN:-native/barechat_core/target/debug/bc_console}}"
LOG="${2:-${TMPDIR:-/var/tmp}/reg-sync-stall-$(date -u +%Y%m%dT%H%M%SZ).log}"

# The core (reqwest) walks the proxy out of env and fails discovery through it
# — the stand is on the LAN and is reached directly. Clearing the whole family
# is what the S0-S10 runner does, and it is not cosmetic: with the proxy set, a
# reachable stand answers a connection timeout instead of HTTP 200.
unset ALL_PROXY all_proxy HTTP_PROXY http_proxy HTTPS_PROXY https_proxy NO_PROXY no_proxy

[ -x "$BIN" ] || { echo "no binary at $BIN — build first: cargo build -p barechat_core --bin bc_console" >&2; exit 2; }

STAMP="$(date +%H%M%S)"
USER="bc_reg_${STAMP}"
PWFILE="$(mktemp)"; chmod 600 "$PWFILE"
printf '%s\n' "TmpPass-$(date +%s)-x" > "$PWFILE"
PASS="@$PWFILE"   # console reads the password from this file; never on argv
DEVICE="REGSYNC${STAMP}"
STORE="${TMPDIR:-/var/tmp}/reg-sync-stores-${STAMP}"
# Per-step budget. A step that outlives it is a stall, not slowness: the app
# gives the same call no more than 30s (login.dart's register guard and the
# auth poll's own deadline), so anything past this is a hang.
BUDGET="${REG_SYNC_BUDGET:-45}"

run() {
  mkdir -p "$STORE"
  export BARECHAT_DB_PATH="$STORE/store"
  export BARECHAT_STORE_KEY="$(python3 -c "import hashlib, base64; print(base64.b64encode(hashlib.sha256(b'barechat-reg-$USER').digest()[:32]).decode())")"

  echo "=== reg-sync-stall probe $(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "stand:    $BARECHAT_HS (from env; no address is stored in the repo)"
  echo "binary:   $BIN  sha256=$(sha256sum "$BIN" | cut -d' ' -f1)"
  echo "user:     $USER  device: $DEVICE  store: $STORE (fresh, removed on exit)"
  echo "budget:   ${BUDGET}s per step"
  echo

  STALLED=""
  # One step: hard timeout, elapsed time, and the ok:true guard. A label
  # printed before the command runs witnesses nothing (the console runner
  # learned that the hard way), so the verdict below is built from these
  # measurements alone.
  step() {
    local name="$1" what="$2"; shift 2
    local t0 t1 rc out ms
    t0=$(date +%s%N)
    out="$(timeout "$BUDGET" "$BIN" "$@" 2>&1)"; rc=$?
    t1=$(date +%s%N)
    ms=$(( (t1 - t0) / 1000000 ))
    local ok=false
    grep -q '"ok":true' <<<"$out" && ok=true
    echo "--- step=$name (${what})"
    echo "    t=$((ms / 1000)).$((ms % 1000 / 100))s rc=$rc ok=$ok"
    echo "$out" | sed 's/^/    | /'
    if [ "$rc" -eq 124 ]; then
      echo "    STALL: the ${BUDGET}s budget expired — this call never returned"
      STALLED="$name"
    elif [ "$ok" != true ]; then
      echo "    FAIL: rc=$rc and no ok:true"
      STALLED="$name"
    fi
    echo
  }

  step versions "stand reachability (the form's first check)" versions
  step register "barechat_register + auth poll — what _attemptRegister awaits" \
    register "$USER" "$PASS" --device-id "$DEVICE"
  step sync "barechat_sync one-shot — the call behind startSync()'s loop" \
    sync "$USER" "$PASS" --device-id "$DEVICE"
  step sync2 "barechat_sync one-shot again — the loop repeats it every tick" \
    sync "$USER" "$PASS" --device-id "$DEVICE"

  if [ -n "$STALLED" ]; then
    echo "=== VERDICT: STALL at step=$STALLED — the register/sync FFI path does not"
    echo "    complete; the step named above is where it stopped."
    return 1
  fi
  echo "=== VERDICT: no stall — versions, register and two sync calls all answered"
  echo "    inside ${BUDGET}s on a clean store. The FFI half of the path the login"
  echo "    screen runs after registration is therefore not where it hangs: the"
  echo "    remaining candidates are the Dart/UI steps around it, and every one"
  echo "    of those either carries its own bound or is started with unawaited()"
  echo "    after the navigation to the room list has already happened."
  return 0
}

cleanup() { rm -rf "$STORE"; rm -f "$PWFILE"; }
trap cleanup EXIT

run 2>&1 | tee "$LOG"
RC="${PIPESTATUS[0]}"
echo "full log: $LOG"
exit "$RC"
