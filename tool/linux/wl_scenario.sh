#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_WL_SCENARIO
# purpose: One-command live-use scenario on a workstation monitor: sign in, a conversation in
#   both directions with a second side, restart with the saved session, and a server outage
#   with recovery. One frame per step, a TSV table, one result line.
# intent: Side A is the app in a nested sway (stand_wl.sh); side B is a console client
#   (wl_peer.py) in a separate process: it needs no second window and no key exchange, so
#   a failure points at A's app, not at B's driving. The room is therefore created UNENCRYPTED
#   by B and the table says so.
#   Input goes in only after the app logged its first frame; passwords go through stdin.
#   Everything this run started is stopped by recorded pid on any outcome, and the server is
#   started again if the run stopped it.
# context: WL_GATES=1 makes the room encrypted and, after the join, hands over to wl_gates.sh: a second
#   app instance (side B, its own nested sway and profile) sends from the composer, and the blocks
#   G1 (chat-list preview after a restart), G2 (a reaction leaves A only as m.room.encrypted, adds no
#   bubble, shows on both sides, revoke removes it) and R (WL_R_N repeats of one typed line,
#   WL_R_PAUSE seconds before typing) run there; see that file.
#   Env (all required unless marked): WL_USER_A and WL_USER_B (suffixes of two EXISTING accounts, users bc_lin_<suffix>;
#   no account is ever registered and there is no default pair), WL_BUNDLE (bundle dir), WL_HS_DIR (dir with start.sh
#   and stop.sh; an in-repo copy that takes its binary, data and address from the environment
#   is tool/linux/tesths), WL_HS_URL, WL_ACCOUNTS (credentials file, user=password lines), WL_OUT (frames
#   root), WL_SERVER_NAME (the homeserver's name in user ids), STAND_WL_PARENT, STAND_WL_CONF (see stand_wl.sh). Optional: WL_EXPECT_BUILD (commit
#   prefix BASE.txt must carry), WL_OFFLINE_RE (words the app shows without a network), WL_SYNC_WAIT
#   (s), WL_NET_WAIT (s), WL_UP_SETTLE (s the app gets after it reports itself synchronized),
#   WL_HS_TOKEN_SECRET_FILE (file with the server token secret; WL_HS_USER, default agent),
#   WL_RUN_ID (names this run's room), WL_AGENT (0 = skip the agent chat steps after the restart, default on: a local OpenAI-compatible
#   stub, tool/scenario/agent_stub.py), WL_AGENT_KEYS_FILE (NAME=value lines; when readable, the steps agent_free_<provider> run for the
#   entries of tool/scenario/agent_free_models.json, WL_AGENT_FREE_SPEC overrides that path; after agent_chat_restart the steps agent_switch_mid_chat,
#   agent_model_missing, agent_bad_key, agent_no_network, agent_two_chats, agent_effort_restart, agent_search run against the same stub), WL_PEER_CMD, WL_ACCOUNTS_CMD, WL_LEFTOVER_CHECK (test hooks), WL_WAIT_PCT (test only).
#   Output: `SCENARIO: OK steps=N table=<file>` or `SCENARIO: FAIL step=<name> table=<file>`.
# END_WL_SCENARIO
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
# shellcheck source=l10n_re.sh
. "$here/l10n_re.sh"   # l10n_re, login_form_re: every UI label needle comes from the arb files
# shellcheck source=stand_wl.sh
. "$here/stand_wl.sh"
# shellcheck source=stand_lib.sh
. "$here/stand_lib.sh"
# shellcheck source=wl_stall.sh
. "$here/wl_stall.sh"   # stall_dump, needed from the login phase on
# shellcheck source=wl_gates_lib.sh
. "$here/wl_gates_lib.sh"   # the gates' verdict functions; wl_gates.sh sources it again, harmlessly
unset http_proxy https_proxy HTTP_PROXY HTTPS_PROXY ALL_PROXY
export STAND_IO=wayland
# --list-stale: dry mode. Signs both accounts of the pair in over the API and prints the scen-/scn- rooms
# each one is joined to, with the time of the last event. Reads only: no leave, forget or redact.
# Passwords come from WL_PASS_A / WL_PASS_B when set, else from the accounts helper; never printed or logged.
if [ "${1:-}" = "--list-stale" ]; then
  : "${WL_HS_URL:?WL_HS_URL is not set}" "${WL_USER_A:?WL_USER_A is not set}" "${WL_USER_B:?WL_USER_B is not set}"
  export WL_HS_URL STAND_ACCOUNTS_FILE="${WL_ACCOUNTS:-}" STAND_HOMESERVER="$WL_HS_URL"
  ls_peer() { ${WL_PEER_CMD:-python3 "$here/wl_peer.py"} "$@"; }
  ls_tok="$(mktemp -d)"; ls_rc=0
  for ls_side in A B; do
    if [ "$ls_side" = A ]; then ls_u="$WL_USER_A"; ls_pw="${WL_PASS_A:-}"; else ls_u="$WL_USER_B"; ls_pw="${WL_PASS_B:-}"; fi
    [ -n "$ls_pw" ] || ls_pw="$("${WL_ACCOUNTS_CMD:-$repo/scripts/stand_accounts.sh}" get "$ls_u" --password)"
    printf '%s' "$ls_pw" | ls_peer login "bc_lin_$ls_u" "$ls_tok/$ls_side" >/dev/null 2>&1 || { echo "$ls_side sign-in failed"; ls_rc=1; continue; }
    ls_peer list-stale "$ls_tok/$ls_side" "$ls_side" 2>&1 | sed -E 's/b[ce]_[a-z]+_[a-z0-9]+/<L>/g' || ls_rc=1
    ls_peer logout "$ls_tok/$ls_side" >/dev/null 2>&1 || true
  done
  rm -rf "$ls_tok"; exit "$ls_rc"
fi

: "${WL_BUNDLE:?WL_BUNDLE is not set}" "${WL_HS_DIR:?WL_HS_DIR is not set}" "${WL_HS_URL:?WL_HS_URL is not set}"
: "${WL_SERVER_NAME:?WL_SERVER_NAME is not set}" "${WL_ACCOUNTS:?WL_ACCOUNTS is not set}" "${WL_OUT:?WL_OUT is not set}"
: "${STAND_WL_PARENT:?STAND_WL_PARENT is not set}" "${STAND_WL_CONF:?STAND_WL_CONF is not set}"
sync_wait="${WL_SYNC_WAIT:-40}"; net_wait="${WL_NET_WAIT:-90}"; wait_pct="${WL_WAIT_PCT:-100}"
offline_re="${WL_OFFLINE_RE:-нет (сети|соединения|подключения)|без сети|не удалось|ошибка сети|офлайн|offline|no connection|переподключ|reconnect}"
run="${WL_RUN_ID:-$(date +%H%M%S)}"
out="$WL_OUT/scn-$(date +%Y%m%d-%H%M%S)"
# one tag per run, inherited by every process we start and by the leftover checker
export LEFTOVER_RUN_TAG="wl-$run-$$-$(date +%s)"
umask 077
mkdir -p "$out"; chmod 700 "$out"
export STAND_WL_RUN="$out/run"; mkdir -p "$STAND_WL_RUN"
table="$out/steps.tsv"; log="$out/scenario.log"; : >"$table"; : >"$log"
# every row of steps.tsv (this file's steps and wl_gates.sh's gate and repeat rows) goes through steps_row, which adds
# the step's wall ms as a 5th column (time since the previous row, the first since this point); stand_lib's 4-column writer is shadowed
export WL_STEP_MARK="$out/.step-mark"; wl_step_begin "$WL_STEP_MARK"
steps_row() { wl_timed_row "$@"; }
export WL_HS_URL STAND_ACCOUNTS_FILE="$WL_ACCOUNTS" STAND_HOMESERVER="$WL_HS_URL"
peer() { ${WL_PEER_CMD:-python3 "$here/wl_peer.py"} "$@"; }
accounts() { "${WL_ACCOUNTS_CMD:-$repo/scripts/stand_accounts.sh}" "$@"; }
t0="$(date +%s)"
steps=0; last_frame=""; prev_frame=""; pids=""; hs_stopped=0; done_flag=0
: "${WL_USER_A:?WL_USER_A is not set: the existing account suffix of side A (user bc_lin_<suffix> in the accounts file); this scenario never registers accounts}"
: "${WL_USER_B:?WL_USER_B is not set: the existing account suffix of side B (user bc_lin_<suffix> in the accounts file); this scenario never registers accounts}"
ua="$WL_USER_A"; ub="$WL_USER_B"; room="scn-$run"; homeA="$out/profile-a"
# API tokens live outside $out (run directories are copied off the node); cleanup logs out and removes them
tokdir="$(mktemp -d)"; tokB="$tokdir/b"
mxid_a="@bc_lin_$ua:$WL_SERVER_NAME"; tokA="$tokdir/a"
# OCR reads the Latin prefix of the room name unreliably (scn- comes out as Cyrillic letters) but the
# digits of the run id reliably: every match on the room keys on the digits, as a whole number.
rkey="${room//[!0-9]/}"; [ -n "$rkey" ] || rkey="$room"
room_re="(^|[^0-9])$rkey([^0-9]|\$)"
say() { printf '%s\n' "$*" >>"$log"; }
pw_of() { accounts get "$1" --password; }
# purpose: Delete the stale devices of both accounts before setup, through the shared tool/scenario/stand_prep.py (the
#   password is read there from STAND_ACCOUNTS_FILE and goes to bc_console on stdin). A failed prune never changes the verdict.
# input: globals ua, ub, repo. output: none; the notes go to the log.
prune_stale_devices() {
  ${WL_PREP_CMD:-python3 "$repo/tool/scenario/stand_prep.py"} prune "bc_lin_$ua" "bc_lin_$ub" >>"$log" 2>&1 || say "peer prune: helper failed"
  return 0
}

# purpose: Stop everything this run recorded, restart the server if it was stopped.
# input: globals pids, hs_stopped. output: none; sets left. sideEffects: TERM/KILL on recorded pids.
cleanup() {
  local tf lres lbad=""
  # the server must answer before the room is left: a run that died while it was down restarts it first
  if [ "$hs_stopped" = 1 ]; then
    if hs_up || hs_start >>"$log" 2>&1; then hs_stopped=0; else say "cleanup: server restart failed (start.sh rc=$?), the shared server is down"; fi
  fi
  # each side leaves and forgets ITS OWN room, by the id this run recorded (rid, set when B created it);
  # no id, no call. The result is a row in cleanup.tsv and one log line, never the verdict.
  case "${rid:-}" in
    '!'*)
      for tf in "$tokA" "$tokB"; do
        [ -f "$tf" ] || { lbad="$lbad no-session"; continue; }
        lres="$(peer leave "$tf" "$rid" 2>&1 | sed -E 's/b[ce]_[a-z]+_[a-z0-9]+/<L>/g')" || true
        case "$lres" in "left and forgot") ;; *) lbad="$lbad [$lres]" ;; esac
      done
      if [ -z "$lbad" ]; then steps_row "$out/cleanup.tsv" room_cleanup OK "" "A and B left and forgot the run's own room"
      else steps_row "$out/cleanup.tsv" room_cleanup FAIL "" "room not fully left:$lbad"; say "cleanup: room not fully left:$lbad"; fi ;;
  esac
  for tf in "$tokA" "$tokB"; do
    if [ -f "$tf" ]; then peer logout "$tf" >>"$log" 2>&1 || say "cleanup: logout of an API session failed"; fi
  done
  rm -rf "$tokdir" "$out/.toka" "$out/.tokb"
  left="$(teardown_pids "$pids")" || say "teardown: still alive: $left"
}
verdict_printed=""
# purpose: The verdict line for a run that died without printing one (a signal or an environment death
#   mid-step): without it the driver reports SCENARIO=none and a red carries no reason. input: $1 the
#   exit rc. output: the SCENARIO line on stdout when rc is not 0 and no verdict was printed.
honest_verdict() {
  local rc="$1" last
  if [ "$rc" -eq 0 ] || [ -n "$verdict_printed" ]; then return 0; fi
  last="$(tail -n 1 "$table" 2>/dev/null | cut -f1)"
  say "the run ended with rc=$rc before its verdict; the last booked step is ${last:-none}"
  printf 'SCENARIO: FAIL step=%s table=%s (the run ended with rc=%s before its verdict line; last booked step: %s; a signal or an environment death mid-step, not a product verdict)\n' "${last:-run}" "$table" "$rc" "${last:-none}"
}
trap 'say "run ended on SIGINT"; exit 130' INT
trap 'say "run ended on SIGTERM"; exit 143' TERM
trap 'rc=$?; cleanup; honest_verdict "$rc"' EXIT

# purpose: Mask logins in a step note: a Matrix user id (@name:server) or a bc_/be_ test login becomes one fixed token, so a published table or log carries none.
#   input: $1 text. output: the text with <login> in place of each login.
mask_logins() {
  printf '%s' "$1" | sed -E "s/@[A-Za-z0-9._=\/-]+:[A-Za-z0-9.:-]+/<login>/g; s/b[ce]_[a-z]+_[a-z0-9]+/<login>/g"
}

