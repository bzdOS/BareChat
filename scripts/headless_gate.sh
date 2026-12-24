#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# One-command trunk/tag gate: the headless schema run (no display, no OCR).
# Usage: scripts/headless_gate.sh [--core model|console|skip] [--app run|skip] [--core-tests run|skip]
# Last stdout line is the single verdict: "HEADLESS GATE: OK ..." or "... FAIL ...".
# The verdict carries core_tests=<N> (the core unit tests that ran) or core_tests=skip.
# Exit: 0 OK, 1 FAIL, 2 usage error.
# Env: HG_FLUTTER (flutter), HG_PYTHON (python3), HG_OUT (log dir), HG_CORE_TESTS (run|skip,
#      default run), HG_CORE_TESTS_CMD (core unit-test command, default "cargo test --offline
#      -p barechat_core --lib", run in native/barechat_core with the same target dir; the script
#      appends "-- --test-threads=1" and the named skips of CORE_TEST_SKIP),
#      HG_CORE_TESTS_BIN_CMD (bc_console build for the core tests that spawn it, default
#      "cargo build --offline --bin bc_console", run in native/barechat_core with the same
#      target dir and profile as the tests: `cargo test --lib` builds no bin),
#      HG_CORE_TESTS_TIMEOUT (seconds the core unit tests may run, default 4200; the lib suite
#      extrapolated to about 3300 s for 810 tests on 20.12 under host load, so a hung test is
#      named instead of eating the whole gate's budget),
#      HG_CORE_BUILD_CMD (core cdylib build, default "cargo build --offline --release --lib",
#      run in native/barechat_core with CARGO_TARGET_DIR set), HG_CORE_TARGET_DIR (its target
#      dir, default CARGO_TARGET_DIR or native/barechat_core/target; <dir>/release goes to
#      flutter's LD_LIBRARY_PATH), HG_CONSOLE_BUILD_CMD (console binary build, default "cargo build --offline --release
#      --bin bc_console", run in native/barechat_core with the same target dir),
#      HG_HS_BIN (matrix-hs binary for self-contained --core console, default
#      /var/lib/barechat-autobuild/bin/matrix-hs), BC_CONSOLE_BIN (console binary: when supplied
#      in the env it is used as-is but checked for this tree's ignore/unignore verbs; when absent
#      --core console builds bc_console from the tree into HG_CORE_TARGET_DIR and uses that),
#      HG_CONSOLE_JOBS (console scenarios run at once in --core console, default 6),
#      HG_APP_TESTS (app test files for --app run, space-separated paths under the tree;
#      unset = the whole test/ suite).
# The app part raises the same kind of server for the wire tests (WIRE_TESTS) and
# fails without one.
# --core console is self-contained: it raises its own matrix-hs on a 127.0.0.1
# port the system picks, with an empty data dir, registers a fresh user pair per console scenario, runs
# the console scenarios (HG_CONSOLE_JOBS of them at once), tears the server down and
# removes the data dir. No shared stands, no permanent accounts.
# Two parallel gates do not interfere (distinct ports + data dirs + user names).
set -u

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
HG_FLUTTER="${HG_FLUTTER:-flutter}"
HG_PYTHON="${HG_PYTHON:-python3}"
HG_CORE_BUILD_CMD="${HG_CORE_BUILD_CMD:-cargo build --offline --release --lib}"
# The app tests load the debug library from the tree itself (native_core_present,
# the FFI roundtrip); nothing else of a run without core tests builds it.
HG_CORE_DEBUG_BUILD_CMD="${HG_CORE_DEBUG_BUILD_CMD:-cargo build --offline --lib}"
HG_CORE_TARGET_DIR="${HG_CORE_TARGET_DIR:-${CARGO_TARGET_DIR:-$ROOT/native/barechat_core/target}}"
HG_HS_BIN="${HG_HS_BIN:-${BARECHAT_HS_BIN:-/var/lib/barechat-autobuild/bin/matrix-hs}}"
HG_CONSOLE_BUILD_CMD="${HG_CONSOLE_BUILD_CMD:-cargo build --offline --release --bin bc_console}"
HG_CORE_TESTS_CMD="${HG_CORE_TESTS_CMD:-cargo test --offline -p barechat_core --lib}"
HG_CORE_TESTS_BIN_CMD="${HG_CORE_TESTS_BIN_CMD:-cargo build --offline --bin bc_console}"
# Calls every export of the library the companion build leaves, with a null handle.
HG_CORE_EXPORTS_CMD="${HG_CORE_EXPORTS_CMD:-python3 $ROOT/scripts/check_ffi_null_handle.py}"
HG_CORE_TESTS_TIMEOUT="${HG_CORE_TESTS_TIMEOUT:-4200}"
HG_CORE_TESTS="${HG_CORE_TESTS:-run}"
# Remember whether the caller supplied a console binary. The fallback path below is only
# for auto-detect; --core console must never silently fall back to a stale installed binary.
BC_CONSOLE_BIN_SUPPLIED=0
[ -n "${BC_CONSOLE_BIN:-}" ] && BC_CONSOLE_BIN_SUPPLIED=1
BC_CONSOLE_BIN="${BC_CONSOLE_BIN:-/var/lib/barechat-autobuild/console/bc_console}"

