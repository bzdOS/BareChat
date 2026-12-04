# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_WL_GATES_LIB
# purpose: The verdict functions of the gate blocks (wl_gates.sh), with no I/O, so that an offline
#   test can feed them the lines a live run produces.
# intent: Verdicts are GREEN, RED (the product shows the defect) or BLOCKED (the precondition for
#   judging is missing); an unreadable input is BLOCKED, never GREEN.
# context: Sourced by wl_gates.sh and test_wl_gates.sh.
# END_WL_GATES_LIB

# ---------- pure verdicts (offline-testable, no I/O) ----------

# purpose: Judge the wire evidence of one reaction. input: $1 raw line before, $2 raw line after
#   (as `wl_peer.py raw` prints). output: "GREEN|RED|BLOCKED: reason" on stdout.
g_wire_verdict() {
  local f='s/.*plain_reactions=\([0-9]*\) encrypted_from_sender=\([0-9]*\) redactions_from_sender=\([0-9]*\).*/\1 \2 \3/'
  case "$1$2" in *"raw ok"*"raw ok"*) ;; *) echo "BLOCKED: raw /messages not read ($1 / $2)"; return ;; esac
  local b a; b="$(printf '%s' "$1" | sed "$f")"; a="$(printf '%s' "$2" | sed "$f")"
  set -- $b $a
  local pr=$(( $4 - $1 )) en=$(( $5 - $2 ))
  if [ "$pr" -gt 0 ]; then echo "RED: reaction left the app as cleartext m.reaction ($pr new) in an encrypted room"; return; fi
  if [ "$en" -lt 1 ]; then echo "BLOCKED: no new event from A reached the server (the click did not react)"; return; fi
  echo "GREEN: plain_reactions_new=0 encrypted_new=$en"
}

# purpose: Judge the message counter of the chat header before and after a reaction.
# input: $1 count before, $2 count after (integers or empty). output: verdict line.
g_count_verdict() {
  [ -n "$1" ] && [ -n "$2" ] || { echo "BLOCKED: header message count not read (before='$1' after='$2')"; return; }
  [ "$2" -gt "$1" ] && { echo "RED: message count grew from $1 to $2 after a reaction (an own bubble of the reaction)"; return; }
  [ "$2" -eq "$1" ] && echo "GREEN: message count $1 unchanged" || echo "RED: message count fell from $1 to $2"
}

# purpose: Judge the chat-list row of the encrypted room after a restart.
# input: $1 OCR text of the list frame (lower case), $2 last message token. output: verdict line.
g_preview_verdict() {
  case "$1" in *"пока нет сообщений"*|*"no messages yet"*) echo "RED: row shows the no-messages placeholder instead of the last message"; return ;; esac
  case "$1" in *"$2"*) echo "GREEN: row shows the last message $2" ;; *) echo "BLOCKED: neither the last message nor the placeholder found in the list text" ;; esac
}

# purpose: Classify the line typed into a composer. input: $1 composer text read by OCR (lower
#   case), $2 optional: the character count the app itself shows above the composer ("12 символов").
# output: ok | truncated | lost (placeholder, nothing typed) | extra | unread. The app's own count wins over OCR of the text (a snackbar
#   can cover the composer); the expected line is "hello from B", 12 characters. Without a count,
#   Cyrillic letters the rus+eng OCR returns for the Latin ones are mapped before matching (it
#   reads the trailing B as В — the same mapping as the Windows scenario's _CONFUSABLES); the
#   placeholder check runs on the unmapped text, because the mapping also touches "сообщение".
g_typed_class() {
  local t pair
  case "${2:-}" in
    ''|*[!0-9]*) ;;
    0) echo unread; return ;;
    12) echo ok; return ;;
    *) [ "$2" -lt 12 ] && echo truncated || echo extra; return ;;
  esac
  t="$1"
  for pair in в:b а:a е:e о:o р:p с:c х:x н:h т:t к:k м:m; do t="${t//${pair%:*}/${pair#*:}}"; done
  case "$t" in *"hello from b"*) echo ok; return ;; esac
  # OCR often reads the space before the last letter as a letter ("fromsb"), so up to 2 characters are allowed
  printf '%s' "$t" | grep -Eq 'he[l1i]{2}o fr[o0]m.{0,2}[b8]' && { echo ok; return; }
  # no count line: the composer shows its placeholder when nothing at all was typed
  case "$1" in *"сообщение..."*|*"message..."*) echo lost; return ;; esac
  [ -n "$(printf '%s' "$1" | tr -d ' ')" ] && echo truncated || echo unread
}