# purpose: End the run with the one failure line. input: $1 step, $2 reason. sideEffects: exits 1.
fail() {
  local why; why="$(mask_logins "${2:-step did not complete}")"
  verdict_printed=1
  crash_dump   # the app process is gone: what the system kept about its death goes to crash-<pid>.txt (wl_stall.sh)
  steps_row "$table" "$1" FAIL "$last_frame" "$why"
  say "FAIL $1 ${2:+$why}"
  wl_total_line "$table" "$repo" | tee -a "$log"
  printf 'SCENARIO: FAIL step=%s table=%s\n' "$1" "$table"; exit 1
}
# purpose: Count a step that has a frame of its own. input: $1 name, $2 evidence text.
step() {
  frame_fresh "$last_frame" "$prev_frame" || fail "$1" "no frame of its own for the step"
  local note; note="$(mask_logins "${2:-}")"
  steps=$((steps + 1)); say "OK $1: $note"
  steps_row "$table" "$1" OK "$last_frame" "$note"; prev_frame="$last_frame"
}
# WL_MEDIA: unset = media steps run, 0 = skipped, anything else stops the run here
media_on="$(wl_media_mode 2>>"$log")" || fail media_switch "$(tail -1 "$log")"
# purpose: One frame into $out/<name>.png; fails the step if grim gave none.
shot() { last_frame=""; wl_frame "$out/$1.png" 2>>"$log" && [ -s "$out/$1.png" ] || fail "$2" "no frame could be taken"; last_frame="$out/$1.png"; }
# purpose: Does the composer text hold the typed line? OCR is gone: the text comes from the accessibility tree
#   (composer_read). A run of digits may be split by a space in some embedders, so spaces are dropped on both sides.
composer_has() { local t="${1// /}" n="${2// /}"; case "$t" in *"$n"*) return 0 ;; esac; return 1; }
# purpose: The text typed into the composer, lower case, from the accessibility tree ONLY (the Atspi Text of the node
#   composer_needle names; l10n chatInputMessageHint, chat_input.dart). No frame, no OCR, no fallback. input: $1 the
#   step to fail on a miss. output: the global composer_txt (empty for an empty field); call it in the MAIN shell, never
#   inside $(...), or the fail would only end the subshell. A tree that cannot be read, or no composer
#   node in it, FAILS the step with the reason (wl_semantics.py field: rc 2 UNAVAILABLE line, rc 1 no such node).
composer_read() {
  local pid all rc c; pid="$(cat "$STAND_WL_RUN/app.pid" 2>/dev/null)"
  all="$(timeout "${WL_SEMANTICS_TIMEOUT:-6}" ${WL_SEMANTICS_CMD:-python3 "$here/wl_semantics.py"} field --regex ${pid:+--pid "$pid"} --role text "$(composer_needle)" 2>&1; echo "rc=$?")"
  rc="${all##*rc=}"; c="${all%rc=*}"
  case "$rc" in
    0) composer_txt="$(printf '%s' "$c" | tr '\n' ' ' | python3 -c 'import sys; print(" ".join(sys.stdin.read().split()).lower())')" ;;
    1) fail "${1:-composer}" "accessibility tree has no composer text field matching $(composer_needle)" ;;
    124) stall_dump "${1:-composer}"; fail "${1:-composer}" "accessibility tree unavailable (rc 124): the tree read did not answer within ${WL_SEMANTICS_TIMEOUT:-6}s" ;;
    *) fail "${1:-composer}" "accessibility tree unavailable (rc $rc): $(printf '%s\n' "$c" | grep -v '^$' | tail -n1)" ;;
  esac
}
# purpose: The one needle that says "the chat list is on screen": the name of the room search field in the accessibility
#   tree, l10n chatListSearchRoomsHint «Поиск комнат…» / "Search rooms…" (chat_list.dart:1477-1509, the same text as
#   search_field_act: the field is found by id, this stays text). Lower case match on the tree text, an ERE.
list_needle() { l10n_re chatListSearchRoomsHint; }
# purpose: The first-sync state of the chat list: the header «Чаты (N)» / "Chats (N)" is on screen and
#   no list is (no search field), i.e. signed in and syncing, not a failure. input: $1 the tree text
#   (lower case, as sem_text prints it). output: none; rc 0 if syncing, 1 if not. The "(N)" is required,
#   a bare "чаты" is not enough.
chats_syncing() {
  printf '%s' "$1" | grep -Eq "$(l10n_re --suffix ' ?[(\[{]? ?[0-9]+' chats)" || return 1
  printf '%s' "$1" | grep -Eq "$(list_needle)|$(login_form_re)" && return 1
  return 0
}
# purpose: Re-shoot every 3 s until the frame's text matches. input: name, step, extended regex, [seconds].
# output: none; rc 1 at the limit. sideEffects: sets last_frame, text.
text=""
# purpose: Does the text match every pattern of a list separated by ' && ' (extended regexes)?
# input: $1 text, $2 the list. output: none; rc 0 if all match.
has_all() {
  local rest="$2" one
  while :; do
    one="${rest%% && *}"
    printf '%s' "$1" | grep -Eq -- "$one" || return 1
    [ "$one" = "$rest" ] && return 0
    rest="${rest#* && }"
  done
}
# purpose: Is every pattern of a ' && ' list in the app's accessibility tree (AT-SPI semantics)? The only way the
#   scenario reads what the app shows: no frame, no OCR.
# input: $1 the list (extended regexes, as wait_text takes it); env SEM_APP_NAME (optional regex): read every
#   accessibility application whose name matches instead of the app itself (wl_semantics.py --app-name; the app's
#   pid then only picks the session bus). output: none; rc 0 yes, 1 no (every needle was looked for in a tree that was read), 2 the
#   tree could not be read (no a11y bus, no app, timeout): the reason is in the global sem_why. sem_why is empty on rc 0 and 1.
#   On rc 0 the global sem_hits holds the matching node lines (name/description), for a failure that must name what matched.
sem_has() {
  local pid args=() rest="$1" one all rc why
  pid="$(cat "$STAND_WL_RUN/app.pid" 2>/dev/null)"
  while :; do
    one="${rest%% && *}"; args+=("$one")
    [ "$one" = "$rest" ] && break
    rest="${rest#* && }"
  done
  # bounded: a slow or stuck tree read must not eat the step's wait budget
  all="$(timeout "${WL_SEMANTICS_TIMEOUT:-6}" ${WL_SEMANTICS_CMD:-python3 "$here/wl_semantics.py"} has --regex ${pid:+--pid "$pid"} ${SEM_APP_NAME:+--app-name "$SEM_APP_NAME"} ${SEM_ROLE:+--role "$SEM_ROLE"} "${args[@]}" 2>&1; echo "rc=$?")"
  rc="${all##*rc=}"; sem_why=""; sem_hits=""
  case "$rc" in
    0) sem_hits="$(printf '%s\n' "${all%rc=*}" | grep -v '^$' | head -n3 | cut -c1-300 | tr '\n' ';')"; return 0 ;;
    1) return 1 ;;
  esac
  why="$(printf '%s\n' "${all%rc=*}" | grep -v '^$' | tail -n1)"
  if [ "$rc" = 124 ]; then
    why="the tree read did not answer within ${WL_SEMANTICS_TIMEOUT:-6}s"
    # the app's threads at the moment of the timeout (wl_stall.sh)
    stall_dump "sem-${step:-has}"
  fi
  sem_why="accessibility tree unavailable (rc $rc): ${why:-no output}"
  return 2
}
# purpose: Select every row of the first table node whose name matches (wl_semantics.py selectall, the AT-SPI Table
#   interface). input: $1 regex, $2 role; env SEM_APP_NAME as in sem_has. output: the one result line, "SELECTED <n>" or
#   the reason (miss / unavailable). rc: that of wl_semantics.py.
sem_select_all() {
  local pid; pid="$(cat "$STAND_WL_RUN/app.pid" 2>/dev/null)"
  timeout "${WL_SEMANTICS_TIMEOUT:-6}" ${WL_SEMANTICS_CMD:-python3 "$here/wl_semantics.py"} selectall --regex ${pid:+--pid "$pid"} ${SEM_APP_NAME:+--app-name "$SEM_APP_NAME"} ${2:+--role "$2"} "$1" 2>&1 | grep -v '^$' | tail -n1
  return "${PIPESTATUS[0]}"
}
# purpose: The names and descriptions of the app's accessibility nodes, one per line, LOWER CASE (the callers grep
#   it case-sensitively for lower-case needles, as they did on the old OCR text). output: text.
sem_text() {
  local pid; pid="$(cat "$STAND_WL_RUN/app.pid" 2>/dev/null)"
  timeout "${WL_SEMANTICS_TIMEOUT:-6}" ${WL_SEMANTICS_CMD:-python3 "$here/wl_semantics.py"} text ${pid:+--pid "$pid"} 2>/dev/null |
    python3 -c 'import sys; sys.stdout.write(sys.stdin.read().lower())'
}
# purpose: Run the first action (Tap, else Focus) of the app's accessibility node whose name matches. input:
#   $1 regex (case-insensitive, on the node's name/description), $2 optional AT-SPI role name ("text",
#   "push button"). output: none; rc 0 the app took the action, 1 no such node / no action / refused, 2 no
#   a11y bus or no app (the caller then clicks at frame coordinates). Measured on the login screen: Tap and
#   Focus both focus a text field, Tap presses a button; screen rectangles of Flutter nodes are unusable,
#   so nothing here clicks at a node's position.
sem_act() {
  local pid; pid="$(cat "$STAND_WL_RUN/app.pid" 2>/dev/null)"
  timeout "${WL_SEMANTICS_TIMEOUT:-6}" ${WL_SEMANTICS_CMD:-python3 "$here/wl_semantics.py"} act --regex ${pid:+--pid "$pid"} ${2:+--role "$2"} "$1" >/dev/null 2>&1
}
# purpose: The only way the scenario acts on an element of the app: a semantics action, never a click at frame
#   coordinates. On a miss ONE line with the reason goes to the log, `<verb>: semantics missed (rc N): <why>`
#   (the last output line of wl_semantics.py, or "no output"), the same text is in the global sem_why, and the
#   caller fails its step with it. A read timeout (rc 124 only) is asked once more, same timeout, as in wl_gates
#   tree_read: the app's threads are dumped at the first miss (stall_dump, wl_stall.sh) and a one-off slow window
#   under load does not fail the step; when the second read misses too, the why names the read timeout instead of
#   the reader's interrupted output. input: $1 verb (for the log), $2 regex (name/description, case-insensitive),
#   $3 optional AT-SPI role name (only where the role is proven right). output: none; rc 0 acted, else the rc
#   of wl_semantics.py (1 no actionable match, 2 no bus/app), sets sem_why. env SEM_ACTION (optional): run the action
#   of that name (LongPress, ...) and nothing else (wl_semantics.py act --action), a node without it is a miss.
#   env SEM_APP_NAME (optional regex): act in the application(s) of that name (the portal's file chooser) instead of the app's pid.
#   A miss (rc 1) also writes $out/miss-<verb>.txt (sem_tree_save; once per verb, WL_MISS_DUMP_MAX files per run, default
#   3) and names it at the end of sem_why.
media_sem_act() {
  local pid all rc why mf try=0 selargs selneedle; pid="$(cat "$STAND_WL_RUN/app.pid" 2>/dev/null)"
  # SEM_ID set: select by accessible id (--id), no needle; else by the regex needle $2
  if [ -n "${SEM_ID:-}" ]; then selargs=(--id "$SEM_ID"); selneedle=(); else selargs=(--regex); selneedle=("$2"); fi
  while :; do
    all="$(timeout "${WL_SEMANTICS_TIMEOUT:-6}" ${WL_SEMANTICS_CMD:-python3 "$here/wl_semantics.py"} act "${selargs[@]}" ${pid:+--pid "$pid"} ${SEM_APP_NAME:+--app-name "$SEM_APP_NAME"} ${3:+--role "$3"} ${SEM_ACTION:+--action "$SEM_ACTION"} ${selneedle[@]+"${selneedle[@]}"} 2>&1; echo "rc=$?")"
    rc="${all##*rc=}"
    if [ "$rc" != 124 ] || [ "$try" != 0 ]; then break; fi
    try=1; stall_dump "act-$1"; sleep "${WL_TREE_RETRY_PAUSE:-1}"
  done
  if [ "$rc" = 0 ]; then say "$1: semantics"; sem_why=""; return 0; fi
  why="$(printf '%s\n' "${all%rc=*}" | grep -v '^$' | tail -n1)"
  [ "$rc" = 124 ] && why="the tree read did not answer within ${WL_SEMANTICS_TIMEOUT:-6}s"
  sem_why="$1: semantics missed (rc $rc): ${why:-no output}"
  # a miss (rc 1) saves the app's whole tree once per verb, at most WL_MISS_DUMP_MAX (3) per run counted as files, so
  # the fix is made from what the screen exposed, not guessed (06.12: the sticker sheet's import button, 30 nodes)
  if [ "$rc" = 1 ] && [ -n "${out:-}" ]; then
    mf="$out/miss-$(printf '%s' "$1" | tr -c 'A-Za-z0-9' '-').txt"
    if [ ! -e "$mf" ] && [ "$(find "$out" -maxdepth 1 -name 'miss-*.txt' 2>/dev/null | wc -l)" -lt "${WL_MISS_DUMP_MAX:-3}" ]; then
      sem_tree_save "$mf"; sem_why="$sem_why; tree dump: $mf"
    fi
  fi
  say "$sem_why"
  return "$rc"
}
# purpose: Text content of the first accessibility text field whose name matches. input: $1 regex, $2 optional
#   role. output: the text; rc 0 found, 1 none, 2 unavailable (output empty then).
sem_field() {
  local pid; pid="$(cat "$STAND_WL_RUN/app.pid" 2>/dev/null)"
  timeout "${WL_SEMANTICS_TIMEOUT:-6}" ${WL_SEMANTICS_CMD:-python3 "$here/wl_semantics.py"} field --regex ${pid:+--pid "$pid"} ${2:+--role "$2"} "$1" 2>/dev/null
}
# purpose: The semantics name of the chat composer: the label chat_input.dart gives it (l10n chatInputMessageHint
#   "Message..." / «Сообщение...», or chatInputAddCaptionHint "Add a caption..." / «Добавьте подпись...» while
#   an image is staged), at the start of the name. Lower case is not needed: the match ignores case. An ERE.
composer_needle() { l10n_re --start chatInputMessageHint chatInputAddCaptionHint; }
# purpose: The semantics name of the composer's attach button: l10n chatInputAttachFileTooltip, "Attach a file" /
#   «Прикрепить файл» (chat_input.dart ~899-909: Semantics(button: true, label = tooltip = the l10n text,
#   excludeSemantics)). An ERE, no `$` (the match runs on "name\ndescription"). media_ui asks for it WITHOUT a
#   role: the accept button, also asked with 'push button', missed in the same 05.12 run, so that role name is
#   not trustworthy for a Flutter node (the miss line of media_ui_sem_act shows the real one).
attach_needle() { l10n_re --start chatInputAttachFileTooltip; }
# purpose: The semantics name of the attach sheet's Files entry: l10n files, "Files" / «Файлы» (media_sheet.dart
#   ~103-108: Semantics(identifier) > ListTile(title)). An ERE ending in \b, not `$`: the match runs on
#   "name\ndescription", and `$` fails as soon as the node has a description.
files_needle() { l10n_re --start --end word files; }
# purpose: The semantics name of the Accept button of an invite row (chat_list_item.dart:715-729,
#   FilledButton.tonal(child: Text(l10n.accept)); a Material button is its own semantics node, its name is the
#   text) and of the invite dialog (chat_list.dart:857-860, FilledButton(child: Text(accept))): l10n accept,
#   "Accept" / «Принять». An ERE ending in \b, not `$` (the match runs on "name\ndescription"). No role is
#   asked: 'push button' was asked here and the step logged `accept: frame` in the 05.12 run.
accept_needle() { l10n_re --start --end word accept; }
# purpose: The invite dialog's room-id line, "Room ID: !x:y" / «ID комнаты: !x:y» (l10n roomSettingsRoomIdLabel, cut at its
#   {roomId} placeholder). The scenario runs the app in Russian, so a typed English literal never matched. An ERE/Python regex.
room_id_needle() { l10n_re --start roomSettingsRoomIdLabel; }
# purpose: The attach sheet's browse entry, l10n recentFilesBrowse "Browse files…" / «Обзор файлов…». An ERE.
browse_needle() { l10n_re --start recentFilesBrowse; }
# purpose: The accessible id of the chat list's search field, read from the shared tool/scenario/search_steps.json
#   (the one source of the Linux, Windows and Android harnesses). output: the id. Used only where field_locator says "id"
#   (Windows, Android); Linux ATK carries no ids, see search_field_act.
search_field_id() { python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["field_id"])' "$here/../scenario/search_steps.json"; }
# purpose: The search flows this harness runs, from the shared search_steps.json. Prints "<canonical name> <name of the step
#   in this harness>" per line.
search_flow_list() {
  python3 -c 'import json, sys
for f in json.load(open(sys.argv[1], encoding="utf-8"))["flows"]:
    if "linux" in f["platform_names"]:
        print(f["name"], f["platform_names"]["linux"])' "$here/../scenario/search_steps.json"
}
# purpose: How this harness finds the search field, "id" or "name", from field_locator.linux.by of the shared search_steps.json.
search_field_locator() { python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["field_locator"]["linux"]["by"])' "$here/../scenario/search_steps.json"; }
# purpose: The accessible NAME needle of the chat list's search field, built from the l10n key that search_steps.json names
#   (field_locator.linux.l10n_key, chatListSearchRoomsHint «Поиск комнат…» / "Search rooms…"; chat_list.dart MergeSemantics >
#   Semantics(label chatListSearchChatsSemantics) > TextField(labelText): the merged name is the semantic label first, then the
#   visible label, so the needle is not anchored). An ERE. Linux needs the name: the Flutter Linux embedder exports no Semantics id to ATK.
search_needle() { l10n_re "$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["field_locator"]["linux"]["l10n_key"])' "$here/../scenario/search_steps.json")"; }
# purpose: Act on the chat list's search field the way the shared search_steps.json says for Linux: by accessible name (the
#   Linux AT-SPI tree carries no ids), by id only if the file says "id". output: as media_sem_act (rc, sem_why).
search_field_act() {
  if [ "$(search_field_locator)" = id ]; then SEM_ID="$(search_field_id)" media_sem_act "search field"
  else media_sem_act "search field" "$(search_needle)"; fi
}
# purpose: Which accessibility applications are the portal file chooser: every one but the app itself (the
#   nested session's registry holds only the app and what it started). Override: WL_CHOOSER_APP (a Python regex
#   on the application name, case-insensitive search).
chooser_app_re() { printf '%s' "${WL_CHOOSER_APP:-^(?!barechat$)}"; }
# purpose: The chooser's buttons (GTK file chooser: Cancel / Open, mnemonics stripped from the accessible name;
#   the Russian GTK strings «Отмена» / «Открыть», «Выбрать» for a folder chooser). ERE, no `$`.
# purpose: Semantics names of the send-direction controls (l10n en / ru, ERE, matched case-insensitively at the start
#   of "name\ndescription"). emoji_needle: chat_input.dart:825 Semantics(button, label chatInputEmojiStickersTooltip);
#   sticker_entry_needle: its popup entry (chat_input.dart:889, Text chatInputStickersTooltip); sticker_import_needle:
#   sticker_manager.dart:628 tooltip importPhotosTooltip; ok_needle: BCInputDialog's hardcoded 'Ok' (dialogs.dart:37, ru
#   catalogue "Ок" too); skip_needle / replace_needle: the exact buttons (NOT "Skip All"); record_needle / stop_needle:
#   chat_input.dart:566-567 (one button, label by state); video_note_needle: l10n videoNoteAttach.
emoji_needle() { l10n_re --start chatInputEmojiStickersTooltip; }
sticker_entry_needle() { l10n_re --start --end eol chatInputStickersTooltip; }
sticker_import_needle() { l10n_re --start --cut " (" importPhotosTooltip; }
ok_needle() { l10n_re --start --end eol ok; }
skip_needle() { l10n_re --start --end eol skip; }
replace_needle() { l10n_re --start --end eol replace; }
record_needle() { l10n_re --start chatInputRecordVoiceTooltip; }
stop_needle() { l10n_re --start chatInputStopRecordingTooltip; }
video_note_needle() { l10n_re --start videoNoteAttach; }
# purpose: The tile of an imported sticker: "Sticker: <name>" / «Стикер: <name>» (sticker_manager.dart:1368 stickerLabelNamed),
#   the name without its extension, regex-escaped. input: $1 file name. output: the ERE.
sticker_tile_needle() {
  local stem="${1%.*}"
  printf '%s' "$(l10n_re --start stickerLabelNamed).*$(printf '%s' "$stem" | sed 's/[][\.*^$+?(){}|\\\/]/\\&/g')"
}
chooser_cancel_needle() { printf '%s' '^(отмена|cancel)\b'; }
chooser_open_needle() { printf '%s' '^(открыть|open|выбрать|select)\b'; }
# purpose: The portal file chooser's file list (role table), by its name in the chooser's own locale: "Файлы" under the
#   node's ru_RU session (measured in the 06.12 tree dump), "Files" under C/en; the whole name, so a file named "файлы-…" is not it. output: a regex.
chooser_files_needle() { printf '%s' '(?m)^(файлы|files)$'; }
# purpose: Focus the chat composer through the accessibility tree only (role text, composer_needle).
#   output: none; rc 0 done, else media_sem_act's rc with the reason line logged and in sem_why.
composer_focus() { media_sem_act composer "$(composer_needle)" text; }
# purpose: Save the FULL accessibility tree as text (wl_semantics.py tree: every node, showing or not, unpruned, with
#   role, states, name, description; bounds stay -1: get_extents on the Flutter app freezes its main thread) next to the step's screenshot, so a miss is decidable without the image.
#   Only logins are masked (mask_logins, as in every other log line). input: $1 the file. output: the file always
#   exists after the call (the reader's own words when the tree could not be read); rc 0.
sem_tree_save() {
  local pid raw; pid="$(cat "$STAND_WL_RUN/app.pid" 2>/dev/null)"
  raw="$(timeout "${WL_SEMANTICS_TREE_TIMEOUT:-20}" ${WL_SEMANTICS_CMD:-python3 "$here/wl_semantics.py"} tree ${pid:+--pid "$pid"} ${SEM_APP_NAME:+--app-name "$SEM_APP_NAME"} 2>&1; echo "rc=$?")"
  { printf '# depth\trole\tstates\tx,y,w,h\tname\tdescription\n'; mask_logins "${raw%rc=*}"; printf '# reader rc=%s\n' "${raw##*rc=}"; } >"$1" 2>/dev/null
  [ "${raw##*rc=}" = 124 ] && stall_dump "tree-save"
  say "wait_text: full accessibility tree saved to $1"
  return 0
}
# purpose: Wait until every pattern of a ' && ' list is in the app's accessibility tree. The tree is the ONLY source
#   of what the app shows (it does not change with the theme or the layout); a frame is still taken at every poll, as
#   the step's evidence picture, and read by nothing here.
# input: $1 frame name, $2 step, $3 patterns, $4 optional wait seconds, $5 ignored (was "bubbles": bubble OCR is gone).
# output: global text = the tree's names/descriptions of the last poll (callers grep it); rc 0 found, 1 not within
#   the wait with the tree readable; when the tree could not be read at the last poll the STEP FAILS here with
#   "accessibility tree unavailable ...": there is no frame fallback.
wait_text() {
  local t=$SECONDS lim=$(( ${4:-$sync_wait} * wait_pct / 100 )) rc
  while :; do
    shot "$1" "$2"
    sem_has "$3"; rc=$?
    text=""; [ "$rc" = 2 ] || text="$(sem_text)"
    # the matched nodes go to the log: a hit must name what it matched (a gate once passed on text outside the bubble)
    [ "$rc" = 0 ] && { say "$(mask_logins "wait_text $2: semantics${sem_hits:+ matched: $sem_hits}")"; return 0; }
    [ $((SECONDS - t)) -ge "$lim" ] && break
    sleep 3
  done
  # the full text of the last poll goes to a file BEFORE the tree is re-read (the re-read can come back stale/defunct)
  local names_f="$out/$1-names.txt"
  [ "$rc" = 2 ] || mask_logins "$text" >"$names_f" 2>/dev/null
  sem_tree_save "$out/$1-atspi.txt"
  if [ "$rc" != 2 ] && awk -F'\t' '$3 ~ /(^|,)defunct(,|$)/ {f=1} END {exit !f}' "$out/$1-atspi.txt" 2>/dev/null; then
    say "wait_text $2: re-read tree has defunct nodes; last poll names are in $names_f"
  fi
  [ "$rc" = 2 ] && fail "$2" "$sem_why"
  # the tree was read but the needles were not in it: log what WAS there, so the miss names its reason
  say "$(mask_logins "wait_text $2: semantics missed '$3' within ${lim}s; tree had $(printf '%s\n' "$text" | grep -c .) names: $(printf '%s' "$text" | tr '\n' '|' | cut -c1-300); full names in $names_f")"
  return 1
}
# the open chat: the composer's field, whose accessible name starts with its hint (composer_needle). Only the chat
# screen has it. The member count is no proof: a chat-list row without a preview shows it too («1 участник»), so
# the count made join_a take the list right after the join for an opened chat and b_to_a then looked into a chat
# that was never opened (08.12, 4 of 7 Linux runs).
chat_re="$(composer_needle)"