# purpose: print a usage error to stderr and exit 2.
# intent: bad arguments or env must never look like a gate verdict.
usage_error() {
  echo "headless_gate: $1" >&2
  echo "usage: scripts/headless_gate.sh [--core model|console|skip] [--app run|skip] [--core-tests run|skip]" >&2
  exit 2
}

# purpose: build the optional low-priority command prefix.
# intent: heavy runs must not starve the shared host.
set_prefix() {
  PREFIX=()
  command -v nice >/dev/null 2>&1 && PREFIX+=(nice -n 19)
  command -v ionice >/dev/null 2>&1 && PREFIX+=(ionice -c3)
}

# purpose: list the console env variables once.
# intent: kept for --core model path compatibility (unused by self-contained console).
CONSOLE_ENV_VARS="BARECHAT_HS WL_USER_A WL_USER_B BC_CONSOLE_BIN"

# purpose: parse arguments and pick the core driver default.
parse_args() {
  CORE=""
  APP=run
  APP_SET=0
  CORE_TESTS="$HG_CORE_TESTS"
  while [ $# -gt 0 ]; do
    case "$1" in
      --core) [ $# -ge 2 ] || usage_error "--core needs a value"; CORE="$2"; shift 2 ;;
      --app) [ $# -ge 2 ] || usage_error "--app needs a value"; APP="$2"; APP_SET=1; shift 2 ;;
      --core-tests) [ $# -ge 2 ] || usage_error "--core-tests needs a value"; CORE_TESTS="$2"; shift 2 ;;
      *) usage_error "unknown argument: $1" ;;
    esac
  done
  if [ -z "$CORE" ]; then
    if [ -x "${BC_CONSOLE_BIN:-}" ] && [ -n "${BARECHAT_HS:-}" ] && [ -n "${WL_USER_A:-}" ] && [ -n "${WL_USER_B:-}" ]; then
      CORE=console
    else
      CORE=skip
    fi
  fi
  case "$CORE" in model | console | skip) ;; *) usage_error "bad --core value" ;; esac
  [ "$CORE" = model ] && echo "headless_gate: --core model is the offline ModelDriver stub, not the trunk gate; the trunk gate is --core console --app run" >&2
  case "$APP" in run | skip) ;; *) usage_error "bad --app value" ;; esac
  case "$CORE_TESTS" in run | skip) ;; *) usage_error "bad --core-tests value" ;; esac
  # --core console is self-contained and does not need the app part (avoids cargo/flutter under freeze).
  if [ "$CORE" = console ] && [ "$APP_SET" -eq 0 ]; then APP=skip; fi
}

# purpose: make sure the native core library of THIS tree exists.
# intent: the app part loads it through FFI.
# sets CORE_LIB_ERR (empty on success).
build_core_lib() {
  CORE_LIB_ERR=""
  local lib="$HG_CORE_TARGET_DIR/release/libbarechat_core.so" rc
  # shellcheck disable=SC2086
  (cd "$ROOT/native/barechat_core" && . "$ROOT/scripts/core_remap_flags.sh" && core_remap_apply "$ROOT" \
    && CARGO_TARGET_DIR="$HG_CORE_TARGET_DIR" \
    CARGO_BUILD_JOBS="${CARGO_BUILD_JOBS:-6}" "${PREFIX[@]}" $HG_CORE_BUILD_CMD) \
    >"$OUT/core-lib-build.log" 2>&1
  rc=$?
  if [ $rc -ne 0 ]; then
    CORE_LIB_ERR="core library build failed: $(tail -n 1 "$OUT/core-lib-build.log" | cut -c1-160)"
  elif [ ! -f "$lib" ]; then
    CORE_LIB_ERR="core library missing after build: $lib"
  fi
  [ -z "$CORE_LIB_ERR" ] || return 0
  local dir="${HG_CORE_DEBUG_TARGET_DIR:-$ROOT/native/barechat_core/target}"
  lib="$dir/debug/libbarechat_core.so"
  # shellcheck disable=SC2086
  (cd "$ROOT/native/barechat_core" && CARGO_TARGET_DIR="$dir" \
    CARGO_BUILD_JOBS="${CARGO_BUILD_JOBS:-6}" "${PREFIX[@]}" $HG_CORE_DEBUG_BUILD_CMD) \
    >"$OUT/core-debug-build.log" 2>&1
  rc=$?
  if [ $rc -ne 0 ]; then
    CORE_LIB_ERR="debug core library build failed: $(tail -n 1 "$OUT/core-debug-build.log" | cut -c1-160)"
  elif [ ! -f "$lib" ]; then
    CORE_LIB_ERR="debug core library missing after build: $lib"
  fi
}

