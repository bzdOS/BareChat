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
#   by B and the table says so; encrypted two-party exchange is covered by stand_scenario.sh.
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
#   WL_RUN_ID (names this run's room), WL_PEER_CMD, WL_ACCOUNTS_CMD, WL_LEFTOVER_CHECK (test hooks), WL_WAIT_PCT (test only).
#   Output: `SCENARIO: OK steps=N table=<file>` or `SCENARIO: FAIL step=<name> table=<file>`.
# END_WL_SCENARIO
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
# shellcheck source=stand_wl.sh
. "$here/stand_wl.sh"
# shellcheck source=stand_lib.sh
. "$here/stand_lib.sh"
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
trap 'exit 130' INT
trap 'exit 143' TERM
trap cleanup EXIT

# purpose: Mask logins in a step note: a Matrix user id (@name:server) or a bc_/be_ test login becomes one fixed token, so a published table or log carries none.
#   input: $1 text. output: the text with <login> in place of each login.
mask_logins() {
  printf '%s' "$1" | sed -E "s/@[A-Za-z0-9._=\/-]+:[A-Za-z0-9.:-]+/<login>/g; s/b[ce]_[a-z]+_[a-z0-9]+/<login>/g"
}

# purpose: End the run with the one failure line. input: $1 step, $2 reason. sideEffects: exits 1.
fail() {
  local why; why="$(mask_logins "${2:-step did not complete}")"
  steps_row "$table" "$1" FAIL "$last_frame" "$why"
  say "FAIL $1 ${2:+$why}"
  printf 'SCENARIO: FAIL step=%s table=%s\n' "$1" "$table"; exit 1
}
# purpose: Count a step that has a frame of its own. input: $1 name, $2 evidence text.
step() {
  frame_fresh "$last_frame" "$prev_frame" || fail "$1" "no frame of its own for the step"
  local note; note="$(mask_logins "${2:-}")"
  steps=$((steps + 1)); say "OK $1: $note"
  steps_row "$table" "$1" OK "$last_frame" "$note"; prev_frame="$last_frame"
}
# purpose: One frame into $out/<name>.png; fails the step if grim gave none.
shot() { last_frame=""; wl_frame "$out/$1.png" 2>>"$log" && [ -s "$out/$1.png" ] || fail "$2" "no frame could be taken"; last_frame="$out/$1.png"; }
# purpose: Lower-cased text of a frame (Russian and English). input: $1 png.
# Sparse-text OCR of the whole frame skips list rows under the filter chips, so the lower
# 65% is read a second time with the sparse mode that reads list rows. The page mode (psm 3)
# is read too, and the header strip (4-14% of the height) with the block mode: on some
# tesseract builds full-frame segmentation returns next to nothing for a short header on an
# almost empty frame (the first-sync chat list), the strip read is stable there.
ocr() {
  local h; h="$(identify -format '%h' "$1")"
  { magick "$1" -colorspace Gray -resize 200% "$out/.ocr.png" && tesseract "$out/.ocr.png" - -l rus+eng --psm 11 2>/dev/null
    magick "$1" -colorspace Gray -resize 200% "$out/.ocr.png" && tesseract "$out/.ocr.png" - -l rus+eng --psm 3 2>/dev/null
    magick "$1" -crop "x$((h * 10 / 100))+0+$((h * 4 / 100))" +repage -colorspace Gray -resize 300% "$out/.ocr.png" &&
      tesseract "$out/.ocr.png" - -l rus+eng --psm 6 2>/dev/null
    magick "$1" -crop "x$((h * 65 / 100))+0+$((h * 35 / 100))" +repage -colorspace Gray -resize 200% "$out/.ocr.png" &&
      tesseract "$out/.ocr.png" - -l rus+eng --psm 12 2>/dev/null
    # unscaled grey pass: the 200% passes lose the search placeholder on some frames
    magick "$1" -colorspace Gray "$out/.ocr.png" && tesseract "$out/.ocr.png" - -l rus+eng --psm 11 2>/dev/null; } |
    python3 -c 'import sys; print(" ".join(sys.stdin.read().split()).lower())'
}
# purpose: Lower-cased text of the grey notice box under the chat header (the «Эта комната не защищена
#   сквозным шифрованием» banner). input: $1 png. Whole-frame OCR misses this small box and tesseract
#   reads a band only when it is tight around it, so the box is located first: pixels of the box grey
#   (#E2E2E2) are masked, squeezed to one column, and the first run of >= 30 rows in the upper 60% of
#   the frame is cropped (full width, no margin) and read with the block mode. No box: prints nothing.
plain_banner_text() {
  local h y0 y1 t="${out:-.}/.banner.png"; h="$(identify -format '%h' "$1")"
  read -r y0 y1 <<<"$(magick "$1" -fuzz 1% -fill white -opaque '#E2E2E2' -fill black +opaque white -colorspace Gray \
      -scale "1x${h}!" -depth 8 txt:/dev/stdout 2>/dev/null |
    awk -F'[,: ]+' -v lim="$((h * 60 / 100))" 'NR>1 && $2 < lim { v = substr($0, index($0, "gray(") + 5) + 0
      if (v > 60) { if (s == "") s = $2; e = $2; next }
      if (s != "" && e - s >= 29) { print s, e; exit } s = "" }')"
  [ -n "$y1" ] || return 0
  # exactly the box rows, read bare and with a box-grey border: tesseract is sensitive to a few rows of the
  # lighter page colour around the box (84 rows read nothing, 72 read the line), so no margin is added
  { magick "$1" -crop "x$((y1 - y0 + 1))+0+$y0" +repage -colorspace Gray -resize 300% "$t" &&
      tesseract "$t" - -l rus+eng --psm 6 2>/dev/null
    magick "$t" -bordercolor '#E2E2E2' -border 30 "$t" && tesseract "$t" - -l rus+eng --psm 6 2>/dev/null; } |
    python3 -c 'import sys; print(" ".join(sys.stdin.read().split()).lower())'
}
# purpose: Lower-cased text of the incoming chat bubbles (grey #E2E2E2 boxes) of a frame. input: $1 png.
#   Whole-frame OCR does not read a bubble on the wide (952 px) lite frame, and tesseract reads a box only
#   when the crop is tight around it. So the grey is masked, squeezed to one column, and every run of >= 20
#   rows between 20% of the height (below the notice banner, which has the same grey) and 95% (the composer
#   field, same grey, is the lowest run) is a bubble row band; its columns are found the same way, the box
#   is cropped bare (no margin) and read with the block mode. No bubble: prints nothing.
bubble_text() {
  local h w y0 y1 x0 x1 t="${out:-.}/.bubble.png" m="-alpha off -fuzz 1% -fill white -opaque #E2E2E2 -fill black +opaque white -colorspace Gray"
  h="$(identify -format '%h' "$1")"; w="$(identify -format '%w' "$1")"
  local bands; bands="$(magick "$1" $m -scale "1x${h}!" -depth 8 txt:/dev/stdout 2>/dev/null |
    awk -F'[,: ]+' -v lo="$((h * 20 / 100))" -v hi="$((h * 95 / 100))" 'NR>1 && $2 >= lo && $2 < hi { v = substr($0, index($0, "gray(") + 5) + 0
      if (v > 12) { if (s == "") s = $2; e = $2; next }
      if (s != "" && e - s >= 19) print s, e; s = "" }
      END { if (s != "" && e - s >= 19) print s, e }')"
  while read -r y0 y1; do
    [ -n "$y1" ] || continue
    read -r x0 x1 <<<"$(magick "$1" -crop "x$((y1 - y0 + 1))+0+$y0" +repage $m -scale "${w}x1!" -depth 8 txt:/dev/stdout 2>/dev/null |
      awk -F'[,: ]+' 'NR>1 { v = substr($0, index($0, "gray(") + 5) + 0
        if (v > 120) { if (a == "") a = $1; b = $1 } } END { print a, b }')"
    [ -n "$x1" ] && [ $((x1 - x0)) -ge 30 ] || continue
    magick "$1" -crop "$((x1 - x0 + 1))x$((y1 - y0 + 1))+$x0+$y0" +repage -colorspace Gray -resize 300% "$t" &&
      tesseract "$t" - -l rus+eng --psm 6 2>/dev/null
  done <<<"$bands" |
    python3 -c 'import sys; print(" ".join(sys.stdin.read().split()).lower())'
}
# purpose: Lower-cased text typed into the composer field of a frame. input: $1 png. Whole-frame OCR does
#   not read the composer text on the wide (952 px) lite frame. The composer is the LOWEST grey run (same
#   row scan as bubble_text), but its grey is #E2E2E2 when idle and a darker #D9D9D9 when focused, so the
#   mask takes both (each at fuzz 1%; the page #F9F9F9 and the footer line #EEEEEE stay out). The
#   run's rows and the field's columns are cropped bare, scaled 300% and read with the block mode.
#   No grey run in the lower 70%: prints nothing (callers fall back to whole-frame OCR).
composer_text() {
  local h w y0 y1 x0 x1 t="${out:-.}/.composer.png" m="-alpha off -fuzz 1% -fill white -opaque #E2E2E2 -opaque #D9D9D9 -fill black +opaque white -colorspace Gray"
  h="$(identify -format '%h' "$1")"; w="$(identify -format '%w' "$1")"
  read -r y0 y1 <<<"$(magick "$1" $m -scale "1x${h}!" -depth 8 txt:/dev/stdout 2>/dev/null |
    awk -F'[,: ]+' -v lo="$((h * 70 / 100))" 'NR>1 && $2 >= lo { v = substr($0, index($0, "gray(") + 5) + 0
      if (v > 12) { if (s == "") s = $2; e = $2; next }
      if (s != "" && e - s >= 19) { rs = s; re = e } s = "" }
      END { if (s != "" && e - s >= 19) { rs = s; re = e } if (rs != "") print rs, re }')"
  [ -n "$y1" ] || return 0
  read -r x0 x1 <<<"$(magick "$1" -crop "x$((y1 - y0 + 1))+0+$y0" +repage $m -scale "${w}x1!" -depth 8 txt:/dev/stdout 2>/dev/null |
    awk -F'[,: ]+' 'NR>1 { v = substr($0, index($0, "gray(") + 5) + 0
      if (v > 120) { if (a == "") a = $1; b = $1 } } END { print a, b }')"
  [ -n "$x1" ] && [ $((x1 - x0)) -ge 30 ] || return 0
  magick "$1" -crop "$((x1 - x0 + 1))x$((y1 - y0 + 1))+$x0+$y0" +repage -colorspace Gray -resize 300% "$t" &&
    tesseract "$t" - -l rus+eng --psm 6 2>/dev/null |
    python3 -c 'import sys; print(" ".join(sys.stdin.read().split()).lower())'
}
# purpose: Text of the composer field, whole-frame OCR only when no composer region is found. input: $1 png.
# the composer read holds the typed text: OCR of the crop may split a run of digits with a space
# ("141 755"), so spaces are dropped on both sides before the substring check
composer_has() { local t="${1// /}" n="${2// /}"; case "$t" in *"$n"*) return 0 ;; esac; return 1; }
composer_read() { local c; c="$(composer_text "$1")"; if [ -n "$c" ]; then printf '%s\n' "$c"; else ocr "$1"; fi; }
# purpose: The one needle that says "the chat list is on screen": the stable prefix of the search field placeholder
#   «Поиск комнат…» (OCR merges the last letter with the ellipsis, so it reads "поиск комна"). Lower case, an ERE.
list_needle() { printf '%s' 'поиск комна'; }
# purpose: The first-sync state of the chat list: the header «Чаты (N)» / "Chats (N)" is on screen and
#   no list is (no search field), i.e. signed in and syncing, not a failure. input: $1 OCR text
#   (lower case, as ocr prints it). output: none; rc 0 if syncing, 1 if not. The "(N)" is required,
#   a bare "чаты" is not enough.
chats_syncing() {
  printf '%s' "$1" | grep -Eq '(чаты|chats) ?[(\[{]? ?[0-9]+' || return 1
  printf '%s' "$1" | grep -Eq "$(list_needle)|вход в barechat|имя пользователя" && return 1
  return 0
}
# purpose: Position of a word in a frame. input: $1 png, $2 word. output: "x y" of its centre, rc 1 if absent.
# Several OCR modes and scales are tried in turn (a single one misses a word now and then);
# for a word with a dash the part after the dash is tried too (the prefix is the unreliable part).
word_at() {
  local t="$out/.w" h r y0 mode scale needle tail
  # from 18%: below the search field (y~161 of 1051) and above the chips row (y~217); the first
  # chat-list row title (y~268, text 260-276) was cut by 25% (=262), at 35% it was cut even earlier
  h="$(identify -format '%h' "$1")"; y0=$((h * ${WORD_AT_TOP:-18} / 100))
  for mode in "12 200" "11 200" "12 300" "6 300" "11 100"; do
    set -- "$1" "$2" $mode
    magick "$1" -crop "x$((h - y0))+0+$y0" +repage -colorspace Gray -resize "$4%" "$t.png" &&
      tesseract "$t.png" "$t" -l rus+eng --psm "$3" tsv >/dev/null 2>&1
    for needle in "$2" "${2#*-}"; do
      if [ "${WORD_AT_PICK:-first}" = last ]; then
        # the LOWEST match: under a narrowed room list the digits also stand in the search field
        # and in the '1 комната соответствует' line above the row
        r="$(awk -F'\t' -v n="$(printf '%s' "$needle" | tr 'A-Z' 'a-z')" -v s="$(( $4 / 100 ))" '
          $1 == 5 && index(tolower($12), n) { x = int(($7 + $9 / 2) / s); y = int(($8 + $10 / 2) / s) }
          END { if (x != "") print x, y }' "$t.tsv")"
      else
        r="$(_tsv_hit "$t.tsv" "$needle" "$(( $4 / 100 ))" 0)"
      fi
      [ -n "$r" ] && { rm -f "$t.tsv" "$t.png"; printf '%s %s\n' "${r% *}" "$(( ${r#* } + y0 ))"; return 0; }
    done
  done
  rm -f "$t.tsv" "$t.png"; return 1
}
# purpose: Which screen a frame shows. input: $1 OCR text. output: login|list|chat|other.
screen_of() {
  case "$1" in
    *"вход в barechat"*|*"имя пользователя"*) echo login ;;
    *"$(list_needle)"*) echo list ;;
    *) echo other ;;
  esac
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
wait_text() {
  local t=$SECONDS lim=$(( ${4:-$sync_wait} * wait_pct / 100 ))
  while :; do
    shot "$1" "$2"; text="$(ocr "$last_frame")"
    # the erased stub is light italic on the own blue bubble: plain OCR is blind to it (green runs
    # burned the whole window waiting), so a stub wait also reads the own-bubble line
    case "$3" in *удалено*|*deleted*) text="$text $(g_ocr_own_text "$last_frame")" ;; esac
    # a received bubble is not read by the whole-frame OCR on the wide lite frame: read the bubble boxes too
    [ "${5:-}" = bubbles ] && text="$text $(bubble_text "$last_frame")"
    has_all "$text" "$3" && return 0
    [ $((SECONDS - t)) -ge "$lim" ] && return 1
    sleep 3
  done
}
# purpose: Left click at frame coordinates through the nested sway's own IPC (wtype has no pointer).
# input: x y. output: none; rc 1 if the IPC refused. sideEffects: cursor move, press, release.
click_at() {
  local sock; sock="$(ls "$STAND_WL_RUN"/xdg/sway-ipc.*.sock 2>/dev/null | head -1)"
  [ -n "$sock" ] || return 1
  local ox oy   # frames are cropped to the client area; pointer coordinates are of the whole output
  read -r ox oy <<<"$(wl_frame_origin)"
  swaymsg -s "$sock" seat seat0 cursor set "$(( $1 + ox ))" "$(( $2 + oy ))" >/dev/null || return 1
  sleep 0.6   # the app must see the pointer enter before the button goes down
  swaymsg -s "$sock" seat seat0 cursor press button1 >/dev/null || return 1
  sleep 0.15
  swaymsg -s "$sock" seat seat0 cursor release button1 >/dev/null
}
# the open chat: the composer's hint or the header's member count («2 участника»); the chat list has
# neither word. The hint is faint and OCR often misses it (04.12 b_to_a went red on a frame that showed
# B's message in the open chat), the header count is dark text every OCR pass reads.
chat_re='сообщение|участник'
frame_size() { identify -format '%w %h' "$1"; }