# purpose: Start the app in the profile with an unlocked, empty-password keyring on its own session
#   bus (the saved session lives in the keyring), and record every pid of it.
# input: $1 profile dir, $2 log file. output: none; appends pids to the global list.
# sideEffects: dbus-run-session, keyring daemon, app; app.pid = the app itself.
#   The app is started with the AT-SPI bridge on (GTK_MODULES, NO_AT_BRIDGE unset): the Flutter Linux
#   embedder then exposes its semantics tree, which wait_text reads (wl_semantics.py). The a11y bus and
#   registry are D-Bus-activated inside this session bus and die with it; nothing extra to stop.
app_start() {
  local home="$1" lg="$2" drs i d rl
  # Core log level of the app under test: logging.rs DEFAULT_LOG_FILTER (RUST_LOG from outside wins, extended, not replaced) plus the
  # SDK send-queue worker at trace, so the log tells "worker sleeping" from "worker stuck in handle_request" (only this process gets it).
  rl="${RUST_LOG:-error,matrix_sdk_crypto=warn,matrix_sdk::encryption=warn,barechat_core=info},matrix_sdk::send_queue=trace"
  # Megolm key hand-out on the sender side (vendor 0.18.0), only these targets: group-session create/share/to-device batch (+share_strategy recipients),
  # outbound-session "marked as sent", Olm claim/session set-up, the BareChat claim-retry warn in matrix_sdk::room (REQ-E2EE-030).
  rl="$rl,matrix_sdk_crypto::session_manager::group_sessions=trace,matrix_sdk_crypto::olm::group_sessions::outbound=debug,matrix_sdk_crypto::session_manager::sessions=debug,matrix_sdk::room=warn"
  # Device-list handling on the sender side (why a member has no devices after a successful /keys/query): identity manager + crypto store.
  rl="$rl,matrix_sdk_crypto::identities::manager=debug,matrix_sdk_crypto::store=debug"
  app_log_cur="$lg"   # the log of the app that is running NOW (media_net_restore hands it to the evidence)
  mkdir -p "$home"; chmod 700 "$home"
  rm -f "$STAND_WL_RUN/app.pid" "$home/.keyring.pid" "$home/.pulse.pid"
  XDG_RUNTIME_DIR="$STAND_WL_RUN/xdg" WAYLAND_DISPLAY=wayland-1 HOME="$home" \
    XDG_DATA_HOME="$home/.local/share" XDG_CONFIG_HOME="$home/.config" GDK_BACKEND=wayland GTK_MODULES=gail:atk-bridge BARECHAT_INPUT_TRACE=1 RUST_LOG="$rl" \
    setsid env -u DISPLAY -u NO_AT_BRIDGE dbus-run-session -- bash -c '
      printf "\n" | gnome-keyring-daemon --unlock --components=secrets >/dev/null
      # one pgrep, not a cat per /proc entry: on a busy host (thousands of processes) that scan took seconds
      for d in $(pgrep -x gnome-keyring-d); do
        tr "\0" "\n" <"/proc/$d/environ" 2>/dev/null | grep -qxF "DBUS_SESSION_BUS_ADDRESS=$DBUS_SESSION_BUS_ADDRESS" && echo "$d"
      done >"$3"
      # voice messages: the Linux recorder is parecord | ffmpeg and needs a PulseAudio source. A null sink on a unix
      # socket in the own XDG_RUNTIME_DIR of this session provides one (its .monitor); no TCP/native-tcp/zeroconf module,
      # nothing listens on the network. The daemons die with app_stop (their pids are in $4).
      if command -v pulseaudio >/dev/null 2>&1; then
        pulseaudio -n --daemonize=no --exit-idle-time=-1 --use-pid-file=no -L module-native-protocol-unix \
          -L "module-null-sink sink_name=wl_null" >"$3.pulse.log" 2>&1 </dev/null &
        echo $! >"$4"
        for d in 1 2 3 4 5 6 7 8 9 10; do pactl set-default-source wl_null.monitor >/dev/null 2>&1 && break; sleep 0.5; done
      elif command -v pipewire >/dev/null 2>&1 && command -v pipewire-pulse >/dev/null 2>&1 && ! pactl info >/dev/null 2>&1; then
        # hosts without the pulseaudio binary get the same private unix-socket server from the
        # pipewire stack: core + pulse compat, wireplumber for the default-source metadata
        # (parecord records the default; set-default-source is refused without it), then the
        # null sink through pactl. An app instance that finds the server already up only
        # reuses it: no second bind, no duplicate sink.
        pipewire >"$3.pipewire.log" 2>&1 </dev/null &
        echo $! >"$4"
        pipewire-pulse >"$3.pulse.log" 2>&1 </dev/null &
        echo $! >>"$4"
        if command -v wireplumber >/dev/null 2>&1; then
          wireplumber >"$3.wireplumber.log" 2>&1 </dev/null &
          echo $! >>"$4"
        fi
        for d in 1 2 3 4 5 6 7 8 9 10; do pactl info >/dev/null 2>&1 && break; sleep 0.5; done
        pactl list short sinks 2>/dev/null | grep -qw wl_null || \
          for d in 1 2 3 4 5 6 7 8 9 10; do pactl load-module module-null-sink sink_name=wl_null >/dev/null 2>&1 && break; sleep 0.5; done
        for d in 1 2 3 4 5 6 7 8 9 10; do pactl set-default-source wl_null.monitor >/dev/null 2>&1 && break; sleep 0.5; done
      fi
      echo $$ >"$1"
      exec "$2/barechat"
    ' _ "$STAND_WL_RUN/app.pid" "$WL_BUNDLE" "$home/.keyring.pid" "$home/.pulse.pid" >"$lg" 2>&1 </dev/null &
  drs=$!
  for i in $(seq 1 40); do [ -s "$STAND_WL_RUN/app.pid" ] && break; sleep 0.5; done
  app_pids="$drs $(cat "$STAND_WL_RUN/app.pid" 2>/dev/null) $(pgrep -P "$drs" -x dbus-daemon | head -1) $(grep -E '^[0-9]+$' "$home/.keyring.pid" 2>/dev/null | head -1) $(grep -E '^[0-9]+$' "$home/.pulse.pid" 2>/dev/null | tr '\n' ' ')"
  pids="$pids $app_pids"
}
# purpose: Stop the app of app_pids and drop them from the list. output: none.
app_stop() {
  teardown_pids "$app_pids" >/dev/null
  local p; for p in $app_pids; do pids="${pids/ $p/}"; done
  app_pids=""
}

# ---- leftover check before anything starts: a baseline, not a verdict ----
# A shared workstation may carry processes of other people's runs; they are recorded, never
# stopped. The end check must show no pid that the baseline did not have.
lo_cmd="${WL_LEFTOVER_CHECK:-$repo/scripts/leftover_check.py}"
lo_check() { python3 "$lo_cmd" "$1" 2>&1 | head -1; }
lo_pids() { printf '%s' "$1" | sed -n 's/^LEFTOVER: n=[0-9]* pid=\([0-9,]*\) .*/\1/p' | tr ',' ' '; }
lo_start="$(lo_check "$t0")"
base_pids="$(lo_pids "$lo_start")"
steps_row "$table" leftover_start OK "" "baseline: $lo_start"
say "leftover baseline: $lo_start"
prune_stale_devices

# ---- provenance and preconditions ----
[ -x "$WL_BUNDLE/barechat" ] || fail provenance "no executable barechat in the bundle"
if [ -n "${WL_EXPECT_BUILD:-}" ]; then
  grep -q "^commit:[[:space:]]*$WL_EXPECT_BUILD" "$WL_BUNDLE/BASE.txt" 2>/dev/null || fail provenance "BASE.txt does not carry $WL_EXPECT_BUILD"
fi
hs_up() { curl -sf --noproxy '*' --max-time 5 "$WL_HS_URL/_matrix/client/versions" >/dev/null; }
# purpose: Start the server through its start.sh. With WL_HS_TOKEN_SECRET_FILE the token secret
#   is read from that file inside a shell of the server's user (WL_HS_USER, default agent) and
#   exported to start.sh, so access tokens survive a restart; without it the server signs tokens
#   with a key that dies with the process and every session ends at the first restart.
# output: start.sh's own rc. sideEffects: server process.
hs_start() {
  if [ -n "${WL_HS_TOKEN_SECRET_FILE:-}" ]; then
    if [ "$(id -un)" = "${WL_HS_USER:-agent}" ]; then
      # already the server's user: it need not be in sudoers, so no sudo
      bash -c 'export MATRIX_HS_TOKEN_SECRET="$(cat "$1")"; exec "$2"' _ "$WL_HS_TOKEN_SECRET_FILE" "$WL_HS_DIR/start.sh"
    else
      sudo -u "${WL_HS_USER:-agent}" -H bash -c 'export MATRIX_HS_TOKEN_SECRET="$(cat "$1")"; exec "$2"' _ "$WL_HS_TOKEN_SECRET_FILE" "$WL_HS_DIR/start.sh"
    fi
  else
    "$WL_HS_DIR/start.sh"
  fi
}
# purpose: Where the server writes its request log: WL_HS_LOG when set, else the log tool/linux/tesths/start.sh redirects the
#   server's output to, $TESTHS_DATA/hs.log (start.sh recreates it at every start). Empty when neither is known; then the
#   evidence says so. The one place that resolves it: python only reads the exported WL_HS_LOG. output: the path or nothing.
hs_log_path() {
  if [ -n "${WL_HS_LOG:-}" ]; then printf '%s' "$WL_HS_LOG"
  elif [ -n "${TESTHS_DATA:-}" ]; then printf '%s/hs.log' "$TESTHS_DATA"
  fi
}
# WL_HS_LOG_EXPLICIT=1 when the caller named the log itself (then a missing file is an error, not the stand mode).
if [ -n "${WL_HS_LOG:-}" ]; then export WL_HS_LOG_EXPLICIT=1; else export WL_HS_LOG_EXPLICIT=0; fi
export WL_HS_LOG="$(hs_log_path)"
# purpose: The state of the server for a failure message: pid (WL_HS_PID_FILE, optional) alive?, port bound?
hs_state() {
  local port="${WL_HS_URL##*:}" pid="" alive=no bound=no
  port="${port%%/*}"
  [ -n "${WL_HS_PID_FILE:-}" ] && pid="$(cat "$WL_HS_PID_FILE" 2>/dev/null)"
  [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null && alive=yes
  ss -ltn "sport = :$port" 2>/dev/null | grep -q LISTEN && bound=yes
  echo "pid=${pid:-none} alive=$alive port=$port bound=$bound answers=$(hs_up && echo yes || echo no)"
}
# purpose: Wait (WL_HS_STOP_WAIT s, default 30) until the stopped server is really gone: its pid dead
#   (when WL_HS_PID_FILE is set) and its port free. No signal is sent here. rc 1 with the real state on timeout.
hs_wait_gone() {
  local t=$SECONDS pid="" port="${WL_HS_URL##*:}"
  port="${port%%/*}"
  [ -n "${WL_HS_PID_FILE:-}" ] && pid="$(cat "$WL_HS_PID_FILE" 2>/dev/null)"
  while :; do
    if { [ -z "$pid" ] || ! kill -0 "$pid" 2>/dev/null; } && ! ss -ltn "sport = :$port" 2>/dev/null | grep -q LISTEN; then return 0; fi
    [ $((SECONDS - t)) -ge "${WL_HS_STOP_WAIT:-30}" ] && { echo "old server still there after ${WL_HS_STOP_WAIT:-30}s: $(hs_state)"; return 1; }
    sleep 0.2
  done
}
# purpose: Delete room files older than 24 h from the stopped server's data/rooms (they pile up, about 50 a day,
#   and a start with hundreds of them outlasts the budget). Only when WL_HS_DIR is set and the server does not
#   answer; only the data/rooms subtree (never the accounts file, the node key or the token secret). Run as the
#   server's user like hs_start. A missing rooms dir is a no-op. Output: one line "rooms pruned: N".
hs_prune() {
  local d="${WL_HS_DIR:-}/data/rooms" n
  [ -n "${WL_HS_DIR:-}" ] && [ -d "$d" ] || return 0
  hs_up && return 0
  if [ "$(id -un)" = "${WL_HS_USER:-agent}" ]; then
    n="$(find "$d" -type f -mmin +1440 -print -delete 2>/dev/null | wc -l)"
  else
    n="$(sudo -u "${WL_HS_USER:-agent}" -H find "$d" -type f -mmin +1440 -print -delete 2>/dev/null | wc -l)"
  fi
  echo "rooms pruned: $n"
}
# purpose: Stop, wait until it is gone, start ONCE with the fixed secret, wait for the answer.
#   start.sh has its own short wait (15 s in the failing runs: it reported "no answer" while the server was
#   still coming up); when it fails the server gets WL_HS_WAIT s (default 60) more to answer. Never a second start.
# output: rc 0 when the server answers; rc 1 with the real state otherwise.
hs_restart() {
  local t src
  "$WL_HS_DIR/stop.sh" || { echo "stop.sh failed: $(hs_state)"; return 1; }
  hs_wait_gone || return 1
  hs_prune
  if hs_start; then src=0; else src=$?; fi
  t=$SECONDS
  until hs_up; do
    if [ $((SECONDS - t)) -ge "${WL_HS_WAIT:-60}" ]; then echo "no answer: start.sh rc=$src, ${WL_HS_WAIT:-60}s after it returned: $(hs_state)"; return 1; fi
    sleep 0.5
  done
}
# purpose: Start the server ONCE after a cut (net_up, media_net_restore) and wait for its answer by the hs_restart
#   rule: WL_HS_WAIT s (default 60) after start.sh returned, a nonzero rc from start.sh (its own short wait) not being
#   fatal while the server may still bind. input: $1 step. output: none; fails $1 naming start.sh's rc, the last line
#   it printed on stderr and the server state. sideEffects: server process, hs_stopped=0.
hs_start_wait() {
  local src why t
  why="$( { hs_start >>"$log"; } 2>&1 )" && src=0 || src=$?
  [ -z "$why" ] || printf '%s\n' "$why" >>"$log"
  why="${why##*$'\n'}"
  hs_stopped=0
  t=$SECONDS
  until hs_up; do
    [ $((SECONDS - t)) -ge "${WL_HS_WAIT:-60}" ] && fail "$1" "server answers after start.sh: start.sh rc=$src${why:+ ($why)}, ${WL_HS_WAIT:-60}s after it returned: $(hs_state)"
    sleep 1
  done
}
# a server left down by an earlier run is started here; it is shared, so it stays up at the end (hs_stopped stays 0)
if ! hs_up; then
  say "server down before the run: starting it"
  # start.sh may give up on its own short wait while the server is still starting; its rc is
  # reported in the failure, not fatal: the run fails only when the server is still not
  # answering 30 s after start.sh returned (slow bind under load is not a failed run).
  if hs_start >>"$log" 2>&1; then src=0; else src=$?; fi
  t=$SECONDS
  until hs_up; do [ $((SECONDS - t)) -ge 30 ] && fail server "homeserver does not answer before the run: start.sh rc=$src, $(hs_state)"; sleep 1; done
fi
if [ -n "${WL_HS_TOKEN_SECRET_FILE:-}" ]; then
  # sessions must survive the outage later, so the server runs with a fixed token secret from the start
  hs_stopped=1
  hs_restart >>"$log" 2>&1 || fail server "server restarted with the fixed token secret: $(tail -n 1 "$log")"
  hs_stopped=0
  steps_row "$table" server_secret OK "" "server restarted with a fixed token secret"
fi
# the pair already exists and is reused: nothing is registered, ever; each run makes its own room (scn-<run id>)
accounts get "$ua" >/dev/null 2>&1 || fail accounts_a "account of side A is in the accounts file (nothing is registered)"
accounts get "$ub" >/dev/null 2>&1 || fail accounts_b "account of side B is in the accounts file (nothing is registered)"

# ---- 1 start, first frame, login form ----
wl_nested_start >>"$log" 2>&1 || fail start_sway "nested sway started"
pids="$pids $(cat "$STAND_WL_RUN/sway.pid")"
app_start "$homeA" "$out/app-a1.log"
wl_wait_first_frame "$out/app-a1.log" 90 2>>"$log" || fail start_a "first frame of the app"
wait_text 01-start-a start_a "$(login_form_re)" 30 || fail start_a "login form shown after start"
step start_a "login form"

# ---- 2 sign in ----
# A typed line may lose its last key; a wrong address shows as "could not reach the server"
# in the app. That is a failure of the driving, so the whole form is typed again (3 tries).
# After sign-in the "your recovery key" dialog may cover the chat list (sync already
# succeeded, the screen just shows neither the form nor the list): dismiss it and wait
# for the list again. One fix for the whole overlay class: Close by its semantics id,
# the plain close id as fallback, Escape last.
recovery_dialog_re() { l10n_re backupYourRecoveryKeyTitle historyBackupCreatedMessage; }
dismiss_recovery_dialog() {
  sem_has "$(recovery_dialog_re)"; local rc=$?
  [ "$rc" = 2 ] && fail login_a "accessibility tree unavailable while checking the recovery-key dialog: $sem_why"
  [ "$rc" = 0 ] || return 1
  say "login_a: recovery-key dialog shown, dismissing with Close"
  shot 02-login-a-recovery login_a
  # Prefer the dialog's identified Close action; Escape is the fallback.
  local pid
  pid="$(cat "$STAND_WL_RUN/app.pid" 2>/dev/null)"
  timeout "${WL_SEMANTICS_TIMEOUT:-6}" ${WL_SEMANTICS_CMD:-python3 "$here/wl_semantics.py"} act --id dialog.recovery-close ${pid:+--pid "$pid"} >/dev/null 2>&1     || timeout "${WL_SEMANTICS_TIMEOUT:-6}" ${WL_SEMANTICS_CMD:-python3 "$here/wl_semantics.py"} act --id dialog.close ${pid:+--pid "$pid"} >/dev/null 2>&1     || wl_input key Escape
  sleep 2
  return 0
}
signed=0; lnote="chat list after sign-in"; lt=$SECONDS
for try in 1 2 3; do
  if [ "$try" -gt 1 ]; then
    # nothing is typed unless the login form is proven to be on screen: a password must never reach the chat composer
    if ! wait_text "02-login-a-retry$try" login_a "$(login_form_re)" 5; then
      # a slow first sync paints the list after the wait of the earlier attempt: that is signed in, nothing is typed
      if printf '%s' "$text" | grep -Eq "$(list_needle)"; then
        lnote="chat list after sign-in; shown after $((SECONDS - lt))s, only on the check before retry $try, nothing retyped"
        signed=1; break
      fi
      if chats_syncing "$text"; then
        # signed in, the first sync is still running (header, spinner, no rows): wait, bounded by the sync wait
        if wait_text "02-login-a-sync" login_a "$(list_needle)" "$sync_wait"; then
          lnote="chat list after sign-in; first-sync spinner for $((SECONDS - lt))s at retry $try, list shown, nothing retyped"
          signed=1; break
        fi
        fail login_a "signed in but still first-sync spinner after $((SECONDS - lt))s (header «Чаты (N)», no list rows; sync wait $((sync_wait * wait_pct / 100))s over)"
      fi
      if dismiss_recovery_dialog; then
        if wait_text "02-login-a-after-recovery" login_a "$(list_needle)" 40; then
          lnote="chat list after sign-in; recovery-key dialog dismissed at retry $try"
          signed=1; break
        fi
      fi
      fail login_a "sign-in left the login form but the chat list is not shown: neither the login form nor the chat list is on screen at retry $try, seen: $(printf '%s' "$text" | tr '\n' ' ' | cut -c1-120)"
    fi
    wl_input key shift+Tab; wl_input key shift+Tab
  fi
  wl_input key ctrl+a; printf '%s' "$WL_HS_URL" | wl_input type; sleep 0.5
  wl_input key Tab; wl_input key ctrl+a; printf '%s' "bc_lin_$ua" | wl_input type; sleep 0.5
  wl_input key Tab; wl_input key ctrl+a; pw_of "$ua" | tr -d '\n' | wl_input type; sleep 0.5
  wl_input key Return
  say "login attempt $try"
  if wait_text 02-login-a login_a "$(list_needle)" 40; then signed=1; break; fi
  if dismiss_recovery_dialog; then
    if wait_text "02-login-a-after-recovery" login_a "$(list_needle)" 40; then
      lnote="chat list after sign-in; recovery-key dialog dismissed"
      signed=1; break
    fi
  fi
done
[ "$signed" = 1 ] || fail login_a "chat list shown after sign-in"
step login_a "$lnote"

# ---- 3 B creates the room and invites A; A sees and joins it ----
pw_of "$ub" | tr -d '\n' | peer login "bc_lin_$ub" "$tokB" >>"$log" 2>&1 || fail b_login "side B signed in over the API"
# A's own pending invites of earlier scn-/lite- rooms are declined first, so that only this run's invite is listed
pw_of "$ua" | tr -d '\n' | peer login "bc_lin_$ua" "$tokA" >>"$log" 2>&1 || fail a_cleanup "side A signed in over the API"
dec="$(peer decline-old "$tokA" "$room")" || fail a_cleanup "leftover invites of A declined: $dec"
say "leftover invites: $dec"
rid="$(peer create "$tokB" "$room" "$mxid_a" ${WL_GATES:+enc})" || fail b_room "side B created the room"
case "$rid" in '!'*) ;; *) fail b_room "room id returned: $rid" ;; esac
enc="$(peer enc "$tokB" "$rid")"
say "room encryption: $enc"
# A's account keeps the rooms of every earlier run, so this run's row is not reliably in the first
# viewport: the room search field is narrowed to the run's own room name first (the field sits in
# the app bar). The app may still hold an earlier
# run's invites until its next sync; the filter hides them.
shot 03-search-a invite_a
# the field is found by its accessible name (search_field_act; Linux ATK has no ids); a miss fails the step with the reason
search_field_act || fail invite_a "room search field: $sem_why"
sleep 1
wl_input key ctrl+a; printf '%s' "$room" | wl_input type; sleep 2
# Only this run's own room name proves the invite: the generic banner also matches an invite
# left over from an earlier run.
wait_text 03-invite-a invite_a "$room_re" || {
  case "$text" in *lite-*) fail invite_a "invite to $room not listed on A; saw foreign invites only" ;; esac
  printf '%s' "$text" | grep -Eq "$(l10n_re chatListInvitesAttentionHint)" && fail invite_a "invite to $room not listed on A; saw foreign invites only"
  fail invite_a "invite to $room not listed on A"
}
step invite_a "invite row of $room; room state: $enc; leftover invites of A: $dec"