# Tests excluded from the gate by NAME only, each with its reason. No masks:
# a new red test must paint the line, not hide behind a pattern.
# Empty on Linux: three serial runs of the whole lib suite on trunk were green
# (777 passed, 26 ignored, 0 failed, 1526-1677 s each), destroy tests and
# tests_room_probe_late_join included.
CORE_TEST_SKIP=()

# START_RUN_CORE_TESTS
# purpose: run the core library unit tests (cargo test --lib, one thread) and count them.
# intent: red core tests must paint the autobuild line instead of living unnoticed for
#   days; known-red tests are skipped by name with a reason, never by a mask.
# input: CORE_TESTS (run|skip), HG_CORE_TESTS_CMD, HG_CORE_TESTS_BIN_CMD, HG_CORE_TESTS_TIMEOUT,
#        HG_CORE_TARGET_DIR, CORE_TEST_SKIP.
# output: sets CORE_TESTS_STATUS (ok|fail|skip), CORE_TESTS_COUNT, CORE_TESTS_REASON.
# sideEffects: compiles the test binary and its bc_console companion in HG_CORE_TARGET_DIR,
#   writes $OUT/core-tests.log and $OUT/core-tests-bin-build.log.
run_core_tests() {
  CORE_TESTS_STATUS=skip
  CORE_TESTS_COUNT=0
  CORE_TESTS_REASON=""
  [ "$CORE_TESTS" = run ] || return 0
  local log="$OUT/core-tests.log" rc first t skip=()
  for t in "${CORE_TEST_SKIP[@]}"; do skip+=(--skip "$t"); done
  # `cargo test --lib` builds no bin and sets no CARGO_BIN_EXE_bc_console, and the
  # gate's parts run in no fixed order (--core console may come after this one):
  # build bc_console here, same target dir and profile as the tests, so the tests
  # that spawn it (console_repro.rs) find it beside the test binary.
  # shellcheck disable=SC2086
  (cd "$ROOT/native/barechat_core" && . "$ROOT/scripts/core_remap_flags.sh" && core_remap_apply "$ROOT" \
    && CARGO_TARGET_DIR="$HG_CORE_TARGET_DIR" \
    CARGO_BUILD_JOBS="${CARGO_BUILD_JOBS:-6}" "${PREFIX[@]}" $HG_CORE_TESTS_BIN_CMD) \
    >"$OUT/core-tests-bin-build.log" 2>&1
  rc=$?
  if [ $rc -ne 0 ]; then
    CORE_TESTS_STATUS=fail
    CORE_TESTS_REASON="core tests companion bin build failed: $(tail -n 1 "$OUT/core-tests-bin-build.log" | cut -c1-160)"
    return 0
  fi
  # shellcheck disable=SC2086
  # The library of the other platforms has another name and symbol listing: the list is read on Linux.
  if [ "$(uname)" = Linux ] && ! $HG_CORE_EXPORTS_CMD "$HG_CORE_TARGET_DIR/debug/libbarechat_core.so" >"$OUT/core-exports.log" 2>&1; then
    CORE_TESTS_STATUS=fail
    CORE_TESTS_REASON="core exports: $(tail -n 1 "$OUT/core-exports.log" | cut -c1-160)"
    return 0
  fi
  # shellcheck disable=SC2086
  (cd "$ROOT/native/barechat_core" && . "$ROOT/scripts/core_remap_flags.sh" && core_remap_apply "$ROOT" \
    && CARGO_TARGET_DIR="$HG_CORE_TARGET_DIR" \
    CARGO_BUILD_JOBS="${CARGO_BUILD_JOBS:-6}" "${PREFIX[@]}" timeout --kill-after=30 "$HG_CORE_TESTS_TIMEOUT" $HG_CORE_TESTS_CMD \
    -- --test-threads=1 "${skip[@]}") >"$log" 2>&1
  rc=$?
  # the libtest summary line carries passed and failed: the count is both.
  CORE_TESTS_COUNT="$(sed -n 's/^test result: \(ok\|FAILED\)\. \([0-9][0-9]*\) passed; \([0-9][0-9]*\) failed;.*/\2 \3/p' "$log" \
    | awk '{p+=$1; f+=$2} END {print p+f+0}')"
  if [ $rc -eq 124 ]; then
    CORE_TESTS_STATUS=fail
    CORE_TESTS_REASON="core tests timed out after ${HG_CORE_TESTS_TIMEOUT}s"
  elif [ $rc -ne 0 ]; then
    CORE_TESTS_STATUS=fail
    first="$(sed -n 's/^test \([^ ]*\) \.\.\. FAILED$/\1/p' "$log" | head -n 1)"
    if [ -n "$first" ]; then
      CORE_TESTS_REASON="core test failed: $first"
    else
      CORE_TESTS_REASON="core tests failed (exit $rc): $(tail -n 1 "$log" | cut -c1-160)"
    fi
  elif [ "$CORE_TESTS_COUNT" -le 0 ]; then
    CORE_TESTS_STATUS=fail
    CORE_TESTS_REASON="core tests: 0 tests counted in $log"
  else
    CORE_TESTS_STATUS=ok
  fi
}
# END_RUN_CORE_TESTS