# purpose: Start the app in the profile with an unlocked, empty-password keyring on its own session
#   bus (the saved session lives in the keyring), and record every pid of it.
# input: $1 profile dir, $2 log file. output: none; appends pids to the global list.
# sideEffects: dbus-run-session, keyring daemon, app; app.pid = the app itself.
app_start() {
  local home="$1" lg="$2" drs i d
  mkdir -p "$home"; chmod 700 "$home"
  rm -f "$STAND_WL_RUN/app.pid" "$home/.keyring.pid"
  XDG_RUNTIME_DIR="$STAND_WL_RUN/xdg" WAYLAND_DISPLAY=wayland-1 HOME="$home" \
    XDG_DATA_HOME="$home/.local/share" XDG_CONFIG_HOME="$home/.config" GDK_BACKEND=wayland NO_AT_BRIDGE=1 BARECHAT_INPUT_TRACE=1 \
    setsid env -u DISPLAY dbus-run-session -- bash -c '
      printf "\n" | gnome-keyring-daemon --unlock --components=secrets >/dev/null
      for d in /proc/[0-9]*; do
        [ "$(cat "$d/comm" 2>/dev/null)" = gnome-keyring-d ] &&
          tr "\0" "\n" <"$d/environ" 2>/dev/null | grep -qxF "DBUS_SESSION_BUS_ADDRESS=$DBUS_SESSION_BUS_ADDRESS" && echo "${d#/proc/}"
      done >"$3"
      echo $$ >"$1"
      exec "$2/barechat"
    ' _ "$STAND_WL_RUN/app.pid" "$WL_BUNDLE" "$home/.keyring.pid" >"$lg" 2>&1 </dev/null &
  drs=$!
  for i in $(seq 1 40); do [ -s "$STAND_WL_RUN/app.pid" ] && break; sleep 0.5; done
  app_pids="$drs $(cat "$STAND_WL_RUN/app.pid" 2>/dev/null) $(pgrep -P "$drs" -x dbus-daemon | head -1) $(grep -E '^[0-9]+$' "$home/.keyring.pid" 2>/dev/null | head -1)"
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
wait_text 01-start-a start_a 'вход в barechat|имя пользователя' 30 || fail start_a "login form shown after start"
step start_a "login form"

# ---- 2 sign in ----
# A typed line may lose its last key; a wrong address shows as "could not reach the server"
# in the app. That is a failure of the driving, so the whole form is typed again (3 tries).
signed=0; lnote="chat list after sign-in"; lt=$SECONDS
for try in 1 2 3; do
  if [ "$try" -gt 1 ]; then
    # nothing is typed unless the login form is proven to be on screen: a password must never reach the chat composer
    if ! wait_text "02-login-a-retry$try" login_a 'вход в barechat|имя пользователя' 5; then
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
      fail login_a "sign-in left the login form but the chat list is not shown: neither the login form nor the chat list is on screen at retry $try, seen: $(printf '%s' "$text" | tr '\n' ' ' | cut -c1-120)"
    fi
    wl_input key shift+Tab; wl_input key shift+Tab
  fi
  wl_input key ctrl+a; printf '%s' "$WL_HS_URL" | wl_input type; sleep 0.5
  wl_input key Tab; wl_input key ctrl+a; printf '%s' "bc_lin_$ua" | wl_input type; sleep 0.5
  wl_input key Tab; wl_input key ctrl+a; pw_of "$ua" | tr -d '\n' | wl_input type; sleep 0.5
  wl_input key Return
  say "login attempt $try"
  wait_text 02-login-a login_a "$(list_needle)" 40 && { signed=1; break; }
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
# the app bar, above the rows word_at reads by default). The app may still hold an earlier
# run's invites until its next sync; the filter hides them.
shot 03-search-a invite_a
xy="$(WORD_AT_TOP=0 word_at "$last_frame" "комнат")" || fail invite_a "room search field found in the frame"
# shellcheck disable=SC2086
set -- $xy
click_at "$1" "$2"; sleep 1
wl_input key ctrl+a; printf '%s' "$room" | wl_input type; sleep 2
# Only this run's own room name proves the invite: the generic banner also matches an invite
# left over from an earlier run.
wait_text 03-invite-a invite_a "$room_re" || {
  case "$text" in
    *"требуют вашего внимания"*|*lite-*) fail invite_a "invite to $room not listed on A; saw foreign invites only" ;;
    *) fail invite_a "invite to $room not listed on A" ;;
  esac
}
step invite_a "invite row of $room; room state: $enc; leftover invites of A: $dec"