# ---- 4 A accepts the invite and opens the room ----
# The Accept button sits under the room's name in the row and is pressed through the accessibility tree.
# The proof that it worked is on the server: A is among the room's joined members.
# The row's name shows in the tree before its Accept node (the row is rebuilt after the search filter); the one-shot
# act raced that (1 of 32 runs on 06.12). So wait, bounded in real seconds, for the node; a miss falls through to the act.
acc_t=$SECONDS
while :; do
  sem_has "$(accept_needle)"; acc_rc=$?
  [ "$acc_rc" = 1 ] || break
  [ $((SECONDS - acc_t)) -ge 15 ] && break
  sleep 1
done
[ "$acc_rc" = 2 ] && fail join_a "$sem_why"
[ $((SECONDS - acc_t)) -ge 1 ] && say "join_a: the Accept node of the invite row: waited $((SECONDS - acc_t))s for it"
media_sem_act accept "$(accept_needle)" || fail join_a "Accept button of the invite row: $sem_why"
jr="$(peer joined "$tokB" "$rid" "$mxid_a" 30)" || fail join_a "A among the joined members of the room: $jr"
# Opening the room is the oracle that the join reached the app: a chat screen has the composer.
# Observed on this build in most runs: the list keeps the invite row after the app's own Accept
# (the server has A joined and sends the join in sync); tapping the stale row opens the invite
# dialog, not the chat. Then Accept is pressed in that dialog and the room is tapped again.
# How many dialog Accepts were needed goes into the evidence, so the defect stays in the table.
# What is on screen is read from the accessibility tree only (sem_has): "chat opened" = chat_re (the composer's
# field name, in the tree; not the member count, which the list row shows too), "invite dialog up" = its "Room ID: !..." line (chat_list.dart:822,
# a localised Text (l10n roomSettingsRoomIdLabel), so its semantics label is that text, in the app's locale). A tree that cannot be read fails the step.
dlg=0; opened=0
for i in 1 2 3 4; do
  shot 04-list-a join_a
  # the chat may have opened after an earlier tap, later than the wait: do not look for a list row then
  sem_has "$chat_re"; src=$?
  [ "$src" = 2 ] && fail join_a "$sem_why"
  if [ "$src" = 0 ]; then opened=1; break; fi
  # the row's name is the room's name (chat_list_item.dart:211-215, Semantics(button, label: displayName, onTap)).
  # A miss is retried (the row may not be listed yet); the reason of the last miss is in the failure of open_a.
  media_sem_act "room row" "$room" || { sleep 5; continue; }
  sleep 3
  shot 05-chat-a open_a
  sem_has "$chat_re"; src=$?
  [ "$src" = 2 ] && fail open_a "$sem_why"
  if [ "$src" = 0 ]; then opened=1; break; fi
  sem_has "$(room_id_needle)"; src=$?
  [ "$src" = 2 ] && fail open_a "$sem_why"
  if [ "$src" = 0 ]; then
    # the dialog's Accept is pressed through the accessibility tree only (accept_needle)
    media_sem_act "dialog accept" "$(accept_needle)" || fail join_a "Accept of the invite dialog: $sem_why"
    dlg=$((dlg + 1)); sleep 6
  fi
done
[ "$opened" = 1 ] || fail open_a "chat screen (composer) shown after tapping the room (invite dialogs accepted: $dlg)${sem_why:+; last semantics miss: $sem_why}"
step join_a "A joined on the server ($jr); room opened into a chat; invite-dialog Accepts needed: $dlg"
# the app must say what the server says about encryption: this room is plain
# The tree is asked, not the frame: the notice «Эта комната не защищена сквозным шифрованием» / "This room is not
# end-to-end encrypted" is a Text node of the chat (chat_view.dart:7193 and :7222, l10n chatViewUnencryptedBannerText,
# intl_ru.arb:1155, intl_en.arb:1736), shown while the room is confirmed unencrypted. A plain room must show it
# (waited for: it follows the join), an encrypted one must not. A tree that cannot be read fails the step with the
# reason (wait_text / sem_has), a miss fails it with the needle.
banner_re="$(l10n_re chatViewUnencryptedBannerText)"
sleep 1
case "$enc" in
  plain) wait_text 06-chat-room-state room_state "$banner_re" 20 || fail room_state "the accessibility tree has no «room is not end-to-end encrypted» notice (/$banner_re/) although the server says the room is plain" ;;
  encrypted*) [ "${WL_GATES:-0}" = 1 ] || fail room_state "room expected plain, server says: $enc"
    shot 06-chat-room-state room_state
    sem_has "$banner_re"; src=$?
    [ "$src" = 2 ] && fail room_state "$sem_why"
    [ "$src" = 0 ] && fail room_state "server says $enc but the accessibility tree has the notice that the room is not encrypted" ;;
  *) fail room_state "room expected plain, server says: $enc" ;;
esac
step room_state "server ($enc) and the app's accessibility tree agree on the room's encryption"
# ---- media (on unless WL_MEDIA=0): B sends each kind through the peer console, A's chat shows it ----
# Needle = file name (caption for kinds whose bubble shows no name). The send direction is the next block;
# not covered here: the receiver-side sha256 in A's app.
# purpose: The fixture kinds of the media_<dir>_<kind> steps this lane runs, in order, one line, from the single media list
#   shared by the three stand harnesses (tool/scenario/media_steps.json, read by wl_media.py). input: $1 recv or send.
media_kinds() { python3 "$here/wl_media.py" kinds "$1"; }

# purpose: B sends each media kind through the peer console, A's open chat shows it (steps media_recv_<kind>).
# input: none (globals media_on, ub, rid, out, run, log, here). A no-op when media_on != 1.
media_recv_steps() {
  if [ "$media_on" = 1 ]; then
    for mk in $(media_kinds recv); do
      mres="$(pw_of "$ub" | tr -d '\n' | python3 "$here/wl_media.py" send "$mk" "bc_lin_$ub" "$rid" "$out/media" "$run" 2>>"$log")" \
        || fail "media_recv_$mk" "side B sent the $mk through the peer console: ${mres#FAIL }"
      wait_text "15-media-$mk" "media_recv_$mk" "${mres#OK }" 60 bubbles || fail "media_recv_$mk" "A's chat shows the $mk (${mres#OK })"
      step "media_recv_$mk" "B sent the $mk; A's chat shows ${mres#OK }"
    done
  fi
}