# purpose: The length of the composer text as the client itself reported it after typing began.
#   input: $1 app log, $2 epoch ms the typing began. output: the len of the LAST
#   "INPUTTRACE <ms> in TextInputClient.updateEditingState ... len=<n>" line with ms >= $2; nothing
#   when there is no such line or the log has no INPUTTRACE line at all (no trace, nothing to ask).
g_app_composer_len() {
  [ -r "${1:-}" ] || return 0
  awk -v since="${2:-0}" '$1 == "INPUTTRACE" && $3 == "in" && $4 == "TextInputClient.updateEditingState" && $2 + 0 >= since + 0 {
    for (i = 5; i <= NF; i++) if ($i ~ /^len=[0-9]+$/) v = substr($i, 5)
  } END { if (v != "") print v }' "$1"
}

# purpose: How many hardware key events REACHED the app's Dart side since a moment (the INPUTTRACE
#   "key" lines, see lib/barechat/devtools/input_trace.dart). input: $1 app log, $2 epoch ms the
#   typing began. output: the count; 0 when the log is unreadable or no key line followed. This is
#   the delivery probe: keys counted here entered the app process, keys not counted here never did,
#   whatever wtype's exit code said.
g_app_keys_since() {
  [ -r "${1:-}" ] || { echo 0; return; }
  awk -v since="${2:-0}" '$1 == "INPUTTRACE" && $3 == "key" && $2 + 0 >= since + 0 { n++ }
    END { print n + 0 }' "$1"
}

# purpose: The class of a typed line judged by the client's own composer length; the frame is only
#   evidence. input: $1 app length (empty: no edit since typing began; "notrace": the log has no
#   input trace), $2 the class the frame gave (g_typed_class). output: ok (12) | truncated (1..11) |
#   extra (>12) | lost (empty or 0); with notrace the frame class unchanged.
g_app_line_class() {
  case "${1:-}" in
    notrace) echo "${2:-unread}"; return ;;
    '') echo lost; return ;;
    *[!0-9]*) echo "${2:-unread}"; return ;;
    0) echo lost; return ;;
    12) echo ok ;;
    *) [ "$1" -lt 12 ] && echo truncated || echo extra ;;
  esac
}

# purpose: Verdict for one set of the R repeats: GREEN when every repeat typed the whole line, RED
#   naming the missed count otherwise (the set must color the scenario, see r_finish_row).
#   input: $1 ok count, $2 n (configured repeats). output: "GREEN" | "RED: k/n lines did not land whole".
g_repeat_verdict() {
  if [ -n "${1:-}" ] && [ "$1" -eq "$2" ] 2>/dev/null; then echo GREEN
  elif [ "${1:-0}" -eq "${1:-0}" ] 2>/dev/null && [ "${2:-}" -eq "${2:-}" ] 2>/dev/null; then
    echo "RED: $(( ${2:-0} - ${1:-0} ))/$2 lines did not land whole"
  else echo "RED: ${1:-0}/$2 lines did not land whole"; fi
}

# ---------- reaction chip: judged on the frame itself (needs magick, tesseract, python3) ----------