# ---- 4 A accepts the invite and opens the room ----
# The Accept button sits under the room's name in the row; its own small text is not
# reliably read, so the click is anchored on the name found in the frame. The proof that
# it worked is on the server: A is among the room's joined members.
xy="$(WORD_AT_TOP=20 word_at "$last_frame" "принять")" || fail join_a "Accept button found in the frame"
# shellcheck disable=SC2086
set -- $xy
click_at "$1" "$2" || fail join_a "click through the nested sway IPC"
jr="$(peer joined "$tokB" "$rid" "$mxid_a" 30)" || fail join_a "A among the joined members of the room: $jr"
# Opening the room is the oracle that the join reached the app: a chat screen has the composer.
# Observed on this build in most runs: the list keeps the invite row after the app's own Accept
# (the server has A joined and sends the join in sync); tapping the stale row opens the invite
# dialog, not the chat. Then Accept is pressed in that dialog and the room is tapped again.
# How many dialog Accepts were needed goes into the evidence, so the defect stays in the table.
dlg=0; opened=0
for i in 1 2 3 4; do
  shot 04-list-a join_a
  # the chat may have opened after an earlier tap, later than the wait: do not look for a list row then
  if ocr "$last_frame" | grep -Eq -- "$chat_re"; then opened=1; break; fi
  xy="$(WORD_AT_TOP=20 WORD_AT_PICK=last word_at "$last_frame" "$rkey")" || { sleep 5; continue; }
  # shellcheck disable=SC2086
  set -- $xy; click_at "$1" "$2"; sleep 3
  shot 05-chat-a open_a; text="$(ocr "$last_frame")"
  if printf '%s' "$text" | grep -Eq -- "$chat_re"; then opened=1; break; fi
  if printf '%s' "$text" | grep -q "room id"; then
    # the dialog is centred; its white-on-blue Accept is not read by OCR, so it is placed by fraction
    read -r w h <<<"$(frame_size "$last_frame")"
    click_at "$(( w * 65 / 100 ))" "$(( h * 58 / 100 ))"; dlg=$((dlg + 1)); sleep 6
  fi