# ---- media, send direction (on unless WL_MEDIA=0): A's app attaches a fixture through the portal file chooser ----
# purpose: Helpers of media_ui submit/send (semantics only, no frame). The staged-attachment proof is the app's own
#   "Remove attachment" control (BCPendingAttachmentBar / BCPendingFilesBar, chat_input.dart: the IconButton tooltip, a
#   node name) or the staged file's name; it is in the tree while a file waits above the composer, gone after send.
media_staged_needle() { l10n_re composerRemoveAttachmentTooltip; }
# purpose: Put a path into the chooser's location entry (the caller has already pressed Ctrl+L, and Ctrl+A when the entry
#   may hold text). First through the AT-SPI EditableText interface (wl_semantics.py settext: the text is set whole and read
#   back, no key is typed; the GTK entry's autocompletion ate the leading "/var" of a typed path, 06.12 media_send_file);
#   only when settext fails (rc != 0, reason said) the path is typed through the virtual keyboard as before.
#   input: $1 path. output: none; rc 0.
media_location_set() {
  local pid r rc; pid="$(cat "$STAND_WL_RUN/app.pid" 2>/dev/null)"
  r="$(timeout "${WL_SEMANTICS_TIMEOUT:-6}" ${WL_SEMANTICS_CMD:-python3 "$here/wl_semantics.py"} settext --regex --role text ${pid:+--pid "$pid"} --app-name "$(chooser_app_re)" '^' --text "$1" 2>&1)"; rc=$?
  [ "$rc" = 0 ] && return 0
  r="${r//$'\n'/ }"
  say "submit: settext failed (rc $rc: ${r:-no output}); typing the path"
  printf '%s' "$1" | wl_input type; sleep 1
  return 0
}
# purpose: After the path went into the chooser's location entry and before Open: read the entry's text from the
#   chooser's tree; when it is readable and is not exactly the path (a lost leading "/" still contains the base name), set it
#   again (Ctrl+L, Ctrl+A, media_location_set) and read again: at most 3 sets, stopping as soon as the entry reads right.
#   Still wrong after the third set: said, and the run goes on (the staged check after Open decides). An unreadable entry
#   is not a verdict (the checks after Open decide). input: $1 path. rc 0 always.
media_location_check() {
  local pid got n=0; pid="$(cat "$STAND_WL_RUN/app.pid" 2>/dev/null)"
  while :; do
    # --role text: the entry itself. Without it the first node with a Text interface answered, the chooser window
    #   (name "flutter picker"), and a correct path was typed over a second time (05.12, Linux media_send_file).
    got="$(timeout "${WL_SEMANTICS_TIMEOUT:-6}" ${WL_SEMANTICS_CMD:-python3 "$here/wl_semantics.py"} field --regex --role text ${pid:+--pid "$pid"} --app-name "$(chooser_app_re)" '^' 2>/dev/null)" || { say "submit: location entry unreadable"; return 0; }
    got="${got#"${got%%[![:space:]]*}"}"; got="${got%"${got##*[![:space:]]}"}" # surrounding whitespace is not part of the path
    [ "$got" = "$1" ] && { say "submit: location entry holds the path"; return 0; }
    if [ "$n" -ge 3 ]; then
      say "submit: location entry holds [${got:-nothing}] not the path $1 after $n attempts to set it; going on"
      return 0
    fi
    n=$((n + 1))
    say "submit: location entry holds [${got:-nothing}] not the path $1; setting the path again ($n of 3)"
    wl_input key ctrl+l; sleep 1; wl_input key ctrl+a; media_location_set "$1"; sleep 1
  done
}
# purpose: Confirm the path typed into the chooser's location entry by the chooser's own Open button (AT-SPI Action
#   "click" on the push button, chooser_open_needle), not by a Return key. 05.12: a Return sent through the virtual
#   keyboard left the dialog open with an empty location entry and the Home folder selected, while the same entry
#   confirmed through the Open action closed the dialog (and, for a folder, navigated into it) every time. Only when the
#   tree has no such button (a locale whose Open label is not in chooser_open_needle) Return is the fallback.
#   input: $1 the verb's name for the log line. output: none; rc 0.
chooser_confirm() {
  SEM_APP_NAME="$(chooser_app_re)" media_sem_act "dialog Open" "$(chooser_open_needle)" "push button" && return 0
  say "$1: no Open button action ($sem_why); pressing Return"
  wl_input key Return
  return 0
}
# purpose: After the path was confirmed: wait (bounded, 10 polls 2 s apart) until the app shows the staged file. The
#   staged file decides: the chooser's registry node may linger after its dialog is closed (the D-Bus-activated
#   portal idles out on its own; the stale node carries no frame), and a staged file proves the dialog accepted the
#   path. A chooser still in the registry is named only when the file is not staged. On a miss print which of the
#   two is missing, save the whole registry tree to $out/17-submit-atspi.txt and return 1. input: $1 file name.
media_stage_wait() {
  local i up staged staged_why name_re re
  name_re="$(printf '%s' "$1" | sed 's#[].[\\^$*+?(){}|/]#\\&#g')"
  re="$(media_staged_needle)|$name_re"
  for i in 1 2 3 4 5 6 7 8 9 10; do
    SEM_APP_NAME= sem_has "$re"; staged=$?; staged_why="${sem_why:-}"   # the chooser read below overwrites sem_why
    [ "$staged" = 0 ] && return 0
    SEM_APP_NAME="$(chooser_app_re)" SEM_ROLE="file chooser" sem_has '^'; up=$?
    sleep 2
  done
  SEM_APP_NAME='.' sem_tree_save "$out/17-submit-atspi.txt"
  [ "$up" = 0 ] && printf 'the file dialog is still open after the path and Return; '
  case "$staged" in
    1) printf 'the staged file %s is not shown above the composer (no Remove attachment control, no node named like it); ' "$1" ;;
    2) printf 'the app tree could not be read to find the staged file (%s); ' "$staged_why" ;;
  esac
  printf 'tree dump: %s\n' "$out/17-submit-atspi.txt"
  return 1
}
# purpose: After send's Return: the staged attachment must have left the composer (no Remove attachment control within
#   10 polls 2 s apart). On a miss print the reason, save the app tree to $out/18-send-atspi.txt, return 1.
media_sent_check() {
  local i rc
  for i in 1 2 3 4 5 6 7 8 9 10; do
    SEM_APP_NAME= sem_has "$(media_staged_needle)"; rc=$?
    [ "$rc" = 1 ] && return 0
    sleep 2
  done
  SEM_APP_NAME= sem_tree_save "$out/18-send-atspi.txt"
  if [ "$rc" = 2 ]; then printf 'after Return in the composer the app tree could not be read (%s); ' "$sem_why"
  else printf 'the staged attachment is still above the composer after Return (the send did not go through, or Return went to another window); '; fi
  printf 'tree dump: %s\n' "$out/18-send-atspi.txt"
  return 1
}
# purpose: UI driver for wl_media.py app-send (run as `bash -c 'media_ui "$@"'`, functions exported below).
#   verbs: attach (composer attach button) | files (sheet entry "Файлы"/"Files", files_needle) | browse
#   ("Browse files…", recent_files_picker.dart:110-113 TextButton.icon label, of the recent files sheet the
#   Files entry opens; it opens the chooser): all three by semantics only, a miss logs the reason line and
#   returns its rc | dialog (rc 0 when the chooser, the xdg-desktop-portal GTK file chooser, is in the
#   accessibility tree with both its Cancel and its Open button; read with wl_semantics.py --app-name
#   chooser_app_re: the chooser is another PROCESS, but it is D-Bus-activated on the app's own session bus
#   (app_start runs the app under dbus-run-session, the portal is started on that bus on demand) and so
#   registers on the same AT-SPI registry as an application of its own; wl_semantics.py attaches by the
#   app's pid only without --app-name. No frame, no OCR. Unproven live: the chooser's accessible application
#   name and button names; a miss makes wl_media.py say "file dialog never appeared" and the reason line is
#   in the log) | submit PATH (Ctrl+L, the full
#   path, Return; with a file name as $3 it then waits until the chooser is gone AND the file is staged above the
#   composer, else says which is missing) | send (focus the composer, Return, then the staged attachment must be gone).
media_ui() {
  local rc t0
  case "$1" in
    attach) media_sem_act attach "$(attach_needle)" || return 1
      sleep 1.5 ;;
    files) media_sem_act "files entry" "$(files_needle)" || return 1 ;;
    browse) media_sem_act browse "$(browse_needle)" || return 1
      sleep 1.5 ;;
    send) composer_focus || { printf '%s\n' "$sem_why"; return 1; }
      sleep 0.5; wl_input key Return; sleep 2
      media_sent_check || return 1 ;;
    dialog) SEM_APP_NAME="$(chooser_app_re)" sem_has "$(chooser_cancel_needle) && $(chooser_open_needle)"
      rc=$?
      # the buttons' names depend on the portal version/locale (Open, Select, Choose): the chooser's own showing
      # window (role "file chooser", every GTK file chooser has one) is the language-free second proof
      [ "$rc" = 1 ] && { SEM_APP_NAME="$(chooser_app_re)" SEM_ROLE="file chooser" sem_has '^'; rc=$?; }
      if [ "$rc" = 2 ]; then say "dialog: $sem_why"; printf '%s\n' "$sem_why"
      elif [ "$rc" = 1 ]; then printf '%s\n' "the tree was read: no Cancel/Open buttons and no showing file chooser window in an application matching /$(chooser_app_re)/"; fi
      return "$rc" ;;
    dialog-diag) # once, after the wait gave up: the whole registry (every application) as a tree file in the evidence dir
      SEM_APP_NAME='.' sem_tree_save "$out/16-dialog-atspi.txt"
      # the compositor's window tree (is the chooser a toplevel, is it focused) and the portal processes' accessibility env
      # (an allowlist only, never the whole environ); written only here, never on a poll of the dialog verb
      SWAYSOCK="$(ls "$STAND_WL_RUN"/xdg/sway-ipc.*.sock 2>/dev/null | head -1)" timeout 10 swaymsg -t get_tree >"$out/16-dialog-sway.txt" 2>&1
      { local pp pc
        for pp in "${WL_PROC_ROOT:-/proc}"/[0-9]*; do
          pc="$(cat "$pp/comm" 2>/dev/null)"
          case "$pc" in *desktop-portal*) printf '== %s %s\n' "${pp##*/}" "$pc"
            tr '\0' '\n' <"$pp/environ" 2>/dev/null | grep -E '^(GTK_MODULES|WAYLAND_DISPLAY|GDK_BACKEND|DISPLAY|NO_AT_BRIDGE|DBUS_SESSION_BUS_ADDRESS)=' ;;
          esac
        done; } >"$out/16-dialog-portal.txt" 2>&1
      printf 'tree dump: %s (%s lines)\n' "$out/16-dialog-atspi.txt" "$(grep -c . "$out/16-dialog-atspi.txt" 2>/dev/null)" ;;
    submit) # $2 path, $3 optional file name: with it the step is VERIFIED by the tree (chooser gone AND file staged).
      # The location entry is read back for every path, the sticker flow (no $3) included: 07.12 Linux
      # media_send_sticker typed "/ar/tmp/..." for "/var/tmp/...", nothing set it again and the chooser said
      # "no such file or directory".
      wl_input key ctrl+l; sleep 1; media_location_set "$2"; sleep 1
      media_location_check "$2"
      chooser_confirm submit; sleep 3
      [ -n "${3:-}" ] && { media_stage_wait "$3" || return 1; }
      return 0 ;;
    submit-multi) # $2 folder, $3 n, $4 optional first file name: navigate the chooser into the folder, select every row of
      # its Files table (AT-SPI Table interface, wl_semantics.py selectall: the GTK list refuses Selection.select_all), check
      # the count, press Open; with $4 the step is VERIFIED like submit (media_stage_wait: the files are staged above the
      # composer). Without it an Open that staged nothing let send pass on an empty composer and the miss surfaced only as
      # "no event within 60s" (07.12 media_send_images_multi).
      local want="$3" got=""
      wl_input key ctrl+l; sleep 1; media_location_set "$2"; sleep 1; chooser_confirm submit-multi; sleep 3
      for t0 in 1 2 3 4 5 6; do
        got="$(SEM_APP_NAME="$(chooser_app_re)" sem_select_all "$(chooser_files_needle)" table)"
        [ "$got" = "SELECTED $want" ] && break
        sleep 2
      done
      # a miss saves the chooser's whole tree (roles, interfaces, names), so the next fix reads what the dialog exposes
      [ "$got" = "SELECTED $want" ] || { SEM_APP_NAME="$(chooser_app_re)" sem_tree_save "$out/16-multi-atspi.txt"
        printf 'chooser table: %s (wanted SELECTED %s) in %s; tree dump: %s\n' "${got:-no output}" "$want" "$2" "$out/16-multi-atspi.txt"; return 1; }
      SEM_APP_NAME="$(chooser_app_re)" media_sem_act open "$(chooser_open_needle)" "push button" || { printf '%s\n' "$sem_why"; return 1; }
      sleep 3
      [ -n "${4:-}" ] && { media_stage_wait "$4" || return 1; }
      return 0 ;;
    sticker-menu) media_sem_act "emoji and stickers" "$(emoji_needle)" || { printf '%s\n' "$sem_why"; return 1; }
      sleep 1.5
      media_sem_act "stickers entry" "$(sticker_entry_needle)" || { printf '%s\n' "$sem_why"; return 1; }
      sleep 2 ;;
    sticker-import) media_sem_act "make stickers from photos" "$(sticker_import_needle)" || { sem_tree_save "$out/16-sticker-atspi.txt"
        printf '%s; sheet tree dump: %s\n' "$sem_why" "$out/16-sticker-atspi.txt"; return 1; }
      sleep 1.5 ;;
    sticker-name-ok) media_sem_act "pack name Ok" "$(ok_needle)" "push button" || { printf '%s\n' "$sem_why"; return 1; }
      sleep 1.5 ;;
    sticker-skip) media_sem_act "removal Skip" "$(skip_needle)" "push button" || { printf '%s\n' "$sem_why"; return 1; }
      sleep 1.5 ;;
    sticker-replace) media_sem_act "duplicate Replace" "$(replace_needle)" "push button" || { printf '%s\n' "$sem_why"; return 1; }
      sleep 1.5 ;;
    sticker-tile) sem_has "$(sticker_tile_needle "$2")"; rc=$?
      [ "$rc" = 0 ] || printf 'no tile matching /%s/ in the app tree (rc %s)%s\n' "$(sticker_tile_needle "$2")" "$rc" "${sem_why:+: $sem_why}"
      return "$rc" ;;
    sticker-send) # the tile's tap sends the sticker and closes the sheet (sticker_manager.dart _accessibleStickerTile onTap)
      media_sem_act "send sticker" "$(sticker_tile_needle "$2")" || { printf '%s\n' "$sem_why"; return 1; }
      sleep 2 ;;
    voice-source) # the Linux recorder (record_linux) is parecord piped into ffmpeg: both binaries and one source on the app's pulse
      local m
      for m in parecord ffmpeg pactl; do command -v "$m" >/dev/null 2>&1 || { printf 'no %s on PATH (the recorder needs parecord and ffmpeg)\n' "$m"; return 1; }; done
      XDG_RUNTIME_DIR="$STAND_WL_RUN/xdg" pactl list short sources 2>&1 | awk -F'\t' '$1 ~ /^[0-9]+$/ {f=1} END {exit !f}' \
        || { printf 'the app session has no PulseAudio source (pactl saw no source row; app_start starts a null sink on a unix socket)\n'; return 1; } ;;
    voice-start) media_sem_act "record" "$(record_needle)" || { printf '%s\n' "$sem_why"; return 1; }
      for t0 in 1 2 3 4 5 6 7 8; do
        sem_has "$(stop_needle)" && return 0
        sleep 1
      done
      printf 'no Stop recording button after pressing record\n'; return 1 ;;
    voice-stop) media_sem_act "stop recording" "$(stop_needle)" || { printf '%s\n' "$sem_why"; return 1; }
      sleep 2 ;;
    video-note-absent) # attach sheet open: its Files entry is there (the sheet is read) and no Video message tile
      sem_has "$(files_needle)"; rc=$?
      [ "$rc" = 0 ] || { printf 'attach sheet not readable: no Files entry (rc %s)%s\n' "$rc" "${sem_why:+: $sem_why}"; return 1; }
      sem_has "$(video_note_needle)"; rc=$?
      [ "$rc" = 1 ] || { printf 'a Video message tile exists (rc %s)\n' "$rc"; return 1; } ;;
    close-sheet) wl_input key Escape; sleep 1 ;;
    bubble) sem_has "$2"; rc=$?
      [ "$rc" = 0 ] || printf 'no node matching /%s/ in the app tree (rc %s)%s\n' "$2" "$rc" "${sem_why:+: $sem_why}"
      return "$rc" ;;
    bubble-gone) sem_has "$2"; rc=$?   # rc 0 only when the tree was read and the name is not in it; rc 2: tree not read
      [ "$rc" = 1 ] && return 0
      [ "$rc" = 2 ] && { printf '%s\n' "$sem_why"; return 2; }
      printf 'node matching /%s/ is still in the tree\n' "$2"
      return 1 ;;
    has-cancel-control) sem_has "$(cancel_needle)"; rc=$?
      [ "$rc" = 0 ] || printf 'no cancel-upload control in the tree (rc %s)%s\n' "$rc" "${sem_why:+: $sem_why}"
      return "$rc" ;;
    cancel-control) media_sem_act "cancel upload" "$(cancel_needle)" || { printf '%s\n' "$sem_why"; return 1; } ;;
    not-failed) sem_has "$(notsent_needle)"; rc=$?   # rc 2: the tree was not read, so nothing is known
      [ "$rc" = 1 ] && return 0
      [ "$rc" = 2 ] && { printf '%s\n' "$sem_why"; return 2; }
      printf 'the tree shows the not-sent state\n'
      return 1 ;;
    *) return 2 ;;
  esac
}
# purpose: Semantics names for the offline-send / cancel-upload steps (l10n en / ru, ERE, case-insensitive, at the start
#   of "name\ndescription"). cancel_needle: message_bubble.dart anchor CANCEL_UPLOAD_CONTROL, withSemanticsId(cancelUpload)
#   over Icon(semanticLabel chatViewCancelUpload) "Cancel upload" / «Отменить отправку»; waiting_needle: the queued
#   status Text chatViewWaitingToSend "Waiting to send…" / «Ожидает отправки…»; notsent_needle: the permanent failure
#   status chatViewNotSentTapToRetry "Not sent — tap to retry" / «Не отправлено — нажмите…».
cancel_needle() { l10n_re --start chatViewCancelUpload; }
waiting_needle() { l10n_re chatViewWaitingToSend; }
notsent_needle() { l10n_re --cut " —" chatViewNotSentTapToRetry; }
# purpose: What A's app showed when a send step missed (06.12/07.12 media_send_images_multi: the files were selected and
#   Open pressed, yet no event came, and the row's only frame was the previous step's): one frame 16-media-send-<kind>-fail.png
#   as the row's evidence picture (read by nothing) and the app's accessibility tree 16-media-send-<kind>-tree.txt, so the
#   next fix reads whether the attachment was staged, a dialog waited, or the composer was empty. input: $1 kind.
#   output: last_frame set when a frame was taken; never fails the step itself (fail follows with the real reason).
media_send_fail_evidence() {
  wl_frame "$out/16-media-send-$1-fail.png" 2>>"$log" && [ -s "$out/16-media-send-$1-fail.png" ] && last_frame="$out/16-media-send-$1-fail.png"
  sem_tree_save "$out/16-media-send-$1-tree.txt" >/dev/null 2>&1 || true
}
# purpose: export -f the given functions AND every shell function their bodies call, transitively, so a child
#   `bash -c media_ui` never meets "command not found" for a helper added later. The list was kept by hand and missed
#   twice: stall_dump (06.12 media_send_archive) and chooser_files_needle (09.12 media_send_images_multi). The bodies
#   are bash's own parsed definitions (declare -f), not the source text.
# input: $@ root function names (an undefined name is skipped). output: none; the functions are exported.
export_fn_closure() {
  local -A defined=() seen=(); local -a todo=("$@"); local f w
  for f in $(declare -F | awk '{print $3}'); do defined[$f]=1; done
  while [ "${#todo[@]}" -gt 0 ]; do
    f="${todo[${#todo[@]}-1]}"; unset "todo[${#todo[@]}-1]"
    [ -n "${defined[$f]:-}" ] && [ -z "${seen[$f]:-}" ] || continue
    seen[$f]=1
    for w in $(declare -f "$f" | tr -c 'A-Za-z0-9_' ' '); do
      [ -n "${defined[$w]:-}" ] && [ -z "${seen[$w]:-}" ] && todo+=("$w")
    done
  done
  [ "${#seen[@]}" -gt 0 ] && export -f "${!seen[@]}"
  return 0
}
# purpose: A's app attaches each fixture through the portal file chooser; wl_media.py app-send checks B fetched it (steps media_send_<kind>).
# input: none (globals media_on, ua, ub, rid, out, run, log, here). A no-op when media_on != 1.
media_send_steps() {
  export out STAND_WL_RUN STAND_IO here log WL_SEMANTICS_CMD WL_SEMANTICS_TIMEOUT
  export_fn_closure l10n_re browse_needle stall_dump wl_on wl_input media_ui chooser_confirm media_staged_needle media_location_set media_location_check media_stage_wait media_sent_check say mask_logins sem_tree_save sem_has sem_act composer_focus composer_needle attach_needle files_needle media_sem_act chooser_app_re chooser_cancel_needle chooser_open_needle emoji_needle sticker_entry_needle sticker_import_needle ok_needle skip_needle replace_needle record_needle stop_needle video_note_needle sticker_tile_needle sem_select_all cancel_needle waiting_needle notsent_needle
  if [ "$media_on" = 1 ]; then
    export WL_MEDIA_UI_CMD="bash -c 'media_ui \"\$@\"' media_ui"
    for mk in $(media_kinds send); do
      mres="$(pw_of "$ub" | tr -d '\n' | python3 "$here/wl_media.py" app-send "$mk" "bc_lin_$ua" "bc_lin_$ub" "$rid" "$out/media" "$run" 2>>"$log")" \
        || { media_send_fail_evidence "$mk"; fail "media_send_$mk" "A sent the $mk through the file dialog: ${mres#FAIL }"; }
      sleep 2; shot "16-media-send-$mk" "media_send_$mk"
      # only the file kinds show the name in the bubble; an image/video bubble is a preview, its proof is the sha256
      case "$mk" in
        file) wait_text "16-media-send-$mk" "media_send_$mk" "wl-doc-$run" 30 || fail "media_send_$mk" "A's chat shows the file name wl-doc-$run" ;;
        nonlatin) wait_text "16-media-send-$mk" "media_send_$mk" "отч[её]т" 30 || fail "media_send_$mk" "A's chat shows the file name отчёт-тест" ;;
        archive) wait_text "16-media-send-$mk" "media_send_$mk" "wl-arch-$run" 30 || fail "media_send_$mk" "A's chat shows the archive name wl-arch-$run" ;;
      esac
      step "media_send_$mk" "A sent the $mk through the file dialog; B fetched it: ${mres#OK }"
    done
  fi
}