# purpose: Lower-case OCR text of a frame region. input: $1 png, $2 optional crop WxH+X+Y, $3 psm (default 11).
g_ocr_text() {
  local t; t="$(mktemp -d)"
  magick "$1${2:+[$2]}" +repage -colorspace Gray -resize 250% "$t/a.png" &&
    tesseract "$t/a.png" - -l rus+eng --psm "${3:-11}" 2>/dev/null | python3 -c 'import sys; print(" ".join(sys.stdin.read().split()).lower())'
  rm -rf "$t"
}
# purpose: Lower-case OCR text of the light text inside own (blue) bubbles of a frame. Plain OCR does not
#   read light italic text on blue; here the blue areas (closed over their text) are the mask, inside it
#   the light pixels become black text, everything outside the mask is white, and the composite is cropped
#   to the mask's bounding box before reading. The crop is read in the block mode (psm 6) and the sparse
#   mode (psm 11), one output line per mode: on a nearly empty page the block mode misses a lone stub line
#   or splits its words ("сообщ ение"), the sparse mode reads it.
# input: $1 png. output: one line per mode.
g_ocr_own_text() {
  local t p box; t="$(mktemp -d)"
  magick "$1" -fuzz 25% -fill white -opaque '#245ca5' -fuzz 0 -fill black +opaque white \
    -morphology Close Disk:5 -threshold 50% "$t/m.png" &&
  magick "$1" -colorspace Gray "$t/g.png" &&
  box="$(magick "$t/m.png" -format '%@' info: 2>/dev/null)" &&
  magick \( "$t/g.png" -evaluate set 100% \) \( "$t/g.png" -threshold 75% -negate \) "$t/m.png" -composite \
    ${box:+-crop "$box" +repage} -resize 300% "$t/a.png" &&
    for p in 6 11; do tesseract "$t/a.png" - -l rus+eng --psm "$p" 2>/dev/null |
      python3 -c 'import sys; print(" ".join(sys.stdin.read().split()).lower())'; done
  rm -rf "$t"
}
# purpose: Lower-case OCR text of the chat area of a frame (from 18% down, the crop g_text_y locates
#   in): the full-frame plain read misses the lone bubble line of a quiet room on the sender frames of
#   the live run of 28.11 (no mode at 250% or 300% produced the row, the cropped read does on every
#   frame). The header with the message count stays in g_ocr_text. input: $1 png. output: one line.
g_ocr_chat_text() {
  local w h y0; h="$(identify -format %h "$1")"; w="$(identify -format %w "$1")"; y0=$(( h * 18 / 100 ))
  g_ocr_text "$1" "${w}x$(( h - y0 ))+0+$y0"
}
# purpose: Text of a frame for counting the deleted marker: plain OCR line, own-bubble lines, chat-area line.
#   input: $1 png. output: a line per read (g_deleted_marks takes the larger count of the lines).
g_ocr_marks_text() { g_ocr_text "$1"; g_ocr_own_text "$1"; g_ocr_chat_text "$1"; }
# purpose: Position of a message text on the given frame itself, in the chat area (from 18% down:
#   under the search field, the crop word_at reads frames with). input: $1 png, $2 word (a dashed word
#   is also tried by the part after the dash). output: "left y-centre"; rc 1 if absent. The earlier
#   full-frame read produced no row for the lone bubble line of a quiet room on the sender frames of
#   the live run of 28.11 (the gates judged BLOCKED notext on frames where the bubble is visible);
#   cropped, the line is the dominant text and every mode of the sequence reads it. If every magick
#   mode still misses, one last pass runs plain tesseract (psm 3) on the original PNG with no
#   ImageMagick involved: the 20:17 run of 28.11 judged BLOCKED notext on sender frames a plain read
#   shows the line on, and the same gates passed on the 20:59 run, so the magick read is marginal
#   there and the final pass must not depend on its build.
g_text_y() {
  local t h y0 mode scale needle; t="$(mktemp -d)"; h="$(identify -format %h "$1")"; y0=$(( h * 18 / 100 ))
  for mode in "12 200" "11 200" "12 300" "6 300"; do
    set -- "$1" "$2" $mode; scale=$4
    magick "$1" -crop "x$(( h - y0 ))+0+$y0" +repage -colorspace Gray -resize "$scale%" "$t/a.png" &&
      tesseract "$t/a.png" "$t/a" -l rus+eng --psm "$3" tsv >/dev/null 2>&1
    for needle in "$2" "${2#*-}"; do
      python3 - "$t/a.tsv" "$needle" "$y0" "$(( scale / 100 ))" <<'PY' && { rm -rf "$t"; return 0; }
import sys, csv
f, n, y0, s = sys.argv[1], sys.argv[2].lower(), int(sys.argv[3]), int(sys.argv[4])
for r in csv.DictReader(open(f, encoding="utf-8"), delimiter="\t", quoting=csv.QUOTE_NONE):
    t = (r.get("text") or "").lower()
    if t and n in t:
        print(int(r["left"]) // s, (int(r["top"]) + int(r["height"]) // 2) // s + y0); sys.exit(0)
sys.exit(1)
PY
    done
  done
  # one last pass with no ImageMagick at all: plain tesseract (psm 3) on the original PNG. The
  # magick read proved marginal here: the 20:17 run of 28.11 judged BLOCKED notext on sender frames
  # where the bubble is visible (a plain read shows the line on every kept frame of that run) and
  # the same gates passed on the 20:59 run of identical code.
  tesseract "$1" "$t/f" -l rus+eng --psm 3 tsv >/dev/null 2>&1 || { rm -rf "$t"; return 1; }
  for needle in "$2" "${2#*-}"; do
    python3 - "$t/f.tsv" "$needle" <<'PY' && { rm -rf "$t"; return 0; }
import sys, csv
f, n = sys.argv[1], sys.argv[2].lower()
for r in csv.DictReader(open(f, encoding="utf-8"), delimiter="\t", quoting=csv.QUOTE_NONE):
    t = (r.get("text") or "").lower()
    if t and n in t:
        print(int(r["left"]), int(r["top"]) + int(r["height"]) // 2); sys.exit(0)
sys.exit(1)
PY
  done
  rm -rf "$t"; return 1
}
# purpose: Is a reaction chip in the bubble of a message? The message text is located on THIS frame (the
#   bubble of a bottom-anchored timeline grows upward when a chip appears, so a y taken from another frame
#   points at the wrong place). Evidence 1: the label text ("Реакции", "1 reaction", "Нажмите на реакцию") read
#   below the text; evidence 2 (the label is pale on the bubble and OCR misses it, especially on the
#   right-aligned own bubble of side B): the chip's emoji is the only warm-coloured thing in the strip
#   under the message text — the bubble, its pale labels and the grey/white background are not warm, and
#   the first emoji of the hover bar is drawn in colour. Warm pixels are counted, not compared with a
#   before-frame band: the bubble grows upward, so any band taken from another frame points elsewhere.
# input: $1 png, $2 message word. output: chip | none | notext.
g_chip_state() {
  local y w h xy warm; xy="$(g_text_y "$1" "$2")" || { echo notext; return; }
  read -r _ y <<<"$xy"; read -r w h <<<"$(identify -format '%w %h' "$1")"
  case "$(g_ocr_text "$1" "${w}x130+0+$(( y > 8 ? y - 8 : 0 ))" 6)" in
    *реакци*|*reaction*|*нажмите*) echo chip; return ;; esac
  # only from the text's left edge (minus 12 px) rightwards: the peer's avatar, with its orange ring, is
  #   drawn left of the bubble and would otherwise count as a chip
  local x x0; read -r x _ <<<"$xy"; x0=$(( x > 12 ? x - 12 : 0 ))
  warm="$(magick "$1" -depth 8 -crop "$(( w - x0 ))x90+${x0}+$(( y + 12 ))" +repage txt:- 2>/dev/null | python3 -c '
import sys
n = 0
for line in sys.stdin:
    i = line.find("(")
    if i < 0:
        continue
    try:
        r, g, b = (int(float(v)) for v in line[i + 1:line.find(")", i)].split(",")[:3])
    except Exception:
        continue
    if r >= 150 and g >= 90 and b <= 140 and r - b >= 60 and g - b >= 25:
        n += 1
print(n)')"
  # the emoji alone is ~90-100 warm pixels on a live frame; the bubble and its text give 0
  [ -n "$warm" ] && [ "$warm" -ge 20 ] && echo chip || echo none
}
# purpose: Is the hover/reaction bar open on a frame, and where is its first emoji. The bar is a white pill of
#   four to five yellow emoji; a single reaction chip is ~100 yellow pixels, the bar is ~400, so the count
#   is judged against 200. Yellow means r>=235 g>=195 b<=100: the orange sender name and avatar ring
#   (g<=185 after smoothing) are not counted (128 such pixels on a bar-free frame with a looser limit).
# input: $1 png, $2 top y, $3 bottom y (default: the chat area, 12 to 93 percent). output: "x y" of the
#   first emoji (left edge + 8, mean y) with rc 0; nothing and rc 1 when no bar.
g_bar_find() {
  local h; h="$(identify -format %h "$1")"
  magick "$1" -depth 8 txt:- 2>/dev/null | python3 -c '
import sys
y0, y1 = int(sys.argv[1]), int(sys.argv[2])
n = 0; xs = []; ys = []
for line in sys.stdin:
    i = line.find("(")
    if i < 0:
        continue
    try:
        x, y = (int(v) for v in line.split(":")[0].split(","))
        r, g, b = (int(float(v)) for v in line[i + 1:line.find(")", i)].split(",")[:3])
    except Exception:
        continue
    if y0 <= y < y1 and r >= 235 and g >= 195 and b <= 100:
        n += 1; xs.append(x); ys.append(y)
if n < 200:
    sys.exit(1)
x0 = min(xs)
col = [y for x, y in zip(xs, ys) if x < x0 + 24]
print(x0 + 8, sum(col) // len(col))' "${2:-$((h * 12 / 100))}" "${3:-$((h * 93 / 100))}"
}
# purpose: Verdict of "a chip appeared on both sides". input: $1 $2 chip state before/after on A, $3 $4 on B.
g_both_verdict() {
  [ "$1" = none ] && [ "$3" = none ] || { echo "BLOCKED: a chip (or no message text) already on a frame before the reaction (A before=$1, B before=$3)"; return; }
  [ "$2" != notext ] && [ "$4" != notext ] || { echo "BLOCKED: message text not found on an after frame (A=$2 B=$4)"; return; }
  [ "$2" = chip ] && [ "$4" = chip ] && { echo "GREEN: a reaction chip is in the message bubble on both sides"; return; }
  echo "RED: no reaction chip in the message bubble on both sides (A after=$2, B after=$4)"
}
# purpose: Verdict of the revoke. input: $1 $2 chip state after on A and B, $3 "deleted bubble" text seen on
#   A or B (1/0), $4 count before, $5 count after on the header of the revoking side, $6 wire part (0/1).
g_revoke_verdict() {
  [ "$1" != notext ] && [ "$2" != notext ] || { echo "BLOCKED: message text not found after the revoke (A=$1 B=$2)"; return; }
  local why=""
  [ "$3" = 1 ] && why="a new bubble 'Сообщение удалено' appeared in the timeline"
  [ -n "$4" ] && [ -n "$5" ] && [ "$5" -gt "$4" ] && why="${why:+$why; }message count grew from $4 to $5"
  [ "$1" = chip ] && why="${why:+$why; }chip still on A"
  [ "$2" = chip ] && why="${why:+$why; }chip still on B"
  [ "$6" = 1 ] || why="${why:+$why; }no redaction from A reached the server"
  [ -z "$why" ] && echo "GREEN: chip gone on both sides, no new bubble, redaction reached the server" || echo "RED: reaction not cleanly revoked: $why"
}

# ---------- B's chat list and the deletion of a message ----------

# purpose: Regex that finds a room's name in OCR text of a chat list. The prefix of a name like
#   "scn-210504" is what OCR garbles ("$сп-210504", seen on a real frame), the part after the first dash is
#   read reliably, so only that part is looked for. input: $1 room name. output: extended regex.
g_room_re() { local t="${1//[!0-9]/}"; [ -n "$t" ] || t="$1"; printf '(^|[^0-9])%s([^0-9]|$)' "$t"; }
# purpose: Is the room listed in the OCR text of a list frame? input: $1 lower-case text, $2 room. rc 0 = yes.
g_room_listed() { printf '%s' "$1" | grep -Eq -- "$(g_room_re "$2")"; }
# purpose: Final class of one repeat line: the counter verdict stands only when the header shows the
#   run's room — a line typed into another room reads a clean "12 символов" there too (run of 30.11:
#   lines 8-20 landed in lite-125239 and every one counted ok, because the gate read only the count).
#   input: $1 counter/text class, $2 header OCR text, $3 run room name. output: class.
#   The header is required: an unread header is not proof of the run's room, so it is wrongroom.
g_room_line_class() {
  [ "$1" = ok ] || { printf '%s' "$1"; return; }
  if g_room_listed "$2" "$3"; then printf 'ok'; else printf 'wrongroom'; fi
}
# purpose: How many times the "message deleted" marker is in a text. input: $1 lower-case OCR text. output: integer.
g_deleted_marks() {
  local line c best=0
  while IFS= read -r line || [ -n "$line" ]; do
    c="$({ printf '%s' "$line" | grep -Eo 'сообщение удалено|message deleted' || true; } | wc -l | tr -d ' ')"
    [ "$c" -gt "$best" ] && best="$c"
  done <<<"$1"
  echo "$best"
}
# purpose: Best marks text of a frame over repeated reads: a single own-bubble read misses the light
#   italic stub on its blue bubble now and then (both red erase verdicts of 26.11 were single-read
#   misses on a frame that holds the stub), so the erase verdict reads the same frame again and keeps
#   the read with the most deleted markers. The frame is fixed, so more reads only recover misses;
#   a frame without the marker yields the empty string, which the verdicts already treat as no stub.
#   input: $1 png, $2 tries (default 3). output: lines like g_ocr_marks_text; stops early once a
#   read saw the marker.
g_marks_text_best() {
  local best="" best_n=0 n t i
  for i in $(seq "${2:-3}"); do
    t="$(g_ocr_marks_text "$1")"
    n="$(g_deleted_marks "$t")"
    [ "$n" -gt "$best_n" ] && { best_n=$n; best=$t; }
    [ "$n" -gt 0 ] && break
  done
  printf '%s\n' "$best"
}
# purpose: Count of strongly red pixels of a frame: the cross the app draws on a bubble whose sender deleted
#   it (the theme's error colour, a 12 px icon). Counted on the whole frame; the verdict uses the growth
#   between the frame before and after the redaction, so a red element that was there already cancels out.
#   input: $1 png. output: integer.
g_red_count() {
  magick "$1" -depth 8 txt:- 2>/dev/null | python3 -c '
import sys
n = 0
for line in sys.stdin:
    i = line.find("(")
    if i < 0:
        continue
    try:
        r, g, b = (int(float(v)) for v in line[i + 1:line.find(")", i)].split(",")[:3])
    except Exception:
        continue
    if r >= 170 and g <= 90 and b <= 90:
        n += 1
print(n)'
}
# purpose: Verdict of deleting one message with Allow erase OFF (default): the text is kept and the incoming
#   bubble gets the red deleted-by-sender cross. input: $1 A text before, $2 B text before, $3 A text after,
#   $4 B text after (lower case OCR), $5 the message token, $6 red pixels on A before, $7 on A after,
#   $8 path (ui|api). Mark is looked for on A only: the cross is drawn on incoming bubbles, B sent the message.
#   Needs: token on both before frames; token still on both after frames; red pixels on A grew by at least 8;
#   no "message deleted" stub on A that was not there before (that would be the erased case).
g_delete_keep_verdict() {
  case "$1" in *"$5"*) ;; *) echo "BLOCKED: message $5 not shown on A before the deletion (mode keep)"; return ;; esac
  case "$2" in *"$5"*) ;; *) echo "BLOCKED: message $5 not shown on B before the deletion (mode keep)"; return ;; esac
  case "$6$7" in ""|*[!0-9]*) echo "BLOCKED: red pixel count not read (before='$6' after='$7', mode keep)"; return ;; esac
  [ -n "$6" ] && [ -n "$7" ] || { echo "BLOCKED: red pixel count not read (before='$6' after='$7', mode keep)"; return; }
  local why="" grew="$(( $7 - $6 ))"
  case "$3" in *"$5"*) ;; *) why="text gone on A although Allow erase is off" ;; esac
  # B runs with Allow erase on (the erase case), so B's after-frame ($4) is not judged here
  [ "$(( $(g_deleted_marks "$3") - $(g_deleted_marks "$1") ))" -le 0 ] || why="${why:+$why; }'Сообщение удалено' stub appeared on A (erased)"
  [ "$grew" -ge 8 ] || why="${why:+$why; }no red deleted mark on A (red pixels $6 -> $7)"
  if [ -n "$why" ]; then echo "RED: message not kept and marked (Allow erase off): $why (path $8)"; return; fi
  echo "GREEN: text kept on A, red deleted mark appeared on A (red pixels $6 -> $7) (mode keep, path $8)"
}
# purpose: Verdict of deleting one message. input: $1 A text before, $2 B text before, $3 A text after, $4 B text
#   after (lower case OCR), $5 the message token, $6 A's header count before, $7 after, $8 path used (ui|api).
#   The marker must have appeared on BOTH sides (more marks than before: an earlier deleted bubble must not count),
#   the token must be gone from both, and the count must fall by exactly one: the header counts only live
#   messages, while the deleted one stays in the feed as a stub. The token must have been on both before frames.
g_delete_verdict() {
  case "$1" in *"$5"*) ;; *) echo "BLOCKED: message $5 not shown on A before the deletion"; return ;; esac
  case "$2" in *"$5"*) ;; *) echo "BLOCKED: message $5 not shown on B before the deletion"; return ;; esac
  local why="" ma mb
  ma="$(( $(g_deleted_marks "$3") - $(g_deleted_marks "$1") ))"; mb="$(( $(g_deleted_marks "$4") - $(g_deleted_marks "$2") ))"
  [ "$ma" -gt 0 ] || why="no 'Сообщение удалено' appeared on A"
  [ "$mb" -gt 0 ] || why="${why:+$why; }no 'Сообщение удалено' appeared on B"
  case "$3" in *"$5"*) why="${why:+$why; }text still shown on A" ;; esac
  case "$4" in *"$5"*) why="${why:+$why; }text still shown on B" ;; esac
  if [ -n "$why" ]; then echo "RED: message not deleted on both sides: $why (path $8)"; return; fi
  [ -n "$6" ] && [ -n "$7" ] || { echo "BLOCKED: header message count not read (before='$6' after='$7'), deleted on both sides"; return; }
  case "$6$7" in *[!0-9]*) echo "BLOCKED: header message count is not a number (before='$6' after='$7')"; return ;; esac
  [ "$7" -eq "$(( $6 - 1 ))" ] || { echo "RED: message count $6 -> $7, expected $6 -> $(( $6 - 1 )) (the header counts live messages, a deletion lowers it by exactly one) (path $8)"; return; }
  echo "GREEN: deleted on both sides (path $8), text gone, count $6 -> $7"
}