done
[ "$opened" = 1 ] || fail open_a "chat screen (composer) shown after tapping the room (invite dialogs accepted: $dlg)"
step join_a "A joined on the server ($jr); room opened into a chat; invite-dialog Accepts needed: $dlg"
# the frame must say what the server says about encryption: this room is plain
sleep 1; shot 06-chat-room-state room_state; text="$(ocr "$last_frame") $(plain_banner_text "$last_frame")"
case "$enc" in
  plain) printf '%s' "$text" | grep -q "не защищена сквозным шифрованием" || fail room_state "frame says the room is not end-to-end encrypted (server: plain)" ;;
  encrypted*) [ "${WL_GATES:-0}" = 1 ] || fail room_state "room expected plain, server says: $enc"
    printf '%s' "$text" | grep -q "не защищена сквозным шифрованием" && fail room_state "server says $enc but the frame says the room is not encrypted" ;;
  *) fail room_state "room expected plain, server says: $enc" ;;
esac
step room_state "server ($enc) and the chat frame agree on the room's encryption"
if [ "${WL_GATES:-0}" = 1 ]; then
  # shellcheck source=wl_gates.sh
  . "$here/wl_gates.sh"
fi

# purpose: Type a line into the open chat's composer and send it with Return.
# input: $1 text, $2 step. The text is read back from a frame before Return (a key may be lost).
# output: none. sideEffects: click, typing, Return; fails the step if the text never showed.
send_a() {
  local ok=0 w h i
  read -r w h <<<"$(frame_size "$last_frame")"
  click_at "$(( w / 2 ))" "$(( h - 35 ))" || fail "$2" "click on the composer"
  sleep 0.5
  for i in 1 2 3; do
    wl_input key ctrl+a
    printf '%s' "$1" | wl_input type; sleep 1
    shot "typed-$2" "$2"; text="$(composer_read "$last_frame")"
    composer_has "$text" "$1" && { ok=1; break; }
  done
  [ "$ok" = 1 ] || fail "$2" "typed text visible in the composer before Return"
  wl_input key Return; sleep 2
}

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