# purpose: build bc_console of THIS tree into HG_CORE_TARGET_DIR and return its path.
# intent: --core console must exercise the branch's own verbs, not an installed trunk binary
# that predates ignore/unignore. sets CONSOLE_BIN_PATH (empty on failure), CONSOLE_BUILD_ERR.
build_console_bin() {
  CONSOLE_BIN_PATH=""
  CONSOLE_BUILD_ERR=""
  local bin="$HG_CORE_TARGET_DIR/release/bc_console"
  # shellcheck disable=SC2086
  (cd "$ROOT/native/barechat_core" && . "$ROOT/scripts/core_remap_flags.sh" && core_remap_apply "$ROOT" \
    && CARGO_TARGET_DIR="$HG_CORE_TARGET_DIR" \
    CARGO_BUILD_JOBS="${CARGO_BUILD_JOBS:-6}" "${PREFIX[@]}" $HG_CONSOLE_BUILD_CMD) \
    >"$OUT/console-bin-build.log" 2>&1
  local rc=$?
  if [ $rc -ne 0 ]; then
    CONSOLE_BUILD_ERR="console binary build failed: $(tail -n 1 "$OUT/console-bin-build.log" | cut -c1-160)"
  elif [ ! -x "$bin" ]; then
    CONSOLE_BUILD_ERR="console binary missing after build: $bin"
  else
    CONSOLE_BIN_PATH="$bin"
  fi
}

# purpose: loudly refuse a bc_console that does not advertise this tree's ignore/unignore verbs.
# intent: a stale binary answers usage exit 2 on both verbs; it must never turn the visibility
# guard into a green (or misleadingly red) run. exit 0 only when both verbs are in the usage.
console_has_verbs() {
  local usage
  usage="$(BARECHAT_HS= "$1" 2>&1)"
  case "$usage" in *ignore*) ;; *) return 1 ;; esac
  case "$usage" in *unignore*) ;; *) return 1 ;; esac
  return 0
}

# App tests that talk to a real homeserver. Elsewhere they skip without one; under
# the gate they get this run's own and a skip is a failure (BC_WIRE_REQUIRED).
WIRE_TESTS=(test/barechat/account_switch_wire_test.dart test/barechat/mrgd_wire_test.dart
  test/barechat/multi_account_sync_test.dart test/barechat/scheduled_send_wire_test.dart
  test/barechat/switch_live_wire_test.dart test/barechat/media_switch_wire_test.dart)

# purpose: raise a matrix-hs of this run's own: 127.0.0.1, a port the system picks,
#   an empty data dir, open registration.
# output: rc 0 and HS_URL; rc 1 and HS_ERR. stop_hs ends it by the pid kept here.
start_hs() {
  HS_ERR=""
  HS_URL=""
  if [ ! -x "$HG_HS_BIN" ]; then HS_ERR="matrix-hs binary not executable: $HG_HS_BIN"; return 1; fi
  HS_DIR="$(mktemp -d "${TMPDIR:-/tmp}/headless-gate-hs-XXXXXX")" || { HS_ERR="cannot create data dir"; return 1; }
  MATRIX_HS_LISTEN="127.0.0.1:0" MATRIX_HS_DATA_DIR="$HS_DIR" MATRIX_HS_SERVER_NAME="localhost" \
    MATRIX_HS_REGISTRATION=open \
    setsid nohup "$HG_HS_BIN" >"$HS_DIR/hs.log" 2>&1 </dev/null &
  HS_PID=$!
  local tries=0 port=""
  while [ "$tries" -lt 300 ] && [ -e "/proc/$HS_PID" ]; do
    port="$(listen_port_of "$HS_PID")"
    [ -n "$port" ] && curl --noproxy "*" -fsS -o /dev/null "http://127.0.0.1:$port/_matrix/client/versions" 2>/dev/null && break
    port=""
    sleep 0.1; tries=$((tries+1))
  done
  if [ -z "$port" ]; then
    HS_ERR="matrix-hs failed to start: $(tail -n 2 "$HS_DIR/hs.log" | tr '\n' ' ')"
    return 1
  fi
  HS_URL="http://127.0.0.1:$port"
}