# ---- media, one large file from the app (media_on=1, after media_send_steps) ----
# Seconds the peer and the bubble wait for the large file: 3 s per MiB of the biggest file (100 MiB + 1 byte), the bytes
# cross the stand twice (app upload, peer download); same figure as wl_media.py LARGE_WAIT_S and Android's. Env override only.
LARGE_WAIT_S="${WL_LARGE_WAIT_S:-300}"
# purpose: step media_send_file_large: A sends wl-large-<run>.bin (pseudo-random, up to the server's m.upload.size) through the
#   chooser; A's chat shows its name; B fetches it and the sha256 equals the fixture's (wl_media.py large-send; it deletes
#   the fixture pass or fail). input: none (globals media_on, ua, ub, tokB, rid, out, run, log, here, LARGE_WAIT_S; the
#   functions media_send_steps exports). On by default like Android's SCENARIO_MEDIA_LARGE (it moves 200 MiB through the
#   stand): a no-op, with no peer call, if media_on is not 1 or WL_MEDIA_LARGE is exactly 0 (spare_node.sh RUN_SWITCHES carries it).
media_send_large_steps() {
  [ "$media_on" = 1 ] && [ "${WL_MEDIA_LARGE:-1}" != 0 ] || return 0
  local lim lres
  if lim="$(peer uploadlimit "$tokB" 2>>"$log")"; then :; else say "media_send_file_large: server upload limit unknown ($lim), using the default size"; fi
  case "$lim" in ''|*[!0-9]*) lim="" ;; esac   # "none" / error text -> no limit stated
  lres="$(pw_of "$ub" | tr -d '\n' | WL_UPLOAD_LIMIT="$lim" WL_LARGE_WAIT_S="$LARGE_WAIT_S" python3 "$here/wl_media.py" large-send "bc_lin_$ua" "bc_lin_$ub" "$rid" "$out/media" "$run" 2>>"$log")" \
    || fail media_send_file_large "A sent the large file through the file dialog: ${lres#FAIL }"
  sleep 2; shot 16-media-send-large media_send_file_large
  wait_text 16-media-send-large media_send_file_large "wl-large-$run" "$LARGE_WAIT_S" || fail media_send_file_large "A's chat shows the file name wl-large-$run"
  step media_send_file_large "A sent the large file through the file dialog; B fetched it: ${lres#OK }"
}

# ---- media, offline send and cancelled upload (media_on=1, after media_send_steps) ----
# purpose: take the server away from the app the way net_down does (stop.sh), wait until the app shows its no-network
#   state. input: $1 step name. sideEffects: hs_stopped=1 until media_net_restore; the global teardown restarts it on a failure.
media_net_cut() {
  hs_stopped=1
  "$WL_HS_DIR/stop.sh" >>"$log" 2>&1 || fail "$1" "server stopped by stop.sh"
  hs_up && fail "$1" "server no longer answers after stop.sh"
  # gone for real (pid dead, port free) before the app is watched: the later start.sh refuses a live old process
  local gone t
  gone="$(hs_wait_gone)" || fail "$1" "server process gone after stop.sh: $gone"
  t=$SECONDS
  while :; do
    sem_has "$offline_re"; src=$?
    [ "$src" = 2 ] && fail "$1" "$sem_why"
    [ "$src" = 0 ] && break
    [ $((SECONDS - t)) -ge "$net_wait" ] && fail "$1" "app shows a no-network state after the server was stopped (regex: $offline_re)"
    sleep 4
  done
}
# purpose: start the server again and wait until the app has dropped its no-network state (no user action in the app).
media_net_restore() {
  local t
  export WL_MEDIA_RESTART_EPOCH WL_MEDIA_NET_DROP_S WL_MEDIA_APP_LOG="${app_log_cur:-}"
  WL_MEDIA_RESTART_EPOCH="$(date +%s)"; WL_MEDIA_NET_DROP_S=""
  hs_start_wait "$1"
  t=$SECONDS
  while :; do
    sem_has "$offline_re"; src=$?
    [ "$src" = 2 ] && fail "$1" "$sem_why"
    [ "$src" = 1 ] && { WL_MEDIA_NET_DROP_S=$(( $(date +%s) - WL_MEDIA_RESTART_EPOCH )); break; }
    [ $((SECONDS - t)) -ge "$net_wait" ] && fail "$1" "app still shows the no-network state after the server returned (matched: ${sem_hits:-?})"
    sleep 4
  done
}
# purpose: steps media_offline_send and media_cancel_upload. input: none (globals media_on, ua, ub, rid, out, run, log, here). No-op when media_on != 1.
media_offline_steps() {
  [ "$media_on" = 1 ] || return 0
  local mres sres ot t
  # -- offline send: text by the composer, file through the chooser, both while the server is away --
  media_net_cut media_offline_send
  ot="wl-queued-text-$run"
  send_a "$ot" media_offline_send
  t=$SECONDS
  until sem_has "$ot && $(waiting_needle)"; do
    [ $((SECONDS - t)) -ge 20 ] && fail media_offline_send "the text shows as queued while offline (no '$ot' with the waiting-to-send state in the tree${sem_why:+: $sem_why})"
    sleep 2
  done
  sres="$(python3 "$here/wl_media.py" offline-stage "$out/media" "$run" 2>>"$log")" \
    || fail media_offline_send "A's app queued the file offline: ${sres#FAIL }"
  shot 17-media-offline-send media_offline_send
  media_net_restore media_offline_send
  mres="$(pw_of "$ub" | tr -d '\n' | python3 "$here/wl_media.py" offline-verify "bc_lin_$ua" "bc_lin_$ub" "$rid" "$out/media" "$run" 2>>"$log")" \
    || fail media_offline_send "queued text and file reach B after the reconnect: ${mres#FAIL }"
  step media_offline_send "offline: text shown as waiting to send, ${sres#OK }; ${mres#OK }"
  # -- cancel: the file is sent with the server away, cancelled from its bubble, never reaches B --
  media_net_cut media_cancel_upload
  sres="$(python3 "$here/wl_media.py" cancel-stage "$out/media" "$run" 2>>"$log")" \
    || fail media_cancel_upload "A cancelled the pending upload: ${sres#FAIL }"
  shot 18-media-cancel-upload media_cancel_upload
  media_net_restore media_cancel_upload
  mres="$(pw_of "$ub" | tr -d '\n' | python3 "$here/wl_media.py" cancel-verify "bc_lin_$ua" "bc_lin_$ub" "$rid" "$out/media" "$run" 2>>"$log")" \
    || fail media_cancel_upload "B never gets the cancelled file: ${mres#FAIL }"
  step media_cancel_upload "${mres#OK }; A: ${sres#OK }"
}


# purpose: Type a line into the open chat's composer and send it with Return.
# input: $1 text, $2 step. The text is read back from a frame before Return (a key may be lost).
# output: none. sideEffects: click, typing, Return; fails the step if the text never showed.
send_a() {
  local ok=0 w h i
  composer_focus || fail "$2" "focus the composer: $sem_why"
  sleep 0.5
  for i in 1 2 3; do
    wl_input key ctrl+a
    printf '%s' "$1" | wl_input type; sleep 1
    shot "typed-$2" "$2"; composer_read "$2"; text="$composer_txt"
    composer_has "$text" "$1" && { ok=1; break; }
  done
  [ "$ok" = 1 ] || fail "$2" "typed text visible in the composer before Return"
  wl_input key Return; sleep 2
}

# The gates lane takes over here and exits; it is sourced after send_a because its media part runs
# media_offline_steps, which types the offline text with send_a.
if [ "${WL_GATES:-0}" = 1 ]; then
  # shellcheck source=wl_gates.sh
  . "$here/wl_gates.sh"
fi

# ---- 5 B writes, A shows it ----
mb="hello-from-b-$run"
peer send "$tokB" "$rid" "$mb" >>"$log" 2>&1 || fail b_to_a "side B sent a message"
wait_text 07-b-to-a b_to_a "$mb" "" bubbles || fail b_to_a "B's message shown in A's chat"
step b_to_a "B sent $mb through the server; A's chat shows it"

# ---- 6 A writes, B receives ----
ma="hello-from-a-$run"
send_a "$ma" a_to_b
shot 08-a-to-b a_to_b
fw="$(peer wait "$tokB" "$rid" "$ma" 40 "bc_lin_$ua")" || fail a_to_b "B received A's message on the server: $fw"
step a_to_b "B read A's message on the server ($fw); frame is A's chat after sending"

# purpose: The message-operation steps of this lane, in the order of the single list the three stand harnesses share
#   (tool/scenario/message_steps.json). Prints "<canonical name> <name of the step in this harness>" per line.
message_step_list() {
  python3 -c 'import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
n = {s["name"]: s["platform_names"] for s in d["steps"]}
for c in d["platform_order"]["linux"]:
    print(c, n[c]["linux"])' "$here/../scenario/message_steps.json"
}

# purpose: A edits its message (step $1). input: $1 step name; globals run, tokB, rid, ua, log. Uses me, sets known, ne.
message_edit_step() {
  send_a "$me" edit_send
  fw="$(peer wait "$tokB" "$rid" "$me" 40 "bc_lin_$ua")" || fail edit_send "B received the message to be edited: $fw"
  known="$(peer ids "$tokB" "$rid" "bc_lin_$ua")" || fail "$1" "A's event ids read from the server: $known"
  known="${known#ids=}"
  wl_input key Up; sleep 1
  ok=0
  for i in 1 2 3; do
    printf '%s' "$EXP_TEXT_EDIT_SUFFIX" | wl_input type; sleep 1
    shot 08c-edit-typed "$1"; composer_read "$1"; text="$composer_txt"
    case "$text" in *"$me$EXP_TEXT_EDIT_SUFFIX"*) ok=1; break ;; esac
  done
  [ "$ok" = 1 ] || fail "$1" "the edit box holds the old text with ' v1' appended before Return"
  wl_input key Return; sleep 2
  wait_text 08d-edit-a "$1" "$me$EXP_TEXT_EDIT_SUFFIX" || fail "$1" "the edited text is not shown"
  ne="$(peer ids "$tokB" "$rid" "bc_lin_$ua")" || fail "$1" "A's event ids read after the edit: $ne"
  ne="${ne#ids=}"
  [ "$ne" != "$known" ] || fail "$1" "the edit did not arrive in the room: no new event of A in it"
  step "$1" "A's chat shows '$me v1'; the server has a new event of A for the edit"
}

# purpose: the message after the edit is an event of its own (step $1). input: $1 step name; globals me, mx, ne from message_edit_step.
message_edit_next_event_step() {
  send_a "$mx" "$1"
  nw="$(peer newmsg "$tokB" "$rid" "$mx" 40 "bc_lin_$ua" "$ne")" || fail "$1" "the next message arrived as an event of its own: $nw"
  wait_text 08e-next-a "$1" "$me$EXP_TEXT_EDIT_SUFFIX && $mx" || fail "$1" "A's chat shows the edited message and the next one as separate messages"
  step "$1" "the next message is a separate new event ($nw), the edited one is still shown"
}

# purpose: Runs every message-operation step the shared list names for this harness, in its order.
message_steps() {
  local lines line canon pname
  mapfile -t lines < <(message_step_list)   # not a read loop: the steps read the terminal and would eat its input
  [ "${#lines[@]}" -gt 0 ] || fail message_steps "the shared message step list is empty: $(message_step_list 2>&1 | tail -1)"
  for line in "${lines[@]}"; do
    canon="${line%% *}"; pname="${line#* }"
    case "$canon" in
      message_edit) message_edit_step "$pname" ;;
      message_edit_next_event) message_edit_next_event_step "$pname" ;;
      *) fail "$pname" "the shared message step $canon has no implementation in this harness" ;;
    esac
  done
}

# ---- 6b A edits its message, then writes the next one ----
# Same proof as the Windows scenario's edit step: the edit box is opened by a key (Up, no click),
# " v1" is appended so the box is proven to hold the old text, Return sends, A's chat shows the
# edited text, and the server has a NEW event of A. Then the next message must arrive as an event of
# its own (not an m.replace edit of the edited one: an app that stays in edit mode would do that).
mx="after-edit-$run"; me="to-edit-$run"
eval "$(python3 "$here/../scenario/expect_core.py" dump linux "run=$run")" || fail edit_send "expect_core.py dump failed"
message_steps

# ---- 7 restart A with its saved session ----
app_stop
app_start "$homeA" "$out/app-a2.log"
wl_wait_first_frame "$out/app-a2.log" 90 2>>"$log" || fail restart_a "first frame of the restarted app"
wait_text 09-restart-a restart_a "$(list_needle)" 60 || fail restart_a "chat list shown after restart"
printf '%s' "$text" | grep -Eq "$(login_form_re)" && fail restart_a "sign-in form shown after restart"
# The room is waited for, not looked up once: the list can paint before the room does. A room that
# shows only after waiting is a finding of its own (a room joined just before quitting is missing
# from the restored cache), so the delay goes into the step note and is never hidden.
# A's fixed account keeps old rooms with unread messages, and the list puts unread rooms above this
# (already read) room by design, so the room is looked up through the list's search field.
rt=$SECONDS; rlim=$(( sync_wait * wait_pct / 100 ))
search_field_act || fail restart_a "room search field after restart: $sem_why"
sleep 1
wl_input key ctrl+a; printf '%s' "$room" | wl_input type; sleep 2
shot 09-restart-a restart_a
# the room is waited for through wait_text (the accessibility tree first, the frame only to READ whether it is listed)
wait_text 09-restart-a restart_a "$room_re" || fail restart_a "room $room in the list after restart, not shown within $((SECONDS - rt))s"
rdelay=$((SECONDS - rt))
if [ "$rdelay" -gt 0 ]; then rnote="room shown after ${rdelay}s, found through search"; else rnote="room shown on the first frame, found through search"; fi
step restart_a "list with $room shown after restart, no sign-in form; $rnote"
# the row is tapped until the chat screen is up (a list row shows the last message too, so the
# text alone would prove nothing); the first tap after a restart is sometimes not taken
for i in 1 2 3; do
  media_sem_act "room row" "$room" || { sleep 3; continue; }
  wait_text 10-restart-chat restart_chat "$ma && $mb" 12 bubbles && break
  shot 09b-restart-list restart_chat
done
printf '%s' "$text" | grep -q "$ma" || fail restart_chat "A's own message shown in the chat after restart"
printf '%s' "$text" | grep -q "$mb" || fail restart_chat "B's message shown in the chat after restart"
step restart_chat "both messages shown after restart"

# ---- 7b agent chat, live: saving, the per-chat model menu and a reply, against a local OpenAI-compatible stub ----
# On unless WL_AGENT=0. The app is driven ONLY through accessibility semantics (media_sem_act / wait_text), a frame is
# evidence only. The provider is the app's own "Custom (OpenAI-compatible)", its base is the stub on 127.0.0.1
# (tool/scenario/agent_stub.py). The test key is random, lives in $out/agent-key.txt (mode 600) and is typed through
# wl_input from stdin: it is in no argv, no log, no table row. (The app's own masked display, first 3 and last 4
# characters, is in tree dumps of a failed wait; for the stub key that is no secret.)
# Needles are the l10n labels, EN and RU (lib/barechat/agent/ui/*.dart): the tree has labels, not semantics ids.
# purpose: The ids the agent's chat is opened by, from the shared agent_entry_steps.json: the conversation row first, then
#   the single entry row. One id per line.
agent_entry_ids() {
  python3 -c 'import json,sys; d=json.load(open(sys.argv[1], encoding="utf-8")); print(d["conversation"]); print(d["new_chat"])' "$here/../scenario/agent_entry_steps.json"
}
agent_entry_needle() { l10n_re --start --end word agentName; }              # chat_list AgentListEntry title (l10n agentName)
app_settings_btn_needle() { l10n_re --start appSettingsTitle; }   # user_settings button (appSettingsTitle)
agent_tile_needle() { l10n_re --start agentSettingsTitle; }  # app-settings.agent-settings-tile (agentSettingsTitle)
custom_row_needle() { printf '%s' '^custom \(openai-compatible\)'; }         # agent-settings.agent-provider-row, AgentProvider.custom title
base_needle() { l10n_re --start --cut " (" agentCustomBaseLabel; }                     # agent-settings.agent-custom-base (agentCustomBaseLabel)
key_field_needle() { l10n_re --start --end word agentKeyLabel; }                  # agent-settings.agent-key-input (agentKeyLabel)
key_save_needle() { l10n_re --start agentKeySave; }              # agent-settings.agent-key-save (agentKeySave)
key_saved_needle() { l10n_re --start agentKeyReplace; }           # the same button once a key is stored (agentKeyReplace)
masked_needle() { printf '%s' 'stu••••••'; }                                # agent-settings.agent-key-masked: AgentStore.mask = first 3 + 6 bullets + last 4; the stub key starts "stub-"
chip_any_needle() { printf '%s' '^.+ · .+'; }                                # agent-chat.agent-model-chip "<provider> · <model>"
chip_custom_needle() { printf '%s' '^custom \(openai-compatible\) · '; }
chip_model_needle() { printf '%s' "^custom \\(openai-compatible\\) · $1\$"; }
model_dialog_needle() { l10n_re agentModelPickTitle; }        # agentModelPickTitle
agent_input_needle() { l10n_re --start agentMessageHint; }  # agent-chat.agent-input hint (agentMessageHint)
agent_send_needle() { l10n_re --start --end dollar send; }                    # agent-chat.agent-send tooltip (send)
agent_prompt_re() { l10n_re agentListEntryPrompt; }  # agentListEntryPrompt: shown while the active provider has no key
re_escape() { printf '%s' "$1" | sed 's/[][\.*^$()+?{|]/\\&/g'; }
agent_on=1; [ "${WL_AGENT:-1}" = 0 ] && agent_on=0
agent_stub_pid=""; aport=""; akey="$out/agent-key.txt"