# ---- 6b A edits its message, then writes the next one ----
# Same proof as the Windows scenario's edit step: the edit box is opened by a key (Up, no click),
# " v1" is appended so the box is proven to hold the old text, Return sends, A's chat shows the
# edited text, and the server has a NEW event of A. Then the next message must arrive as an event of
# its own (not an m.replace edit of the edited one: an app that stays in edit mode would do that).
me="to-edit-$run"; mx="after-edit-$run"
send_a "$me" edit_send
fw="$(peer wait "$tokB" "$rid" "$me" 40 "bc_lin_$ua")" || fail edit_send "B received the message to be edited: $fw"
known="$(peer ids "$tokB" "$rid" "bc_lin_$ua")" || fail edit "A's event ids read from the server: $known"
known="${known#ids=}"
wl_input key Up; sleep 1
ok=0
for i in 1 2 3; do
  printf '%s' " v1" | wl_input type; sleep 1
  shot 08c-edit-typed edit; text="$(composer_read "$last_frame")"
  case "$text" in *"$me v1"*) ok=1; break ;; esac
done
[ "$ok" = 1 ] || fail edit "the edit box holds the old text with ' v1' appended before Return"
wl_input key Return; sleep 2
wait_text 08d-edit-a edit "$me v1" || fail edit "the edited text is not shown"
ne="$(peer ids "$tokB" "$rid" "bc_lin_$ua")" || fail edit "A's event ids read after the edit: $ne"
ne="${ne#ids=}"
[ "$ne" != "$known" ] || fail edit "the edit did not arrive in the room: no new event of A in it"
step edit "A's chat shows '$me v1'; the server has a new event of A for the edit"
send_a "$mx" next_after_edit
nw="$(peer newmsg "$tokB" "$rid" "$mx" 40 "bc_lin_$ua" "$ne")" || fail next_after_edit "the next message arrived as an event of its own: $nw"
wait_text 08e-next-a next_after_edit "$me v1 && $mx" || fail next_after_edit "A's chat shows the edited message and the next one as separate messages"
step next_after_edit "the next message is a separate new event ($nw), the edited one is still shown"