# purpose: end the homeserver start_hs raised, if any, and remove its data dir.
stop_hs() {
  if [ -n "${HS_PID:-}" ] && [ -e "/proc/$HS_PID" ]; then
    kill "$HS_PID" 2>/dev/null
    local i=0
    while kill -0 "$HS_PID" 2>/dev/null && [ "$i" -lt 50 ]; do sleep 0.1; i=$((i+1)); done
    kill -9 "$HS_PID" 2>/dev/null
  fi
  [ -n "${HS_DIR:-}" ] && rm -rf "$HS_DIR"
  HS_PID=""
  HS_DIR=""
}

# purpose: say whether the listed app test targets take in a wire test of this tree.
wants_hs() {
  local t w
  for w in "${WIRE_TESTS[@]}"; do
    [ -f "$ROOT/$w" ] || continue
    for t in "$@"; do
      [ "$t" = test ] || [ "$t" = "$w" ] && return 0
    done
  done
  return 1
}

# purpose: run the app part (the app's flutter tests) and log it.
# intent: The trunk gate runs the whole suite under test/ (the schema widget test is one of its
#   files). Until 2026-12-21 this part ran only test/barechat/schema_scenarios_test.dart, so the
#   other ~700 app test files ran in no gate and a branch could break any of them unseen.
#   HG_APP_TESTS (space-separated paths under the tree) narrows the run to those files: a branch
#   check passes the tests of the files the branch touches. Listed paths missing in this tree are
#   dropped; nothing left means the schema widget test alone. Failing tests stay named in the
#   "Failing tests:" summary of app.log. A failed run gets the schema scenarios run once more and
#   appended: push_build's skip_uncovered needs their lines to judge a skipped platform step, and a
#   killed or truncated suite can lose them (22.12: register absent from a red run's log).
run_app() {
  APP_STATUS=skip
  APP_REASON=""
  [ "$APP" = run ] || return 0
  local targets=() t
  if [ -n "${HG_APP_TESTS+x}" ]; then
    for t in $HG_APP_TESTS; do
      [ -f "$ROOT/$t" ] && targets+=("$t")
    done
    [ ${#targets[@]} -gt 0 ] || targets=(test/barechat/schema_scenarios_test.dart)
  else
    targets=(test)
  fi
  build_core_lib
  if [ -n "$CORE_LIB_ERR" ]; then
    APP_STATUS=fail
    APP_REASON="$CORE_LIB_ERR"
    return 0
  fi
  local wire=()
  if wants_hs "${targets[@]}"; then
    if ! start_hs; then
      APP_STATUS=fail
      APP_REASON="the wire tests have no homeserver: $HS_ERR"
      return 0
    fi
    # "matrix-hs <version> <build>": cases that need a newer server skip by it.
    local version
    version="$(timeout 10 "$HG_HS_BIN" --version 2>/dev/null | awk 'NR==1 {print $2}')"
    wire=(BC_WIRE_HS="$HS_URL" E2E_HS="$HS_URL" BC_WIRE_REQUIRED=1 BC_WIRE_HS_VERSION="$version")
  fi
  (cd "$ROOT" && LD_LIBRARY_PATH="$HG_CORE_TARGET_DIR/release${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}" \
    "${PREFIX[@]}" env -u HTTP_PROXY -u HTTPS_PROXY -u ALL_PROXY -u http_proxy -u https_proxy -u all_proxy \
    ${wire[@]+"${wire[@]}"} "$HG_FLUTTER" test "${targets[@]}" --file-reporter json:"$OUT/app.json") \
    >"$OUT/app.log" 2>&1
  local rc=$?
  stop_hs
  # The coverage evidence of a skipped platform step must survive a red suite (push_build
  # skip_uncovered): run the schema scenarios alone and append when the suite did not end green.
  if [ $rc -ne 0 ] && [ -f "$ROOT/test/barechat/schema_scenarios_test.dart" ]; then
    (cd "$ROOT" && LD_LIBRARY_PATH="$HG_CORE_TARGET_DIR/release${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}" \
      "${PREFIX[@]}" env -u HTTP_PROXY -u HTTPS_PROXY -u ALL_PROXY -u http_proxy -u https_proxy -u all_proxy \
      "$HG_FLUTTER" test test/barechat/schema_scenarios_test.dart) \
      >>"$OUT/app.log" 2>&1
  fi
  if [ $rc -eq 0 ]; then
    APP_STATUS=ok
  else
    APP_STATUS=fail
    APP_REASON="$(grep 'Some tests failed' "$OUT/app.log" | tail -n 1)"
    [ -n "$APP_REASON" ] || APP_REASON="flutter exit code $rc"
  fi
}

# purpose: name the first failed step of a scenario log and what it expected.
# intent: a reason that only counts problems sends the reader to a log that may
#   be gone; the first failed row is the cause, later rows follow from it.
# input: the runner log: rows "<scenario>\t<step>\t<verdict>\t<detail>".
# output: "step <step>: <detail>" on one line, bounded; empty without such a row.
first_problem() {
  awk -F'\t' '$3 == "fail" { printf "step %s: %.600s", $2, $4; exit }' "$1"
}

# purpose: print the port process $1 listens on at 127.0.0.1, if it does yet.
# intent: the server is given port 0 and the system picks a free one, so no two
#   runs can meet on a port and the answer on it is this run's own server.
listen_port_of() {
  ss -ltnpH 2>/dev/null | awk -v p="pid=$1," 'index($0, p) && $4 ~ /^127\.0\.0\.1:/ { sub(/.*:/, "", $4); print $4; exit }'
}

# purpose: run the self-contained console gate.
# intent: raises matrix-hs on 127.0.0.1, registers two fresh users, runs a
# console scenario, tears down. Sets CORE_STATUS/CORE_REASON.
run_console_selfcontained() {
  CORE_STATUS=fail
  CORE_REASON=""
  hs_bin="$HG_HS_BIN"
  if [ ! -x "$hs_bin" ]; then CORE_REASON="matrix-hs binary not executable: $hs_bin"; return 0; fi
  if [ "$BC_CONSOLE_BIN_SUPPLIED" -eq 1 ]; then
    console_bin="$BC_CONSOLE_BIN"
  else
    build_console_bin
    if [ -n "$CONSOLE_BUILD_ERR" ]; then CORE_REASON="$CONSOLE_BUILD_ERR"; return 0; fi
    console_bin="$CONSOLE_BIN_PATH"
  fi
  if [ ! -x "$console_bin" ]; then CORE_REASON="bc_console binary not executable: $console_bin"; return 0; fi
  if ! console_has_verbs "$console_bin"; then
    CORE_REASON="bc_console lacks ignore/unignore verbs (stale binary): $console_bin — let --core console build it from the tree or set BC_CONSOLE_BIN to a binary built from this tree"
    return 0
  fi

  local user_a user_b pass rc
  user_a="hg_${$}_${RANDOM}"
  user_b="hg_${$}_${RANDOM}_b"
  pass="hgpass_${$}_${RANDOM}"
  if ! start_hs; then CORE_REASON="$HS_ERR"; return 0; fi
  data_dir="$HS_DIR"

  export BARECHAT_HS="$HS_URL"
  local hs_url="$BARECHAT_HS"

  # register two users
  "$console_bin" register "$user_a" "$pass" >"$OUT/reg_a.log" 2>&1 || { CORE_REASON="register A failed: $(tail -n 1 "$OUT/reg_a.log")"; return 0; }
  "$console_bin" register "$user_b" "$pass" >"$OUT/reg_b.log" 2>&1 || { CORE_REASON="register B failed: $(tail -n 1 "$OUT/reg_b.log")"; return 0; }

  # scenario: A creates room, invites B, B joins, A sends, both sync, both see room
  local room_id
  room_id="$("$console_bin" create-room "$user_a" "$pass" "gatetest" 2>"$OUT/cr.log" | python3 -c 'import sys,json; print(json.load(sys.stdin).get("room_id",""))' 2>/dev/null)"
  if [ -z "$room_id" ]; then CORE_REASON="create-room failed: $(tail -n 1 "$OUT/cr.log")"; return 0; fi

  "$console_bin" invite "$user_a" "$pass" "$room_id" "@$user_b:localhost" >"$OUT/inv.log" 2>&1 || { CORE_REASON="invite failed: $(tail -n 1 "$OUT/inv.log")"; return 0; }
  "$console_bin" join "$user_b" "$pass" "$room_id" >"$OUT/join.log" 2>&1 || { CORE_REASON="join failed: $(tail -n 1 "$OUT/join.log")"; return 0; }
  "$console_bin" send "$user_a" "$pass" "$room_id" "hello gate" >"$OUT/send.log" 2>&1 || { CORE_REASON="send failed: $(tail -n 1 "$OUT/send.log")"; return 0; }
  "$console_bin" sync "$user_a" "$pass" >"$OUT/sync_a.log" 2>&1 || { CORE_REASON="sync A failed"; return 0; }
  "$console_bin" sync "$user_b" "$pass" >"$OUT/sync_b.log" 2>&1 || { CORE_REASON="sync B failed"; return 0; }

  # verify both see the room
  if ! { rooms="$("$console_bin" rooms "$user_a" "$pass" 2>"$OUT/rooms_a.log")" && grep -q "$room_id" <<<"$rooms"; }; then
    CORE_REASON="A does not see room $room_id"; return 0
  fi
  if ! { rooms="$("$console_bin" rooms "$user_b" "$pass" 2>"$OUT/rooms_b.log")" && grep -q "$room_id" <<<"$rooms"; }; then
    CORE_REASON="B does not see room $room_id"; return 0
  fi

  # The console scenarios are real scenarios, not smoke assertions: they run
  # against this same self-contained server. The ignore/unignore visibility
  # guard has B send into the common room while A ignores and unignores B, and
  # the core's feed/preview filters decide what A sees; join-state checks the
  # core's room-row encryption flag against the server's own state. Every
  # generated *.console.g.tsv runs, so a new console scenario is covered by the
  # gate without a second list to keep in step.
  #
  # Every scenario gets its own user pair and so its own room: with one shared
  # pair, a scenario's room list held every other scenario's room and a preview
  # check could read the wrong one. Independent pairs let the scenarios run in
  # parallel (HG_CONSOLE_JOBS at a time) instead of waiting for each other.
  local acc_file="$data_dir/accounts" acc_cmd="$data_dir/accounts.sh"
  printf '%s=%s\n%s=%s\n' "$user_a" "$pass" "$user_b" "$pass" >"$acc_file"
  local -a tsvs=() users_a=() users_b=() logs=() rcs=() pids=()
  local tsv i n start end
  for tsv in "$ROOT"/tool/scenario/generated/*.console.g.tsv; do
    tsvs+=("$tsv")
  done
  n=${#tsvs[@]}
  for ((i = 0; i < n; i++)); do
    users_a[i]="hg_${$}_${i}_${RANDOM}a"
    users_b[i]="hg_${$}_${i}_${RANDOM}b"
    printf '%s=%s\n%s=%s\n' "${users_a[i]}" "$pass" "${users_b[i]}" "$pass" >>"$acc_file"
    logs[i]="$OUT/console-$(basename "${tsvs[i]}" .g.tsv).log"
  done
  chmod 600 "$acc_file"
  # The gate's users carry a pid suffix, not stand_accounts.sh's [a-z0-9]+ suffix and
  # bc_lin_ prefix: give the driver a one-shot lookup over this gate's own file.
  cat >"$acc_cmd" <<'EOS'
#!/usr/bin/env bash
set -euo pipefail
u="$2"; line="$(grep "^${u}=" "$STAND_ACCOUNTS_FILE" | tail -1)"
[ -n "$line" ] || exit 1
if [ "${3:-}" = "--password" ]; then printf '%s\n' "${line#*=}"; else printf '%s\n' "$u"; fi
EOS
  chmod +x "$acc_cmd"
  for ((i = 0; i < n; i++)); do
    "$console_bin" register "${users_a[i]}" "$pass" >"$OUT/reg_${i}_a.log" 2>&1 \
      || { CORE_REASON="register A failed: $(tail -n 1 "$OUT/reg_${i}_a.log")"; return 0; }
    "$console_bin" register "${users_b[i]}" "$pass" >"$OUT/reg_${i}_b.log" 2>&1 \
      || { CORE_REASON="register B failed: $(tail -n 1 "$OUT/reg_${i}_b.log")"; return 0; }
  done

  local jobs="${HG_CONSOLE_JOBS:-6}"
  case "$jobs" in '' | *[!0-9]* | 0) jobs=6 ;; esac
  [ "$jobs" -le "$n" ] || jobs=$n
  # waves of HG_CONSOLE_JOBS scenarios, each wave waited for as a whole: the
  # scenarios of a wave run at once and the next wave starts when all are done.
  for ((start = 0; start < n; start += jobs)); do
    end=$((start + jobs))
    [ "$end" -le "$n" ] || end=$n
    for ((i = start; i < end; i++)); do
      (cd "$ROOT" && WL_USER_A="${users_a[i]}" WL_USER_B="${users_b[i]}" WL_ACCOUNTS="$acc_file" \
        WL_ACCOUNTS_CMD="$acc_cmd" BARECHAT_HS="$hs_url" BC_CONSOLE_BIN="$console_bin" \
        "${PREFIX[@]}" "$HG_PYTHON" tool/scenario/headless_runner.py --driver console \
        "${tsvs[i]}") >"${logs[i]}" 2>&1 &
      pids[i]=$!
    done
    for ((i = start; i < end; i++)); do
      wait "${pids[i]}"
      rcs[i]=$?
    done
  done

  # the first red in scenario order is the one reported, as the serial loop did
  local summary
  for ((i = 0; i < n; i++)); do
    [ "${rcs[i]}" -eq 0 ] && continue
    summary="$(grep '^summary:' "${logs[i]}" | tail -n 1)"
    if [ -n "$summary" ]; then
      CORE_REASON="console scenario $(basename "${tsvs[i]}") failed: $summary; $(first_problem "${logs[i]}")"
    else
      CORE_REASON="console scenario $(basename "${tsvs[i]}") failed: runner exit ${rcs[i]} — $(tail -n 1 "${logs[i]}" | cut -c1-160)"
    fi
    return 0
  done

  CORE_STATUS=ok
  CORE_REASON=""
  return 0
}

# START_RUN_TOOL_TESTS
# purpose: run the python tests of the scenario runner (test/tool) as part of the trunk gate.
# intent: no build or acceptance step ran them, so the runner's model stayed red for weeks
#   while the schema grew; flutter test does not see python files.
# input: APP (the tests run with the app part), HG_TOOL_TESTS_CMD (default
#        "<HG_PYTHON> test/tool/test_headless_runner.py", run in the tree root).
# output: sets TOOL_STATUS (ok|fail|skip) and TOOL_REASON; log $OUT/tool-tests.log.
# END_RUN_TOOL_TESTS
run_tool_tests() {
  TOOL_STATUS=skip
  TOOL_REASON=""
  [ "$APP" = run ] || return 0
  [ -f "$ROOT/test/tool/test_headless_runner.py" ] || return 0
  # shellcheck disable=SC2086
  if (cd "$ROOT" && PYTHONDONTWRITEBYTECODE=1 "${PREFIX[@]}" \
      ${HG_TOOL_TESTS_CMD:-$HG_PYTHON test/tool/test_headless_runner.py}) >"$OUT/tool-tests.log" 2>&1; then
    TOOL_STATUS=ok
  else
    TOOL_STATUS=fail
    TOOL_REASON="$(sed -n 's/^\(FAIL\|ERROR\): \([^ ]*\).*/\2/p' "$OUT/tool-tests.log" | tr '\n' ' ')"
    TOOL_REASON="tool test failed: ${TOOL_REASON:-$(tail -n 1 "$OUT/tool-tests.log" | cut -c1-160)}"
  fi
}

# purpose: run the core part.
run_core() {
  CORE_STATUS=skip
  CORE_REASON=""
  [ "$CORE" != skip ] || return 0
  if [ "$CORE" = console ]; then
    run_console_selfcontained
    return 0
  fi
  (cd "$ROOT" && "${PREFIX[@]}" "$HG_PYTHON" tool/scenario/headless_runner.py \
    --driver "$CORE" --modelled tool/scenario/generated/*.headless.g.tsv) >"$OUT/core.log" 2>&1
  local rc=$?
  if [ $rc -eq 0 ]; then
    CORE_STATUS=ok
  else
    CORE_STATUS=fail
    CORE_REASON="$(grep '^summary:' "$OUT/core.log" | tail -n 1)"
    [ -n "$CORE_REASON" ] || CORE_REASON="runner exit code $rc"
  fi
}

# purpose: name the tree this verdict is about.
# intent: a verdict that does not carry its commit is read as the tip's: on 22.12 the
#   published HEADLESS FAIL was a 16-commit-old run's and was taken for the tip's.
#   The sha (and +dirty when the tree differs from it) makes every row attributable;
#   outside a git checkout it says unknown instead of guessing.
tree_tag() {
  local sha
  sha="$(git -C "$ROOT" rev-parse --short=12 HEAD 2>/dev/null)"
  if [ -z "$sha" ]; then printf 'sha=unknown'; return 0; fi
  if ! git -C "$ROOT" diff --quiet HEAD -- 2>/dev/null; then sha="$sha+dirty"; fi
  printf 'sha=%s' "$sha"
}

# purpose: print the single verdict line and exit with its code.
verdict() {
  local n core_tag tests_tag tree
  n="$(find "$ROOT/tool/scenario/generated" -maxdepth 1 -name '*.headless.g.tsv' 2>/dev/null | wc -l)"
  core_tag="$CORE:$CORE_STATUS"
  tree="$(tree_tag)"
  if [ "$CORE_TESTS_STATUS" = skip ]; then tests_tag=skip; else tests_tag="$CORE_TESTS_COUNT"; fi
  if [ "$APP_STATUS" != fail ] && [ "$TOOL_STATUS" != fail ] && [ "$CORE_STATUS" != fail ] \
    && [ "$CORE_TESTS_STATUS" != fail ]; then
    echo "HEADLESS GATE: OK app=$APP_STATUS core=$core_tag scenarios=$n core_tests=$tests_tag $tree log=$OUT"
    exit 0
  fi
  local part reason
  if [ "$APP_STATUS" = fail ]; then part=app; reason="$APP_REASON"
  elif [ "$TOOL_STATUS" = fail ]; then part=tool-tests; reason="$TOOL_REASON"
  elif [ "$CORE_STATUS" = fail ]; then part=core; reason="$CORE_REASON"
  else part=core-tests; reason="$CORE_TESTS_REASON"; fi
  echo "HEADLESS GATE: FAIL part=$part app=$APP_STATUS core=$core_tag core_tests=$tests_tag $tree reason=$reason log=$OUT"
  exit 1
}

# purpose: entry point.
main() {
  parse_args "$@"
  OUT="${HG_OUT:-${TMPDIR:-/var/tmp}/headless-gate-$(date -u +%Y%m%dT%H%M%SZ)-$$}"
  mkdir -p "$OUT" || usage_error "cannot create log dir"
  set_prefix
  HS_PID=""
  HS_DIR=""
  trap stop_hs EXIT
  trap 'stop_hs; exit 143' TERM
  run_app
  run_tool_tests
  run_core
  run_core_tests
  verdict
}

main "$@"