# purpose: Restart the app on the saved session and wait for the chat list. input: $1 frame tag, $2 step to fail on.
agent_fresh() {
  app_stop
  app_start "$homeA" "$out/app-agent-$1.log"
  wl_wait_first_frame "$out/app-agent-$1.log" 90 2>>"$log" || fail "$2" "first frame of the restarted app"
  wait_text "agent-$1-list" "$2" "$(list_needle)" 60 || fail "$2" "chat list shown after restart"
}
# purpose: From the chat list to the agent settings page: Ctrl+Shift+S (the list's settings shortcut), the App Settings button, the AI agents tile.
agent_open_settings() { # $1 step, $2 frame prefix
  wl_input key ctrl+shift+s; sleep 1
  wait_text "$2-user-settings" "$1" "$(app_settings_btn_needle)" 15 || fail "$1" "settings (Ctrl+Shift+S on the chat list) not shown"
  media_sem_act "agent app settings" "$(app_settings_btn_needle)" || fail "$1" "App Settings button: $sem_why"
  wait_text "$2-app-settings" "$1" "$(agent_tile_needle)" 15 || fail "$1" "AI agents tile not shown"
  media_sem_act "agent settings tile" "$(agent_tile_needle)" || fail "$1" "AI agents tile: $sem_why"
  wait_text "$2-agent-page" "$1" "$(custom_row_needle)" 15 || fail "$1" "agent settings page (provider rows) not shown"
}
# purpose: Type stdin into the focused field after Ctrl+A. The text comes on stdin only.
agent_type_stdin() { wl_input key ctrl+a; wl_input type; sleep 0.5; }
# purpose: Start the stub. input: $1 optional port (the restart on the SAME port: keeps the key and the logs, truncates only the PORT file).
#   The stub's optional behaviours are on: the model stub-gone (listed, but chat is 404), the deny file (while it exists every request is 401),
#   the detail log (model, reasoning_effort, status of each chat request). All three are the scenario's own files in $out.
agent_deny="$out/agent-deny"
agent_stub_start() {
  local port="${1:-0}"
  if [ "$port" = 0 ]; then
    : >"$out/agent-stub.log"; : >"$out/agent-stub.detail"
    ( umask 077; head -c 24 /dev/urandom | od -An -tx1 | tr -d ' \n' | sed 's/^/stub-/' >"$akey" ); chmod 600 "$akey"
  fi
  : >"$out/agent-stub.out"; rm -f "$agent_deny"; aport=""
  python3 "$here/../scenario/agent_stub.py" --port "$port" --key-file "$akey" --log "$out/agent-stub.log" --gone-model "$AG_GONE" \
    --deny-file "$agent_deny" --detail-log "$out/agent-stub.detail" >"$out/agent-stub.out" 2>>"$log" &
  agent_stub_pid=$!; pids="$pids $agent_stub_pid"
  local i; for i in $(seq 50); do aport="$(sed -n 's/^PORT //p' "$out/agent-stub.out")"; [ -n "$aport" ] && break; sleep 0.2; done
  if [ -z "$aport" ]; then
    [ "$port" = 0 ] && fail agent_setup "the agent stub did not start"
    aport="$port"; fail agent_no_network "the agent stub did not restart on port $port"
  fi
}
agent_stub_stop() {
  [ -n "$agent_stub_pid" ] || return 0
  teardown_pids "$agent_stub_pid" >/dev/null; pids="${pids/ $agent_stub_pid/}"; agent_stub_pid=""
}
# purpose: Open the agent chat from the chat list and wait until its header chip shows. input: $1 step, $2 frame name.
agent_open_chat() {
  # by the row's id (tool/scenario/agent_entry_steps.json), never its title: the add-a-key row has the same title
  # and opens the key page. The conversation row first, else the single entry row of a chat with no conversation.
  local aid
  for aid in $(agent_entry_ids); do
    SEM_ID="$aid" media_sem_act "agent list entry" && break
  done
  [ -n "${sem_why:-}" ] && fail "$1" "agent entry in the chat list: $sem_why"
  wait_text "$2" "$1" "$(chip_any_needle)" 20 || fail "$1" "agent chat not open: no provider/model chip in the tree"
}
# purpose: Open the chip's picker, choose model $3 from the list the provider returned. input: $1 step, $2 frame tag, $3 model id.
agent_choose_model() {
  media_sem_act "agent model chip" "$(chip_any_needle)" || fail "$1" "model chip: $sem_why"
  wait_text "agent-$2-dialog" "$1" "$(model_dialog_needle) && ^$(re_escape "$3")\$" 20 || fail "$1" "model picker did not list $3"
  media_sem_act "agent model option" "^$(re_escape "$3")\$" || fail "$1" "model option $3: $sem_why"
}
# purpose: Send $2 from the open agent chat through the input and the send button. input: $1 step, $2 text.
agent_send() {
  media_sem_act "agent input" "$(agent_input_needle)" || fail "$1" "agent input: $sem_why"
  sleep 0.5; printf '%s' "$2" | wl_input type; sleep 1
  media_sem_act "agent send" "$(agent_send_needle)" || fail "$1" "agent send button: $sem_why"
}

# the error texts and the spinner (l10n agentErrorHttp / agentErrorBadKey / agentErrorNetwork / agentWorking, EN and RU)
agent_err_http_needle() { l10n_re --suffix "$1\\)" agentErrorHttp; }
agent_err_key_needle() { l10n_re --first-sentence agentErrorBadKey; }
agent_err_net_needle() { l10n_re --first-sentence agentErrorNetwork; }
agent_working_re() { l10n_re agentWorking; }
agent_clear_needle() { l10n_re --start agentClearChat; }   # agent-chat.agent-clear tooltip (agentClearChat)
agent_empty_needle() { l10n_re agentEmptyChat; }   # agentEmptyChat
effort_select_needle() { l10n_re --start --end eol agentEffortAuto; }        # agent-chat.agent-effort-select shows its value, agentEffortAuto (named by its value like the provider menu: live check)
effort_high_needle() { l10n_re --start --end eol agentEffortHigh; }                  # agentEffortHigh
# purpose: The expectations of the agent steps (stub models, message prefixes, waits, stub log lines) come from the one core the three
#   harnesses share: tool/scenario/agent_core.py (`dump shell` prints AG_* variables). Only the UI primitives stay in this script.
ag_chat_log() { local t="$AG_LOG_CHAT"; t="${t/\{model\}/$1}"; t="${t/\{status\}/$2}"; printf '^%s' "$t"; }   # stub log line of a chat request (ERE)
ag_detail_high() { local t="$AG_LOG_DETAIL_HIGH"; printf '^%s' "${t/\{model\}/$1}"; }   # detail log line of a high-effort request (ERE)
# purpose: How many lines of the stub log match the ERE $1.
agent_log_count() { grep -c -E -- "$1" "$out/agent-stub.log" 2>/dev/null || true; }
# purpose: Wait up to $3 s (default 20) until the stub log has at least $2 lines matching the ERE $1.
agent_wait_log() { local i; for i in $(seq "${3:-20}"); do [ "$(agent_log_count "$1")" -ge "$2" ] && return 0; sleep 1; done; return 1; }
# purpose: After a send that must end in a visible error: wait up to 30 s for the error text, then insist the spinner is gone
#   (the error and the end of the busy state are one state change in the app, so both are in the same tree read).
#   input: $1 step, $2 frame name, $3 error needle, $4 what the error is about.
agent_expect_error() {
  local spin=""
  if ! wait_text "$2" "$1" "$3" "$AG_ERROR_WAIT"; then
    printf '%s' "$text" | grep -Eq "$(agent_working_re)" && spin=" (the 'agent is working' spinner is still shown: endless wait)"
    fail "$1" "no visible error about $4 within 30 s$spin"
  fi
  printf '%s' "$text" | grep -Eq "$(agent_working_re)" && fail "$1" "the error about $4 is shown but the 'agent is working' spinner is still there: the composer stays busy"
  return 0
}

if [ "$agent_on" = 1 ]; then
  eval "$(python3 "$here/../scenario/agent_core.py" dump shell)" || fail agent_setup "agent_core.py dump shell failed"
  agent_stub_start
  say "agent stub on 127.0.0.1:$aport, key saved to $akey (not logged)"
  # agent_setup: Custom provider, base = the stub, key pasted and saved. The first saved key makes its provider the active one
  agent_fresh 0 agent_setup
  agent_open_settings agent_setup agent-setup
  media_sem_act "agent custom row" "$(custom_row_needle)" || fail agent_setup "Custom provider row: $sem_why"
  wait_text agent-setup-row agent_setup "$(base_needle) && $(key_field_needle)" 10 || fail agent_setup "Custom row did not open its base and key fields"
  media_sem_act "agent custom base" "$(base_needle)" || fail agent_setup "custom base field: $sem_why"
  sleep 0.5; printf '%s' "http://127.0.0.1:$aport/v1" | agent_type_stdin; wl_input key Return; sleep 1
  media_sem_act "agent key field" "$(key_field_needle)" || fail agent_setup "key field: $sem_why"
  sleep 0.5; tr -d '\n' <"$akey" | agent_type_stdin
  media_sem_act "agent key save" "$(key_save_needle)" || fail agent_setup "Save key button: $sem_why"
  wait_text agent-setup-saved agent_setup "$(masked_needle)" 15 || fail agent_setup "no masked key shown after Save key"
  step agent_setup "Custom provider, base http://127.0.0.1:<port>/v1, key saved (value not logged); masked key shown"

  # agent_restart: the saving proof. Fresh app on the same profile: the list no longer asks for a key (the active provider has one),
  # the settings show the masked key and the base URL.
  agent_fresh 1 agent_restart
  wait_text agent-restart-entry agent_restart "$(agent_entry_needle)" 20 || fail agent_restart "agent entry not in the chat list after restart"
  printf '%s' "$text" | grep -Eq "$(agent_prompt_re)" && fail agent_restart "the chat list asks for an API key again after restart: the saved key or the Custom choice was lost"
  agent_open_settings agent_restart agent-restart
  wait_text agent-restart-masked agent_restart "$(masked_needle)" 15 || fail agent_restart "masked key not shown after restart: the key was not saved"
  media_sem_act "agent custom row" "$(custom_row_needle)" || fail agent_restart "Custom provider row: $sem_why"
  wait_text agent-restart-base agent_restart "$(base_needle)" 10 || fail agent_restart "custom base field not shown after restart"
  abase="$(sem_field "$(base_needle)" 2>/dev/null)"
  case "$abase" in *"http://127.0.0.1:$aport/v1"*) ;; *) fail agent_restart "custom base not kept after restart (field shows: ${abase:-nothing})" ;; esac
  step agent_restart "after an app restart the masked key and the base http://127.0.0.1:<port>/v1 are still in the settings, and the chat list does not ask for a key"

  # agent_pick_model: the chat header chip opens the picker, the model list comes from the stub, stub-free-b is chosen
  agent_fresh 2 agent_pick_model
  agent_open_chat agent_pick_model agent-pick-chat
  if ! printf '%s' "$text" | grep -Eq "$(chip_custom_needle)"; then
    # the chat did not start on Custom: pick the provider in the picker's own provider menu (agent-chat.agent-provider-select)
    ctitle="$(printf '%s\n' "$text" | grep -E ' · ' | head -1 | sed 's/ · .*//')"
    media_sem_act "agent model chip" "$(chip_any_needle)" || fail agent_pick_model "model chip: $sem_why"
    wait_text agent-pick-provider-dialog agent_pick_model "$(model_dialog_needle)" 20 || fail agent_pick_model "model picker not shown"
    media_sem_act "agent provider select" "^$(re_escape "$ctitle")( \\($(l10n_re agentProviderNoKey)\\))?\$" || fail agent_pick_model "provider menu: $sem_why"
    media_sem_act "agent provider option" "^custom \\(openai-compatible\\)( \\($(l10n_re agentProviderNoKey)\\))?\$" || fail agent_pick_model "Custom provider option: $sem_why"
  fi
  agent_choose_model agent_pick_model pick ${AG_PICKED}
  wait_text agent-pick-done agent_pick_model "$(chip_model_needle ${AG_PICKED})" "$AG_CHIP_WAIT" || fail agent_pick_model "chip does not show ${AG_PICKED} after the pick"
  grep -q "^$AG_LOG_MODELS_OK" "$out/agent-stub.log" || fail agent_pick_model "the stub never answered a model list request with 200 (the app did not load the list through the key)"
  step agent_pick_model "model list loaded from the stub (GET /v1/models 200), ${AG_PICKED} picked, chip shows Custom (OpenAI-compatible) · ${AG_PICKED}"

  # agent_reply: a unique message; the reply names the model the app sent and the hash of THIS message
  amsg="${AG_PFX_PING}-$run"; asha="$(printf '%s' "$amsg" | sha256sum | cut -c1-8)"
  agent_send agent_reply "$amsg"
  wait_text agent-reply agent_reply "STUB-REPLY ${AG_PICKED} $asha" "$AG_REPLY_WAIT" || fail agent_reply "no reply 'STUB-REPLY ${AG_PICKED} $asha' in the chat (wrong model, wrong message or no reply)"
  grep -q "$(ag_chat_log "$AG_PICKED" 200)" "$out/agent-stub.log" || fail agent_reply "the stub log has no accepted request for model ${AG_PICKED}"
  step agent_reply "reply STUB-REPLY ${AG_PICKED} $asha shown; the stub log has the request for ${AG_PICKED} with status 200"

  # agent_chat_restart: the per-chat choice and the history are kept over a restart
  agent_fresh 3 agent_chat_restart
  agent_open_chat agent_chat_restart agent-chat-restart-open
  wait_text agent-chat-restart-chip agent_chat_restart "$(chip_model_needle ${AG_PICKED})" "$AG_CHIP_WAIT" || fail agent_chat_restart "chip does not show ${AG_PICKED} after restart: the per-chat model was not kept"
  # the history is stored by AgentStore.saveHistory and loaded by AgentChatView, so the reply must be back
  wait_text agent-chat-restart-history agent_chat_restart "STUB-REPLY ${AG_PICKED} $asha" 20 || fail agent_chat_restart "the previous reply is not shown after restart (the agent history is persisted by the app)"
  step agent_chat_restart "after restart the chat chip still shows ${AG_PICKED} and the previous reply is shown"

  # agent_switch_mid_chat: same chat, the model menu switches stub-free-b -> stub-free-a; the next reply carries a, the earlier b reply stays
  agent_choose_model agent_switch_mid_chat switch ${AG_SWITCHED}
  wait_text agent-switch-chip agent_switch_mid_chat "$(chip_model_needle ${AG_SWITCHED})" "$AG_CHIP_WAIT" || fail agent_switch_mid_chat "chip does not show ${AG_SWITCHED} after the switch in the model menu"
  amsg2="${AG_PFX_SWITCH}-$run"; asha2="$(printf '%s' "$amsg2" | sha256sum | cut -c1-8)"
  agent_send agent_switch_mid_chat "$amsg2"
  wait_text agent-switch-reply agent_switch_mid_chat "STUB-REPLY ${AG_SWITCHED} $asha2" "$AG_REPLY_WAIT" || fail agent_switch_mid_chat "no reply 'STUB-REPLY ${AG_SWITCHED} $asha2' after the switch (the old model was still used, or no reply)"
  printf "%s" "$text" | grep -qi "STUB-REPLY ${AG_PICKED} $asha" || fail agent_switch_mid_chat "the earlier ${AG_PICKED} reply is gone from the chat after the switch"
  agent_wait_log "$(ag_chat_log "$AG_SWITCHED" 200)" 1 "$AG_LOG_WAIT_SHORT" || fail agent_switch_mid_chat "the stub log has no accepted request for model ${AG_SWITCHED}"
  step agent_switch_mid_chat "model switched ${AG_PICKED} -> ${AG_SWITCHED} in the chat's menu: the next reply is STUB-REPLY ${AG_SWITCHED} $asha2, the earlier ${AG_PICKED} reply is still in the history"

  # agent_model_missing: a model the list offers but chat answers 404 for. A visible error within 30 s, no spinner, the composer takes the next message
  agent_choose_model agent_model_missing gone ${AG_GONE}
  wait_text agent-gone-chip agent_model_missing "$(chip_model_needle ${AG_GONE})" "$AG_CHIP_WAIT" || fail agent_model_missing "chip does not show ${AG_GONE} after the pick"
  agent_send agent_model_missing "${AG_PFX_GONE}-$run"
  agent_expect_error agent_model_missing agent-gone-error "$(agent_err_http_needle 404)" "a model the provider answers 404 for (HTTP 404)"
  agent_wait_log "$(ag_chat_log "$AG_GONE" 404)" 1 "$AG_LOG_WAIT_SHORT" || fail agent_model_missing "the stub log has no 404 for model ${AG_GONE}: the app did not send the picked model"
  agent_send agent_model_missing "${AG_PFX_GONE2}-$run"
  agent_wait_log "$(ag_chat_log "$AG_GONE" 404)" 2 "$AG_LOG_WAIT_LONG" || fail agent_model_missing "the composer did not take a second message after the error (the stub saw only one request)"
  agent_choose_model agent_model_missing back ${AG_SWITCHED}
  wait_text agent-gone-back agent_model_missing "$(chip_model_needle ${AG_SWITCHED})" "$AG_CHIP_WAIT" || fail agent_model_missing "chip does not show ${AG_SWITCHED} after going back from ${AG_GONE}"
  step agent_model_missing "model ${AG_GONE} (listed, chat 404): a visible HTTP 404 error text within 30 s, no spinner, a second message was sent; back on ${AG_SWITCHED}"

  # agent_bad_key: the stub rejects every request (deny file, no key in it). A visible key error, no hang; the stub restored, the next message is answered
  : >"$agent_deny"
  agent_send agent_bad_key "${AG_PFX_BADKEY}-$run"
  agent_expect_error agent_bad_key agent-badkey-error "$(agent_err_key_needle)" "the API key (the stub answers 401)"
  agent_wait_log "$(ag_chat_log "$AG_SWITCHED" 401)" 1 "$AG_LOG_WAIT_SHORT" || fail agent_bad_key "the stub log has no 401 for the message: the app did not send it"
  rm -f "$agent_deny"
  amsg3="${AG_PFX_KEY_OK}-$run"; asha3="$(printf '%s' "$amsg3" | sha256sum | cut -c1-8)"
  agent_send agent_bad_key "$amsg3"
  wait_text agent-badkey-ok agent_bad_key "STUB-REPLY ${AG_SWITCHED} $asha3" "$AG_REPLY_WAIT" || fail agent_bad_key "no reply 'STUB-REPLY ${AG_SWITCHED} $asha3' after the stub accepts the key again (the chat is stuck after the error)"
  step agent_bad_key "stub rejecting the key (401): a visible 'API key was rejected' text, no spinner; after the stub is restored the next reply STUB-REPLY ${AG_SWITCHED} $asha3 arrived"

  # agent_no_network: the stub process is stopped; a visible network error, no hang; the stub started again on the SAME port, the next message is answered
  agent_stub_stop
  agent_send agent_no_network "${AG_PFX_NET}-$run"
  agent_expect_error agent_no_network agent-net-error "$(agent_err_net_needle)" "the network (nothing listens on port $aport)"
  agent_stub_start "$aport"
  amsg4="${AG_PFX_NET_OK}-$run"; asha4="$(printf '%s' "$amsg4" | sha256sum | cut -c1-8)"
  agent_send agent_no_network "$amsg4"
  wait_text agent-net-ok agent_no_network "STUB-REPLY ${AG_SWITCHED} $asha4" "$AG_REPLY_WAIT" || fail agent_no_network "no reply 'STUB-REPLY ${AG_SWITCHED} $asha4' after the stub is back on the same port (the chat is stuck after the network error)"
  step agent_no_network "stub stopped: a visible network error text, no spinner; stub restarted on port <same>, the next reply STUB-REPLY ${AG_SWITCHED} $asha4 arrived"

  # agent_two_chats: the app keeps one row per agent conversation; 'Clear conversation' empties this one and gives it a new session id (per-chat model saved under it; no blank row stays).
  # The new conversation gets stub-free-b; the stub log shows each conversation sent its own model; the first one is not reachable any more.
  na="$(agent_log_count "$(ag_chat_log "$AG_SWITCHED" 200)")"; nb="$(agent_log_count "$(ag_chat_log "$AG_PICKED" 200)")"
  media_sem_act "agent clear" "$(agent_clear_needle)" || fail agent_two_chats "Clear conversation button: $sem_why"
  wait_text agent-two-empty agent_two_chats "$(agent_empty_needle)" 20 || fail agent_two_chats "the new conversation is not empty after Clear conversation"
  wait_text agent-two-chip agent_two_chats "$(chip_model_needle ${AG_SWITCHED})" "$AG_CHIP_WAIT" || fail agent_two_chats "the new conversation lost the provider/model chip (${AG_SWITCHED} expected until changed)"
  agent_choose_model agent_two_chats two ${AG_PICKED}
  wait_text agent-two-pick agent_two_chats "$(chip_model_needle ${AG_PICKED})" "$AG_CHIP_WAIT" || fail agent_two_chats "chip does not show ${AG_PICKED} in the new conversation"
  amsg5="${AG_PFX_TWO}-$run"; asha5="$(printf '%s' "$amsg5" | sha256sum | cut -c1-8)"
  agent_send agent_two_chats "$amsg5"
  wait_text agent-two-reply agent_two_chats "STUB-REPLY ${AG_PICKED} $asha5" "$AG_REPLY_WAIT" || fail agent_two_chats "no reply 'STUB-REPLY ${AG_PICKED} $asha5' in the new conversation"
  [ "$(agent_log_count "$(ag_chat_log "$AG_PICKED" 200)")" -gt "$nb" ] || fail agent_two_chats "the stub saw no new request for ${AG_PICKED} from the new conversation"
  [ "$(agent_log_count "$(ag_chat_log "$AG_SWITCHED" 200)")" = "$na" ] || fail agent_two_chats "the new conversation still sent ${AG_SWITCHED} requests after its model was set to ${AG_PICKED}"
  agent_fresh two agent_two_chats
  agent_open_chat agent_two_chats agent-two-reopen
  wait_text agent-two-kept agent_two_chats "$(chip_model_needle ${AG_PICKED}) && STUB-REPLY ${AG_PICKED} $asha5" 20 || fail agent_two_chats "after reopening the chat the chip is not ${AG_PICKED} with its reply: the new conversation's own model/history was not kept"
  step agent_two_chats "Clear conversation started a new agent conversation (emptied, new session id, no blank row left behind): it got ${AG_PICKED}, the stub log has the earlier conversation's requests on ${AG_SWITCHED} (unchanged, $na) and the new one's on ${AG_PICKED}; kept after reopening"

  # agent_effort_restart: the picker offers 'Reasoning effort' for every provider incl. Custom (model_picker.dart onEffort). Set High, restart, it is kept,
  # and the next request carries reasoning_effort=high (stub detail log)
  media_sem_act "agent model chip" "$(chip_any_needle)" || fail agent_effort_restart "model chip: $sem_why"
  wait_text agent-effort-picker agent_effort_restart "$(model_dialog_needle) && $(effort_select_needle)" 20 || fail agent_effort_restart "the model picker offers no Reasoning effort control showing Default"
  media_sem_act "agent effort select" "$(effort_select_needle)" || fail agent_effort_restart "effort menu: $sem_why"
  wait_text agent-effort-menu agent_effort_restart "$(effort_high_needle)" 10 || fail agent_effort_restart "effort menu has no High entry"
  media_sem_act "agent effort high" "$(effort_high_needle)" || fail agent_effort_restart "High effort entry: $sem_why"
  media_sem_act "agent model option" "^$(re_escape ${AG_PICKED})\$" || fail agent_effort_restart "closing the picker (model option ${AG_PICKED}): $sem_why"
  agent_fresh effort agent_effort_restart
  agent_open_chat agent_effort_restart agent-effort-reopen
  media_sem_act "agent model chip" "$(chip_any_needle)" || fail agent_effort_restart "model chip after restart: $sem_why"
  wait_text agent-effort-kept agent_effort_restart "$(model_dialog_needle) && $(effort_high_needle)" 20 || fail agent_effort_restart "after restart the picker does not show effort High: the effort was not kept"
  media_sem_act "agent model option" "^$(re_escape ${AG_PICKED})\$" || fail agent_effort_restart "closing the picker after restart: $sem_why"
  nh="$(grep -c -E "$(ag_detail_high "$AG_PICKED")" "$out/agent-stub.detail" 2>/dev/null || true)"
  amsg6="${AG_PFX_EFFORT}-$run"; asha6="$(printf '%s' "$amsg6" | sha256sum | cut -c1-8)"
  agent_send agent_effort_restart "$amsg6"
  wait_text agent-effort-reply agent_effort_restart "STUB-REPLY ${AG_PICKED} $asha6" "$AG_REPLY_WAIT" || fail agent_effort_restart "no reply 'STUB-REPLY ${AG_PICKED} $asha6' after the restart"
  [ "$(grep -c -E "$(ag_detail_high "$AG_PICKED")" "$out/agent-stub.detail" 2>/dev/null || true)" -gt "$nh" ] || fail agent_effort_restart "the request after restart did not carry reasoning_effort=high (stub detail log)"
  step agent_effort_restart "Reasoning effort High set in the Custom provider's picker is kept over an app restart, and the next request carries reasoning_effort=high"

  # agent_search: the chat list's search. DESIGNED BEHAVIOUR (chat_list.dart _chatListItems, test chat_list_agent_row_search_test.dart):
  # the agent row is a plain-list row, any search text hides it so it does not sit above the matching rooms. So: typing the agent's
  # visible name leaves no agent row (the search summary names the query, proving the filter is applied), and with the search cleared the
  # row is back and opens.
  agent_fresh search agent_search
  aname="$(printf '%s\n' "$text" | grep -Eim1 "$(agent_entry_needle)" | sed 's/[[:space:]]*$//')"
  [ -n "$aname" ] || fail agent_search "the agent entry's visible name is not in the chat list"
  search_field_act || fail agent_search "room search field: $sem_why"
  sleep 1; wl_input key ctrl+a; printf '%s' "$aname" | wl_input type; sleep 2
  wait_text agent-search-typed agent_search "(match|соответству).*$(re_escape "$aname")" 20 || fail agent_search "the search summary for '$aname' is not shown: the search was not applied"
  printf '%s' "$text" | grep -Eq "$(agent_entry_needle)" && fail agent_search "the agent row is still listed while searching for '$aname' (the app hides it by design)"
  wl_input key ctrl+a; wl_input key BackSpace; sleep 2
  wait_text agent-search-cleared agent_search "$(agent_entry_needle)" 20 || fail agent_search "the agent row is not back in the chat list after the search is cleared"
  agent_open_chat agent_search agent-search-open
  step agent_search "search for '$aname' hides the agent row by design (summary shows the query); with the search cleared the row is back and opens the agent chat"
  agent_stub_stop