# ---- 7 restart A with its saved session ----
app_stop
app_start "$homeA" "$out/app-a2.log"
wl_wait_first_frame "$out/app-a2.log" 90 2>>"$log" || fail restart_a "first frame of the restarted app"
wait_text 09-restart-a restart_a "$(list_needle)" 60 || fail restart_a "chat list shown after restart"
printf '%s' "$text" | grep -Eq 'вход в barechat|имя пользователя' && fail restart_a "sign-in form shown after restart"
# The room is waited for, not looked up once: the list can paint before the room does. A room that
# shows only after waiting is a finding of its own (a room joined just before quitting is missing
# from the restored cache), so the delay goes into the step note and is never hidden.
# A's fixed account keeps old rooms with unread messages, and the list puts unread rooms above this
# (already read) room by design, so the room is looked up through the list's search field.
xy="$(WORD_AT_TOP=0 word_at "$last_frame" "комнат")" || fail restart_a "room search field found in the frame after restart"
# shellcheck disable=SC2086
set -- $xy
rt=$SECONDS; rlim=$(( sync_wait * wait_pct / 100 ))
click_at "$1" "$2"; sleep 1
wl_input key ctrl+a; printf '%s' "$room" | wl_input type; sleep 2
shot 09-restart-a restart_a
until xy="$(WORD_AT_TOP=20 WORD_AT_PICK=last word_at "$last_frame" "$rkey")"; do
  [ $((SECONDS - rt)) -ge "$rlim" ] && fail restart_a "room $room in the list after restart, not shown within $((SECONDS - rt))s"
  sleep 3; shot 09-restart-a restart_a