# purpose: Verdict of a deletion judged on ONE client: the message of whoever deleted it is gone from the
#   text replaced by the "Сообщение удалено" stub (the app turns an erased target into redacted with an empty
#   body) and the header count fell by one. input: $1 text before, $2 text after (lower case OCR), $3 the
#   message token, $4 header count before, $5 after, $6 path. output: GREEN/RED/BLOCKED line.
g_erased_verdict() {
  case "$1" in *"$3"*) ;; *) echo "BLOCKED: message $3 not shown before the deletion"; return ;; esac
  case "$2" in *"$3"*) echo "RED: text still shown after the deletion (path $6)"; return ;; esac
  [ "$(( $(g_deleted_marks "$2") - $(g_deleted_marks "$1") ))" -gt 0 ] || { echo "RED: no 'Сообщение удалено' stub appeared where the text was erased (path $6)"; return; }
  [ -n "$4" ] && [ -n "$5" ] || { echo "BLOCKED: header message count not read (before='$4' after='$5')"; return; }
  case "$4$5" in *[!0-9]*) echo "BLOCKED: header message count is not a number (before='$4' after='$5')"; return ;; esac
  [ "$5" -eq "$(( $4 - 1 ))" ] || { echo "RED: message count $4 -> $5, expected $4 -> $(( $4 - 1 )) (path $6)"; return; }
  echo "GREEN: erased, stub shown (path $6), text gone, count $4 -> $5"
}
# purpose: Own deletion on the sender's own client: always erased, whatever Allow erase says (owner's rule).
g_delete_erase_verdict() { printf '%s (mode erase, own deletion, default settings)\n' "$(g_erased_verdict "$@")"; }
# purpose: Other sender's deletion on a receiver with Allow erase ON: erased, stub shown.
g_delete_erase_receiver_verdict() { printf '%s (mode erase receiver, Allow erase on)\n' "$(g_erased_verdict "$@")"; }
# purpose: Merge "$2": true into the shared_preferences.json at $1, keeping every other key.
# A missing or empty file is created; a file that is not a JSON object is replaced (nothing else to keep).
g_prefs_set_true() {
  python3 -I -c '
import json, sys
p = sys.argv[1]
try:
    d = json.load(open(p))
except (OSError, ValueError):
    d = {}
if not isinstance(d, dict):
    d = {}
d[sys.argv[2]] = True
json.dump(d, open(p, "w"))
' "$1" "$2"
}