fi

# purpose: The value of NAME from the keys file (WL_AGENT_KEYS_FILE, NAME=value lines) on stdout, nothing else; rc 1 when absent.
#   It only ever travels through a pipe into wl_input's stdin: never an argv, a log, a table row.
agent_key_from_file() { local l; l="$(grep -m1 -- "^$1=" "$WL_AGENT_KEYS_FILE")" || return 1; printf '%s' "${l#*=}"; }
# purpose: The optional leg on real free models. Off unless WL_AGENT_KEYS_FILE names a readable file AND the spec has entries
#   (tool/scenario/agent_free_models.json: a list of {"provider","title","model","env"}; env is the NAME of a line in the keys file).
#   For each entry: key into that provider's row, chip -> provider -> model, one message, the reply shown. With the file absent
#   nothing runs and the table says nothing about it. The reply cannot be a fixed text: the message asks the model to repeat a token,
#   and the token must appear in at least two tree lines (the message and the reply).
agent_free_steps() {
  [ "$agent_on" = 1 ] && [ -n "${WL_AGENT_KEYS_FILE:-}" ] && [ -r "$WL_AGENT_KEYS_FILE" ] || return 0
  local spec="${WL_AGENT_FREE_SPEC:-$here/../scenario/agent_free_models.json}" prov title model envn st tok i n
  while IFS=$'\t' read -r -u 3 prov title model envn; do
    [ -n "$prov" ] || continue
    st="agent_free_$prov"; tok="AGENT-OK-$run-$prov"
    agent_key_from_file "$envn" >/dev/null || fail "$st" "the keys file has no line named $envn"
    agent_fresh "f-$prov" "$st"
    agent_open_settings "$st" "agent-f-$prov"
    media_sem_act "agent free row" "^$(re_escape "$title")" || fail "$st" "provider row $title: $sem_why"
    wait_text "agent-f-$prov-row" "$st" "$(key_field_needle)" 10 || fail "$st" "provider row did not open its key field"
    media_sem_act "agent free key field" "$(key_field_needle)" || fail "$st" "key field: $sem_why"
    sleep 0.5; agent_key_from_file "$envn" | agent_type_stdin
    media_sem_act "agent free key save" "$(key_save_needle)" || fail "$st" "Save key button: $sem_why"
    wait_text "agent-f-$prov-saved" "$st" "$(key_saved_needle)" 15 || fail "$st" "the key of $prov was not accepted for saving"
    agent_fresh "f-$prov-chat" "$st"
    agent_open_chat "$st" "agent-f-$prov-chat-open"
    media_sem_act "agent model chip" "$(chip_any_needle)" || fail "$st" "model chip: $sem_why"
    wait_text "agent-f-$prov-picker" "$st" "$(model_dialog_needle)" 20 || fail "$st" "model picker not shown"
    if ! printf '%s' "$text" | grep -Eqi "^$(re_escape "$title")( |$)"; then
      media_sem_act "agent provider select" "^custom \\(openai-compatible\\)( \\($(l10n_re agentProviderNoKey)\\))?\$" || fail "$st" "provider menu: $sem_why"
      media_sem_act "agent provider option" "^$(re_escape "$title")( \\($(l10n_re agentProviderNoKey)\\))?\$" || fail "$st" "provider option $title: $sem_why"
    fi
    agent_choose_model "$st" "f-$prov" "$model"
    agent_send "$st" "Reply with exactly this token and nothing else: $tok"
    n=0
    for i in $(seq 30); do
      shot "agent-f-$prov-reply" "$st"; text="$(sem_text)"
      n="$(printf '%s\n' "$text" | grep -ci -- "$tok")"
      [ "$n" -ge 2 ] && break
      sleep 3
    done
    [ "$n" -ge 2 ] || fail "$st" "no reply carrying $tok within the wait (token in $n tree lines, need the message and the reply)"
    printf '%s' "$text" | grep -Eq "$(l10n_re --first-sentence agentErrorBadKey agentErrorNetwork agentErrorEmpty)|$(l10n_re agentErrorHttp)" && fail "$st" "an agent error text is shown instead of a reply"
    step "$st" "model $model of $prov answered with the requested token; key came from the keys file by name (never logged)"
  done 3< <(python3 -I -c '
import json, sys
for e in json.load(open(sys.argv[1])):
    print("\t".join([e["provider"], e["title"], e["model"], e["env"]]))' "$spec")
}
agent_free_steps

# agent_return: back in the room chat, as the outage steps below expect
if [ "$agent_on" = 1 ]; then
  agent_fresh return agent_return
  search_field_act || fail agent_return "room search field: $sem_why"
  sleep 1; wl_input key ctrl+a; printf '%s' "$room" | wl_input type; sleep 2
  wait_text agent-return-search agent_return "$room_re" || fail agent_return "room $room not in the list after the agent steps"
  for i in 1 2 3; do
    media_sem_act "room row" "$room" || { sleep 3; continue; }
    wait_text agent-return-chat agent_return "$ma && $mb" 12 bubbles && break
  done
  printf '%s' "$text" | grep -q "$mb" || fail agent_return "the room chat is not open again after the agent steps"
  step agent_return "room chat open again after the agent steps (the outage steps start from it)"
fi

# ---- 8 server outage and recovery ----
hs_stopped=1
"$WL_HS_DIR/stop.sh" >>"$log" 2>&1 || fail net_down "server stopped by stop.sh"
hs_up && fail net_down "server no longer answers after stop.sh"
gone="$(hs_wait_gone)" || fail net_down "server process gone after stop.sh: $gone"
t=$SECONDS
while :; do
  # the tree is asked (the offline banner / snackbar is a Text node); the frame is evidence only. No tree = the step fails.
  shot 11-net-down net_down; sem_has "$offline_re"; src=$?
  [ "$src" = 2 ] && fail net_down "$sem_why"
  text="$(sem_text)"
  say "offline poll: ${text:0:300}"
  [ "$src" = 0 ] && break
  [ $((SECONDS - t)) -ge "$net_wait" ] && fail net_down "app shows a no-network state (regex: $offline_re)"
  sleep 4
done
step net_down "server stopped; app shows: $(printf '%s' "$text" | grep -Eo -- "$offline_re" | head -1)"
hs_start_wait net_up
t=$SECONDS
while :; do
  shot 12-net-up net_up
  # A stays in the chat here, where there is no "synchronized" label (that is the list footer):
  # the no-network marker net_down saw must be gone from a frame that is still the chat (composer)
  # or the list (synchronized); send_after/recv_after then prove sync through the server.
  # asked of the tree, no frame: the no-network text must be gone AND the sync / composer text must be there
  sem_has "$offline_re"; off=$?
  [ "$off" = 2 ] && fail net_up "$sem_why"
  if [ "$off" = 1 ]; then
    sem_has "$(l10n_re chatListSyncedStatusAt chatInputMessageHint)"; src=$?
    [ "$src" = 2 ] && fail net_up "$sem_why"
    [ "$src" = 0 ] && break
  fi
  [ $((SECONDS - t)) -ge "$net_wait" ] && fail net_up "app back to the synchronized state after the server returned ($([ "$off" = 0 ] && echo "no-network still matched: ${sem_hits:-?}" || echo "no synchronized/composer text"))"
  sleep 4
done
be="$(peer enc "$tokB" "$rid")" || fail net_up "side B's session survived the server restart (a restart without a fixed token secret ends every session): $be"
step net_up "server back; app no longer shows the no-network state; B's session survived the restart"
sleep "${WL_UP_SETTLE:-0}"   # seconds the app is given after it reports itself synchronized
mr="$EXP_TEXT_NET_PHONE_TEXT"
send_a "$mr" send_after
shot 13-send-after send_after
fw="$(peer wait "$tokB" "$rid" "$mr" "$EXP_WAIT_NET_PHONE_AFTER_PEER_WAIT" "bc_lin_$ua")" || fail send_after "B received A's message sent after the outage: $fw"
step send_after "B read A's message after the outage ($fw)"
mn="$EXP_TEXT_NET_PEER_TEXT"
peer send "$tokB" "$rid" "$mn" >>"$log" 2>&1 || fail recv_after "side B sent a message after the outage"
wait_text 14-recv-after recv_after "$mn" "$EXP_WAIT_NET_PEER_AFTER_WAIT" bubbles || fail recv_after "B's message after the outage shown in A's chat"
step recv_after "A's chat shows B's message sent after the outage"

# ---- media (on unless WL_MEDIA=0): receive direction, then send direction ----
media_recv_steps
media_send_steps
media_send_large_steps
media_offline_steps

# ---- finish: stop what this run started, then the shared leftover check ----
left="$(teardown_pids "$pids")" || fail teardown "all processes of this run stopped (alive: $left)"
pids=""
lo_end="$(lo_check "$(date +%s)")"
new=""
for p in $(lo_pids "$lo_end"); do case " $base_pids " in *" $p "*) ;; *) new="$new $p" ;; esac; done
[ -z "$new" ] || fail leftover_end "processes not in the start baseline:$new ($lo_end)"
steps_row "$table" leftover_end OK "" "no new leftover; $lo_end"
done_flag=1
verdict_printed=1
wl_total_line "$table" "$repo" | tee -a "$log"
printf 'SCENARIO: OK steps=%s table=%s\n' "$steps" "$table"