done
rdelay=$((SECONDS - rt))
if [ "$rdelay" -gt 0 ]; then rnote="room shown after ${rdelay}s, found through search"; else rnote="room shown on the first frame, found through search"; fi
step restart_a "list with $room shown after restart, no sign-in form; $rnote"
# the row is tapped until the chat screen is up (a list row shows the last message too, so the
# text alone would prove nothing); the first tap after a restart is sometimes not taken
for i in 1 2 3; do
  # shellcheck disable=SC2086
  set -- $xy; click_at "$1" "$2"
  wait_text 10-restart-chat restart_chat "$ma && $mb" 12 bubbles && break
  shot 09b-restart-list restart_chat; xy="$(WORD_AT_TOP=20 WORD_AT_PICK=last word_at "$last_frame" "$rkey")" || true
done
printf '%s' "$text" | grep -q "$ma" || fail restart_chat "A's own message shown in the chat after restart"
printf '%s' "$text" | grep -q "$mb" || fail restart_chat "B's message shown in the chat after restart"
step restart_chat "both messages shown after restart"

# ---- 8 server outage and recovery ----
hs_stopped=1
"$WL_HS_DIR/stop.sh" >>"$log" 2>&1 || fail net_down "server stopped by stop.sh"
hs_up && fail net_down "server no longer answers after stop.sh"
t=$SECONDS
while :; do
  shot 11-net-down net_down; text="$(ocr "$last_frame")"
  say "offline poll: ${text:0:300}"
  printf '%s' "$text" | grep -Eq -- "$offline_re" && break
  [ $((SECONDS - t)) -ge "$net_wait" ] && fail net_down "app shows a no-network state (regex: $offline_re)"
  sleep 4
