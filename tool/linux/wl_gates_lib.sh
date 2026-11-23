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
#   can cover the composer); the expected line is "hello from B", 12 characters.
g_typed_class() {
  case "${2:-}" in
    ''|*[!0-9]*) ;;
    0) echo unread; return ;;
    12) echo ok; return ;;
    *) [ "$2" -lt 12 ] && echo truncated || echo extra; return ;;
  esac
  case "$1" in *"hello from b"*) echo ok; return ;; esac
  # OCR often reads the space before the last letter as a letter ("fromsb"), so up to 2 characters are allowed
  printf '%s' "$1" | grep -Eq 'he[l1i]{2}o fr[o0]m.{0,2}[b8]' && { echo ok; return; }
  # no count line: the composer shows its placeholder when nothing at all was typed
  case "$1" in *"сообщение..."*|*"message..."*) echo lost; return ;; esac
  [ -n "$(printf '%s' "$1" | tr -d ' ')" ] && echo truncated || echo unread
}

# purpose: Did the composer take keyboard input at all? Read from the app's own counter after a
#   one-character probe: a count seen at all means the field had keyboard focus, so a whole line lost
#   afterwards was dropped by the input tool; no count (or 0) means the click did not focus the field.
# input: $1 the app counter or empty. output: focus | lost-focus.
g_focus_state() {
  case "${1:-}" in ''|0) echo lost-focus ;; *) echo focus ;; esac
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
#   the light pixels become black text, everything outside the mask is white. input: $1 png. output: one line.
g_ocr_own_text() {
  local t; t="$(mktemp -d)"
  magick "$1" -fuzz 25% -fill white -opaque '#245ca5' -fuzz 0 -fill black +opaque white \
    -morphology Close Disk:5 -threshold 50% "$t/m.png" &&
  magick "$1" -colorspace Gray "$t/g.png" &&
  magick \( "$t/g.png" -evaluate set 100% \) \( "$t/g.png" -threshold 75% -negate \) "$t/m.png" -composite \
    -resize 300% "$t/a.png" &&
    tesseract "$t/a.png" - -l rus+eng --psm 6 2>/dev/null | python3 -c 'import sys; print(" ".join(sys.stdin.read().split()).lower())'
  rm -rf "$t"
}
# purpose: Text of a frame for counting the deleted marker: plain OCR line, then the own-bubble line.
#   input: $1 png. output: two lines (g_deleted_marks takes the larger count of the lines).
g_ocr_marks_text() { g_ocr_text "$1"; g_ocr_own_text "$1"; }
# purpose: Position of a message text on the given frame itself, in the chat area (below 12 percent).
# input: $1 png, $2 word (a dashed word is also tried by the part after the dash). output: "left y-centre"; rc 1 if absent.
g_text_y() {
  local t h needle mode; t="$(mktemp -d)"; h="$(identify -format %h "$1")"
  for mode in 11 12 6; do
    magick "$1" -colorspace Gray -resize 250% "$t/a.png" && tesseract "$t/a.png" "$t/a" -l rus+eng --psm "$mode" tsv >/dev/null 2>&1
    for needle in "$2" "${2#*-}"; do
      python3 - "$t/a.tsv" "$needle" "$h" <<'PY' && { rm -rf "$t"; return 0; }
import sys, csv
f, n, h = sys.argv[1], sys.argv[2].lower(), int(sys.argv[3])
for r in csv.DictReader(open(f, encoding="utf-8"), delimiter="\t", quoting=csv.QUOTE_NONE):
    t = (r.get("text") or "").lower()
    if t and n in t:
        y = (int(r["top"]) + int(r["height"]) // 2) * 100 // 250
        if y > h * 12 // 100:
            print(int(r["left"]) * 100 // 250, y); sys.exit(0)
sys.exit(1)
PY
    done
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
  warm="$(magick "$1" -crop "${w}x90+0+$(( y + 12 ))" +repage txt:- 2>/dev/null | python3 -c '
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
# purpose: How many times the "message deleted" marker is in a text. input: $1 lower-case OCR text. output: integer.
g_deleted_marks() {
  local line c best=0
  while IFS= read -r line || [ -n "$line" ]; do
    c="$({ printf '%s' "$line" | grep -Eo 'сообщение удалено|message deleted' || true; } | wc -l | tr -d ' ')"
    [ "$c" -gt "$best" ] && best="$c"
  done <<<"$1"
  echo "$best"
}
# purpose: Verdict of deleting one message. input: $1 A text before, $2 B text before, $3 A text after, $4 B text
#   after (lower case OCR), $5 the message token, $6 A's header count before, $7 after, $8 path used (ui|api).
#   The marker must have appeared on BOTH sides (more marks than before: an earlier deleted bubble must not count),
#   the token must be gone from both, the count unchanged. The token must have been on both before frames.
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
  [ "$6" = "$7" ] || { echo "RED: message count changed from $6 to $7 by the deletion (path $8)"; return; }
  echo "GREEN: deleted on both sides (path $8), text gone, count $6 unchanged"
}