done
step net_down "server stopped; app shows: $(printf '%s' "$text" | grep -Eo -- "$offline_re" | head -1)"
# same rule as the pre-run gate: a nonzero rc from start.sh (its own short wait expired) is not
# fatal while the server may still bind; the run fails only if it is not answering after 30 s
if hs_start >>"$log" 2>&1; then src=0; else src=$?; fi
hs_stopped=0
t=$SECONDS
until hs_up; do [ $((SECONDS - t)) -ge 30 ] && fail net_up "server answers after start.sh: start.sh rc=$src, $(hs_state)"; sleep 1; done
t=$SECONDS
while :; do
  shot 12-net-up net_up; text="$(ocr "$last_frame")"
  # A stays in the chat here, where there is no "synchronized" label (that is the list footer):
  # the no-network marker net_down saw must be gone from a frame that is still the chat (composer)
  # or the list (synchronized); send_after/recv_after then prove sync through the server.
  if ! printf '%s' "$text" | grep -Eq -- "$offline_re" && printf '%s' "$text" | grep -Eq "синхронизировано|сообщение"; then break; fi
  [ $((SECONDS - t)) -ge "$net_wait" ] && fail net_up "app back to the synchronized state after the server returned"
  sleep 4
done
be="$(peer enc "$tokB" "$rid")" || fail net_up "side B's session survived the server restart (a restart without a fixed token secret ends every session): $be"
step net_up "server back; app no longer shows the no-network state; B's session survived the restart"
sleep "${WL_UP_SETTLE:-0}"   # seconds the app is given after it reports itself synchronized
mr="after-outage-a-$run"
send_a "$mr" send_after
shot 13-send-after send_after
fw="$(peer wait "$tokB" "$rid" "$mr" 60 "bc_lin_$ua")" || fail send_after "B received A's message sent after the outage: $fw"
step send_after "B read A's message after the outage ($fw)"
mn="after-outage-b-$run"
peer send "$tokB" "$rid" "$mn" >>"$log" 2>&1 || fail recv_after "side B sent a message after the outage"
wait_text 14-recv-after recv_after "$mn" 60 bubbles || fail recv_after "B's message after the outage shown in A's chat"
step recv_after "A's chat shows B's message sent after the outage"

# ---- finish: stop what this run started, then the shared leftover check ----
left="$(teardown_pids "$pids")" || fail teardown "all processes of this run stopped (alive: $left)"
pids=""
lo_end="$(lo_check "$(date +%s)")"
new=""
for p in $(lo_pids "$lo_end"); do case " $base_pids " in *" $p "*) ;; *) new="$new $p" ;; esac; done
[ -z "$new" ] || fail leftover_end "processes not in the start baseline:$new ($lo_end)"
steps_row "$table" leftover_end OK "" "no new leftover; $lo_end"
done_flag=1
printf 'SCENARIO: OK steps=%s table=%s\n' "$steps" "$table"
