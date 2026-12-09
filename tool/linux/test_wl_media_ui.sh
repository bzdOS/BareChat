#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# purpose: media_ui attach/files/browse/dialog of wl_scenario.sh over a stub WL_SEMANTICS_CMD and a recording click_at.
#   Semantics only: a miss returns rc 1, logs `<verb>: semantics missed (rc N): <why>` and calls click_at NEVER; a
#   hit logs `<verb>: semantics` and clicks nothing. The attach needle is asked WITHOUT a role. The Files needle
#   matches a node with a description. MEDIA_UI_OLD=1 puts a frame click back after a miss in the copy under
#   test: must go red.
here="$(cd "$(dirname "$0")" && pwd)"; tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
fails=0
chk() { if [ "$2" = "$3" ]; then echo "TEST: ok   $1"; else echo "TEST: FAIL $1 (got [$2], want [$3])"; fails=$((fails + 1)); fi; }
src="$tmp/scn.sh"; cp "$here/wl_scenario.sh" "$src"
if [ -n "${MEDIA_UI_OLD:-}" ]; then sed -i 's|^    attach) media_sem_act attach "$(attach_needle)" \|\| return 1|    attach) media_sem_act attach "$(attach_needle)" \|\| click_at 38 987|' "$src"; fi
# MEDIA_UI_DIALOG_OLD=1 puts a frame read (wl_frame + ocr) back into the dialog verb of the copy under test: must go red.
if [ -n "${MEDIA_UI_DIALOG_OLD:-}" ]; then sed -i 's|^    dialog) SEM_APP_NAME=.*|    dialog) wl_frame "$out/.mui.png"; ocr "$out/.mui.png"; true|' "$src"; fi
. "$here/l10n_re.sh"
for fn in browse_needle say mask_logins sem_tree_save sem_has sem_act media_sem_act media_location_set chooser_confirm media_ui attach_needle files_needle chooser_app_re chooser_cancel_needle chooser_open_needle emoji_needle sticker_entry_needle sticker_import_needle ok_needle skip_needle replace_needle record_needle stop_needle video_note_needle sticker_tile_needle sem_select_all chooser_files_needle cancel_needle waiting_needle notsent_needle; do eval "$(sed -n "/^$fn() {/,/^}/p; /^$fn() { printf/p" "$src" | awk '!seen[$0]++ || 1')"; done
# the app-send children get what media_send_steps exports: its export_fn_closure over its own root list
eval "$(sed -n '/^export_fn_closure() {/,/^}/p' "$src")"
export_roots="$(sed -n 's/^  export_fn_closure //p' "$src" | head -1)"
type media_ui >/dev/null 2>&1 && type files_needle >/dev/null 2>&1 || { echo "TEST: FAIL functions missing"; exit 1; }
out="$tmp/out"; mkdir -p "$out" "$tmp/run"; log="$tmp/log"; STAND_WL_RUN="$tmp/run"; echo 4242 >"$tmp/run/app.pid"
wl_frame() { : >"$1"; }
sleep() { :; }
click_at() { echo "click $1 $2" >>"$tmp/clicks"; }
export here
mk_sem() { # $1 behaviour script body
  printf '#!/bin/sh\nprintf "%%s\\n" "$*" >>"%s/sem.calls"\n%s\n' "$tmp" "$1" >"$tmp/sem"; chmod +x "$tmp/sem"; export WL_SEMANTICS_CMD="$tmp/sem"
}
reset() { : >"$tmp/clicks"; : >"$log"; : >"$tmp/sem.calls"; }
# 1. semantics misses with a reason on stderr
mk_sem "echo \"MISS 1 node(s) match /x/ but none with an action: role='button' actions=['Tap']\" >&2; exit 1"
for v in attach files browse; do
  reset; media_ui $v; rc=$?
  chk "$v miss: rc 1" "$rc" 1
  chk "$v miss: no click" "$(cat "$tmp/clicks")" ""
  chk "$v miss: log is the one reason line" "$(grep -c "^[a-z ]*: semantics missed (rc 1): MISS 1 node(s) match .* role='button'" "$log")" 1
  chk "$v miss: log has no frame path" "$(grep -c ': frame' "$log")" 0
done
# 2. an unavailable bus (rc 2, reason on stdout)
mk_sem 'echo "UNAVAILABLE no accessibility bus: x"; exit 2'
reset; media_ui attach; rc=$?
chk "unavailable: media_ui rc 1 (the sem rc 2 is in the log line)" "$rc" 1
chk "unavailable: reason line carries rc 2" "$(grep -c '^attach: semantics missed (rc 2): UNAVAILABLE no accessibility bus' "$log")" 1
# 3. semantics hits
mk_sem 'echo "ACTED Tap"; exit 0'
reset; media_ui attach; rc=$?
chk "hit: rc 0" "$rc" 0
chk "hit: no frame click" "$(cat "$tmp/clicks")" ""
chk "hit: log says semantics" "$(cat "$log")" "attach: semantics"
chk "hit: attach asked with the needle and no role" "$(sed -E 's/--pid [0-9]+ //' "$tmp/sem.calls")" 'act --regex ^(attach a file|прикрепить файл)'
reset; media_ui files
chk "files hit: log" "$(cat "$log")" "files entry: semantics"
reset; media_ui browse
chk "browse hit: log" "$(cat "$log")" "browse: semantics"
# 5. files needle on a node with a description (name\ndescription)
for t in $'Files\nOpen the file list' $'Файлы\n' $'files'; do
  printf '%s' "$t" | python3 -c "import re,sys; sys.exit(0 if re.search(sys.argv[1], sys.stdin.read(), re.I) else 1)" "$(files_needle)" && r=hit || r=miss
  chk "files needle on [$(printf '%s' "$t" | tr '\n' '|')]" "$r" hit
done
printf 'Filesystem\n' | python3 -c "import re,sys; sys.exit(0 if re.search(sys.argv[1], sys.stdin.read(), re.I) else 1)" "$(files_needle)" && r=hit || r=miss
chk "files needle does not take Filesystem" "$r" miss
# 6. dialog: the portal file chooser is read through the tree (the apps of the session bus except barechat), no frame, no OCR
wl_frame() { echo "wl_frame $*" >>"$tmp/frames"; : >"$1"; }
ocr() { echo "ocr $*" >>"$tmp/frames"; }
: >"$tmp/frames"
mk_sem 'echo "{\"name\": \"Cancel\"}"; exit 0'
reset; media_ui dialog; rc=$?
chk "dialog hit: rc 0" "$rc" 0
chk "dialog hit: no frame taken, no ocr" "$(cat "$tmp/frames")" ""
chk "dialog hit: one has call, both buttons, the chooser app regex and the app's pid (the bus)" "$(cat "$tmp/sem.calls")" 'has --regex --pid 4242 --app-name ^(?!barechat$) ^(отмена|cancel)\b ^(открыть|open|выбрать|select)\b'
chk "dialog hit: no click" "$(cat "$tmp/clicks")" ""
mk_sem 'exit 1'
reset; media_ui dialog; rc=$?
chk "dialog miss (buttons not in the tree): rc 1" "$rc" 1
chk "dialog miss: no frame, no ocr, no click" "$(cat "$tmp/frames")$(cat "$tmp/clicks")" ""
mk_sem 'echo "UNAVAILABLE no accessibility application named /^(?!barechat$)/"; exit 2'
reset; media_ui dialog; rc=$?
chk "dialog unavailable: rc 2" "$rc" 2
chk "dialog unavailable: the reason is logged" "$(grep -c '^dialog: accessibility tree unavailable (rc 2): UNAVAILABLE no accessibility application' "$log")" 1
chk "dialog unavailable: no frame, no ocr" "$(cat "$tmp/frames")" ""
WL_CHOOSER_APP='^xdg-desktop-portal' ; reset; mk_sem 'exit 0'; media_ui dialog
chk "WL_CHOOSER_APP overrides the application regex" "$(grep -c -- '--app-name ^xdg-desktop-portal ' "$tmp/sem.calls")" 1
unset WL_CHOOSER_APP
# 7. dialog: buttons absent (portal says "Choose") but the chooser's own showing window is there -> second proof, role-filtered
mk_sem 'case "$*" in *"--role file chooser"*) echo "{\"name\": \"pick\"}"; exit 0;; *) exit 1;; esac'
reset; media_ui dialog >/dev/null; rc=$?
chk "dialog: window proof when the buttons are named otherwise: rc 0" "$rc" 0
chk "dialog: second call asks role file chooser" "$(sed -n 2p "$tmp/sem.calls" | sed -E 's/--pid [0-9]+ //')" 'has --regex --app-name ^(?!barechat$) --role file chooser ^'
mk_sem 'exit 1'
reset; msg="$(media_ui dialog)"; rc=$?
chk "dialog: both proofs missing: rc 1" "$rc" 1
chk "dialog: rc 1 says the tree was read" "$(printf '%s' "$msg" | grep -c '^the tree was read: no Cancel/Open buttons')" 1
mk_sem 'echo "UNAVAILABLE no accessibility bus: x"; exit 2'
reset; msg="$(media_ui dialog)"; rc=$?
chk "dialog: rc 2 prints the reason on stdout (wl_media.py puts it in the FAIL text)" "$(printf '%s' "$msg" | grep -c '^accessibility tree unavailable (rc 2): UNAVAILABLE no accessibility bus')" 1
# 8. dialog-diag: the full registry tree (every app) lands in the evidence dir, path on stdout
mk_sem 'printf "0\tapplication\t-\t-1,-1,-1,-1\txdg-desktop-portal-gtk\t\n"; exit 0'
reset; rm -f "$out/16-dialog-atspi.txt"; msg="$(media_ui dialog-diag)"
chk "dialog-diag: file written" "$(grep -c 'xdg-desktop-portal-gtk' "$out/16-dialog-atspi.txt")" 1
chk "dialog-diag: reader asked for every application" "$(grep -c -- 'tree --pid 4242 --app-name \.' "$tmp/sem.calls")" 1
chk "dialog-diag: path on stdout" "$(printf '%s' "$msg" | grep -c "^tree dump: $out/16-dialog-atspi.txt")" 1
# 8b. dialog-diag also writes the sway tree and the portal processes' accessibility env (allowlist only)
mkdir -p "$tmp/bin" "$tmp/run/xdg" "$tmp/proc/101" "$tmp/proc/102" "$tmp/proc/103"
: >"$tmp/run/xdg/sway-ipc.1.sock"
printf '#!/bin/sh\necho "swaymsg $* SWAYSOCK=$SWAYSOCK" >>"%s/sway.calls"\necho "{\\"type\\": \\"root\\"}"\n' "$tmp" >"$tmp/bin/swaymsg"; chmod +x "$tmp/bin/swaymsg"
echo xdg-desktop-portal-gtk >"$tmp/proc/101/comm"; printf 'GTK_MODULES=gail:atk-bridge\0SECRET=hunter2\0WAYLAND_DISPLAY=wayland-1\0NO_AT_BRIDGE=0\0DBUS_SESSION_BUS_ADDRESS=unix:path=/x\0GDK_BACKEND=wayland\0DISPLAY=:9\0' >"$tmp/proc/101/environ"
echo bash >"$tmp/proc/102/comm"; printf 'GTK_MODULES=nope\0' >"$tmp/proc/102/environ"
echo xdg-desktop-portal >"$tmp/proc/103/comm"; printf 'TOKEN=abc\0' >"$tmp/proc/103/environ"
: >"$tmp/sway.calls"; rm -f "$out/16-dialog-sway.txt" "$out/16-dialog-portal.txt"
( PATH="$tmp/bin:$PATH"; WL_PROC_ROOT="$tmp/proc"; reset; media_ui dialog-diag >/dev/null )
chk "dialog-diag: sway tree written" "$(grep -c 'root' "$out/16-dialog-sway.txt")" 1
chk "dialog-diag: swaymsg asked for the tree on the nested sway socket" "$(grep -c "^swaymsg -t get_tree SWAYSOCK=$tmp/run/xdg/sway-ipc.1.sock" "$tmp/sway.calls")" 1
chk "dialog-diag: portal header lines for both portal processes only" "$(grep '^==' "$out/16-dialog-portal.txt" | tr '\n' '|')" "== 101 xdg-desktop-portal-gtk|== 103 xdg-desktop-portal|"
chk "dialog-diag: the six allowlisted vars of the portal are there" "$(grep -c -E '^(GTK_MODULES|WAYLAND_DISPLAY|GDK_BACKEND|DISPLAY|NO_AT_BRIDGE|DBUS_SESSION_BUS_ADDRESS)=' "$out/16-dialog-portal.txt")" 6
chk "dialog-diag: a var outside the allowlist is NOT in the file" "$(grep -c -E 'SECRET|hunter2|TOKEN|abc|nope' "$out/16-dialog-portal.txt")" 0
: >"$tmp/sway.calls"; reset; ( PATH="$tmp/bin:$PATH"; WL_PROC_ROOT="$tmp/proc"; media_ui dialog >/dev/null )
chk "dialog poll never runs swaymsg" "$(grep -c . "$tmp/sway.calls")" 0
# the chooser's buttons: the GTK names (mnemonic stripped) in English and Russian, not a node that merely contains the word
for t in Cancel Отмена; do printf '%s' "$t" | python3 -c "import re,sys; sys.exit(0 if re.search(sys.argv[1], sys.stdin.read(), re.I) else 1)" "$(chooser_cancel_needle)" && r=hit || r=miss; chk "cancel needle on $t" "$r" hit; done
for t in Open Открыть Select; do printf '%s' "$t" | python3 -c "import re,sys; sys.exit(0 if re.search(sys.argv[1], sys.stdin.read(), re.I) else 1)" "$(chooser_open_needle)" && r=hit || r=miss; chk "open needle on $t" "$r" hit; done
printf 'Opened files\n' | python3 -c "import re,sys; sys.exit(0 if re.search(sys.argv[1], sys.stdin.read(), re.I) else 1)" "$(chooser_open_needle)" && r=hit || r=miss
chk "open needle does not take 'Opened files'" "$r" miss

# ---- the verbs of the send-direction kinds beyond file/image/video: sticker, voice, images_multi, video_note ----
# Every control is found through the stub semantics command only; a miss prints its reason on stdout and returns rc 1.
wl_input() { echo "wl_input $*" >>"$tmp/inputs"; [ "$1" = type ] && cat >>"$tmp/typed"; return 0; }
rx() { printf '%s' "$2" | python3 -c "import re,sys; sys.exit(0 if re.search(sys.argv[1], sys.stdin.read(), re.I) else 1)" "$1" && echo hit || echo miss; }
mk_sem 'echo "MISS none"; exit 1'
for v in sticker-menu sticker-import sticker-name-ok sticker-skip sticker-replace voice-start voice-stop; do
  reset; msg="$(media_ui $v)"; rc=$?
  chk "$v miss: rc 1" "$rc" 1
  chk "$v miss: the reason is on stdout" "$(printf '%s' "$msg" | grep -c 'semantics missed (rc 1): MISS none')" 1
  chk "$v miss: no click" "$(cat "$tmp/clicks")" ""
done
reset; media_ui sticker-menu >/dev/null
chk "sticker-menu miss on the first control stops there (one act call)" "$(grep -c . "$tmp/sem.calls")" 1
# a sticker-import miss saves the sheet's whole tree (the import buttons carry only tooltip names)
reset; rm -f "$out/16-sticker-atspi.txt"; msg="$(media_ui sticker-import)"
chk "sticker-import miss: the sheet tree is read (tree, the app itself)" "$(grep -c '^tree' "$tmp/sem.calls")" 1
chk "sticker-import miss: the dump file exists and the reason names it" "$([ -f "$out/16-sticker-atspi.txt" ] && printf '%s' "$msg" | grep -c "sheet tree dump: $out/16-sticker-atspi.txt")" 1
mk_sem 'echo "ACTED Tap"; exit 0'
reset; media_ui sticker-menu; chk "sticker-menu hit: rc 0" "$?" 0
chk "sticker-menu: emoji button then Stickers entry" "$(sed -E 's/--pid [0-9]+ //' "$tmp/sem.calls" | tr '\n' '|')" "act --regex $(emoji_needle)|act --regex $(sticker_entry_needle)|"
reset; media_ui sticker-import; chk "sticker-import: needle" "$(sed -E 's/--pid [0-9]+ //' "$tmp/sem.calls")" "act --regex $(sticker_import_needle)"
for pair in "sticker-name-ok:ok_needle" "sticker-skip:skip_needle" "sticker-replace:replace_needle"; do
  v="${pair%%:*}"; f="${pair##*:}"; reset; media_ui "$v"
  chk "$v: button needle with role push button" "$(sed -E 's/--pid [0-9]+ //' "$tmp/sem.calls")" "act --regex --role push button $($f)"
done
reset; media_ui voice-stop; chk "voice-stop: needle" "$(sed -E 's/--pid [0-9]+ //' "$tmp/sem.calls")" "act --regex $(stop_needle)"
# voice-start: presses record, then needs the Stop button to show
mk_sem 'case "$*" in act*) echo ACTED; exit 0;; *) exit 1;; esac'
reset; msg="$(media_ui voice-start)"; rc=$?
chk "voice-start: record pressed but no Stop button ever: rc 1" "$rc" 1
chk "voice-start: says so" "$(printf '%s' "$msg" | grep -c 'no Stop recording button')" 1
mk_sem 'echo ACTED; exit 0'
reset; media_ui voice-start; chk "voice-start: record then Stop seen: rc 0" "$?" 0
chk "voice-start: act record, then has stop" "$(sed -E 's/--pid [0-9]+ //' "$tmp/sem.calls" | tr '\n' '|')" "act --regex $(record_needle)|has --regex $(stop_needle)|"
# sticker-tile: the tile is READ (has), never acted on
mk_sem 'exit 1'
reset; msg="$(media_ui sticker-tile wl-sticker-5.png)"; rc=$?
chk "sticker-tile miss: rc 1" "$rc" 1
chk "sticker-tile miss: names the needle" "$(printf '%s' "$msg" | grep -c 'no tile matching /\^(sticker: |стикер: )\.\*wl-sticker-5')" 1
mk_sem 'exit 0'
reset; media_ui sticker-tile wl-sticker-5.png; chk "sticker-tile hit: rc 0" "$?" 0
chk "sticker-tile: asked with has and the escaped stem (no extension)" "$(sed -E 's/--pid [0-9]+ //' "$tmp/sem.calls")" 'has --regex ^(sticker: |стикер: ).*wl-sticker-5'
# sticker-send: the same tile is ACTED on (its tap sends); a miss names the reason
mk_sem 'echo "MISS none"; exit 1'
reset; msg="$(media_ui sticker-send wl-sticker-5.png)"; rc=$?
chk "sticker-send miss: rc 1" "$rc" 1
chk "sticker-send miss: the reason is on stdout" "$(printf '%s' "$msg" | grep -c 'semantics missed (rc 1): MISS none')" 1
mk_sem 'echo "ACTED Tap"; exit 0'
reset; media_ui sticker-send wl-sticker-5.png; chk "sticker-send hit: rc 0" "$?" 0
chk "sticker-send: acts on the escaped stem" "$(sed -E 's/--pid [0-9]+ //' "$tmp/sem.calls")" 'act --regex ^(sticker: |стикер: ).*wl-sticker-5'
# video-note-absent: Files entry present and no Video message tile
mk_sem 'case "$*" in *"^(video message"*) exit 1;; *) exit 0;; esac'
reset; media_ui video-note-absent; chk "video-note-absent: Files there, no Video message: rc 0" "$?" 0
mk_sem 'exit 0'
reset; msg="$(media_ui video-note-absent)"; rc=$?
chk "video-note-absent: a Video message tile exists: rc 1" "$rc" 1
chk "video-note-absent: says so" "$(printf '%s' "$msg" | grep -c 'Video message tile exists')" 1
mk_sem 'exit 1'
reset; msg="$(media_ui video-note-absent)"; rc=$?
chk "video-note-absent: no Files entry (sheet not read): rc 1" "$rc" 1
chk "video-note-absent: says the sheet is not readable" "$(printf '%s' "$msg" | grep -c 'attach sheet not readable')" 1
reset; : >"$tmp/inputs"; media_ui close-sheet; chk "close-sheet: Escape" "$(cat "$tmp/inputs")" "wl_input key Escape"
# submit-multi: folder typed into the chooser, every row selected through the Table interface, count checked, Open pressed
: >"$tmp/inputs"; : >"$tmp/typed"
mk_sem 'case "$*" in settext*) exit 1;; selectall*) echo "SELECTED 3"; exit 0;; act*) echo ACTED; exit 0;; esac'
reset; : >"$tmp/inputs"; media_ui submit-multi /x/multi 3; chk "submit-multi hit: rc 0" "$?" 0
chk "submit-multi: Ctrl+L, folder typed, NO Return key (the folder is confirmed by the Open action)" "$(cat "$tmp/inputs" | tr '\n' '|')" "wl_input key ctrl+l|wl_input type|"
chk "submit-multi: the folder is what was typed" "$(tail -n1 "$tmp/typed")" "/x/multi"
chk "submit-multi: Open (push button) confirms the folder, selectall on the chooser's Files table, then Open again" "$(sed -E 's/--pid [0-9]+ //; s/ --text [^|]*//' "$tmp/sem.calls" | tr '\n' '|')" "settext --regex --role text --app-name ^(?!barechat\$) ^|act --regex --app-name ^(?!barechat\$) --role push button $(chooser_open_needle)|selectall --regex --app-name ^(?!barechat\$) --role table $(chooser_files_needle)|act --regex --app-name ^(?!barechat\$) --role push button $(chooser_open_needle)|"
# submit-multi in the exported child, as wl_media.py app-send runs it: 09.12 media_send_images_multi failed with
# "chooser_files_needle: command not found" because the hand-kept export -f list lacked it
mk_sem 'case "$*" in settext*) exit 1;; selectall*) echo "SELECTED 3"; exit 0;; act*) echo ACTED; exit 0;; esac'
reset; sub="$(export tmp out log STAND_WL_RUN here; export_fn_closure $export_roots; bash -c 'media_ui "$@"' media_ui submit-multi /x/multi 3 2>&1)"; rc=$?
chk "submit-multi in the exported child: rc 0" "$rc" 0
chk "submit-multi in the exported child: no command not found" "$(printf '%s' "$sub" | grep -c 'command not found')" 0
chk "submit-multi in the exported child: selectall gets the chooser's Files needle" "$(grep -cF -- "--role table $(chooser_files_needle)" "$tmp/sem.calls")" 1
mk_sem 'case "$*" in selectall*) echo "SELECTED 2"; exit 0;; act*) echo ACTED; exit 0;; esac'
reset; msg="$(media_ui submit-multi /x/multi 3)"; rc=$?
chk "submit-multi: 2 of 3 rows: rc 1" "$rc" 1
chk "submit-multi: says what it got and wanted" "$(printf '%s' "$msg" | grep -c 'SELECTED 2 (wanted SELECTED 3)')" 1
chk "submit-multi: after a wrong count only the folder's own Open ran, the final Open is NOT pressed" "$(grep -c '^act' "$tmp/sem.calls")" 1
mk_sem 'case "$*" in selectall*) echo "MISS no node with a Table interface"; exit 1;; esac'
reset; msg="$(media_ui submit-multi /x/multi 3)"; rc=$?
chk "submit-multi: no table found: rc 1 with its reason" "$rc$(printf '%s' "$msg" | grep -c 'MISS no node with a Table interface')" 11
chk "submit-multi: no table found: the chooser tree is read (tree --app-name chooser)" "$(grep -c '^tree .*--app-name ^(?!barechat\$)' "$tmp/sem.calls")" 1
chk "submit-multi: no table found: the tree dump file exists and the reason names it" "$([ -f "$out/16-multi-atspi.txt" ] && printf '%s' "$msg" | grep -c "tree dump: $out/16-multi-atspi.txt")" 1
mk_sem 'case "$*" in selectall*) echo "SELECTED 3"; exit 0;; act*) echo "MISS no Open" >&2; exit 1;; esac'
reset; msg="$(media_ui submit-multi /x/multi 3)"; rc=$?
chk "submit-multi: Open not found: rc 1 with its reason" "$rc$(printf '%s' "$msg" | grep -c 'semantics missed (rc 1): MISS no Open')" 11
# submit-multi, the chooser has no Open action for the folder (act misses): Return is the fallback, then the same table check
mk_sem 'case "$*" in settext*) exit 1;; selectall*) echo "SELECTED 3"; exit 0;; act*) echo "MISS no Open" >&2; exit 1;; esac'
reset; : >"$tmp/inputs"; msg="$(media_ui submit-multi /x/multi 3)"
chk "submit-multi: no Open action for the folder: Return is pressed once after the typing" "$(cat "$tmp/inputs" | tr '\n' '|')" "wl_input key ctrl+l|wl_input type|wl_input key Return|"
# voice-source: parecord + ffmpeg + pactl on PATH and one source on the app's pulse
for b in parecord ffmpeg pactl; do eval "$b() { :; }"; done
command() { if [ "$1" = -v ] && [ "$2" = "${NOCMD:-}" ]; then return 1; fi; builtin command "$@"; }
pactl() { echo "pactl $*" >>"$tmp/pactl"; [ -n "${PACTL_OUT:-}" ] && echo "$PACTL_OUT"; return "${PACTL_RC:-0}"; }
PACTL_OUT=$'0\twl_null.monitor\tmodule-null-sink.c\ts16le 2ch 44100Hz\tIDLE'
reset; : >"$tmp/pactl"; media_ui voice-source; chk "voice-source: a source exists: rc 0" "$?" 0
chk "voice-source: asked on the app's own runtime dir" "$(cat "$tmp/pactl")" "pactl list short sources"
PACTL_OUT=""
reset; msg="$(media_ui voice-source)"; rc=$?
chk "voice-source: no source: rc 1" "$rc" 1
chk "voice-source: reason names pactl and the null sink" "$(printf '%s' "$msg" | grep -c 'no PulseAudio source (pactl saw no source row')" 1
PACTL_OUT=x; PACTL_RC=1
reset; msg="$(media_ui voice-source)"; rc=$?
chk "voice-source: pactl failing with no source row: rc 1" "$rc" 1
PACTL_OUT='Connection failure: Connection refused'; PACTL_RC=0
reset; msg="$(media_ui voice-source)"; rc=$?
chk "voice-source: pactl error text is not a source: rc 1" "$rc" 1
PACTL_RC=0; PACTL_OUT=""
for b in parecord ffmpeg; do
  NOCMD=$b; msg="$(media_ui voice-source)"; rc=$?
  chk "voice-source: no $b: rc 1" "$rc" 1
  chk "voice-source: no $b: names it" "$(printf '%s' "$msg" | grep -c "no $b on PATH")" 1
done
unset NOCMD
# needles on the real labels (en / ru) and the near misses they must not take
chk "emoji needle: Emoji and stickers" "$(rx "$(emoji_needle)" 'Emoji and stickers')" hit
chk "emoji needle: Эмодзи и стикеры" "$(rx "$(emoji_needle)" 'Эмодзи и стикеры')" hit
chk "sticker entry needle: Stickers" "$(rx "$(sticker_entry_needle)" 'Stickers')" hit
chk "sticker entry needle: Стикеры" "$(rx "$(sticker_entry_needle)" 'Стикеры')" hit
chk "sticker entry needle: not the Emoji and stickers button" "$(rx "$(sticker_entry_needle)" 'Emoji and stickers')" miss
chk "sticker entry needle: not a sticker tile" "$(rx "$(sticker_entry_needle)" 'Sticker: x')" miss
chk "sticker import needle: ru" "$(rx "$(sticker_import_needle)" 'Сделать стикеры из ваших фото (JPEG, PNG)')" hit
chk "ok needle: Ok" "$(rx "$(ok_needle)" 'Ok')" hit
chk "ok needle: Ок" "$(rx "$(ok_needle)" 'Ок')" hit
chk "ok needle: not Okay" "$(rx "$(ok_needle)" 'Okay')" miss
chk "skip needle: Skip" "$(rx "$(skip_needle)" 'Skip')" hit
chk "skip needle: Пропустить" "$(rx "$(skip_needle)" 'Пропустить')" hit
chk "skip needle: NOT Skip All" "$(rx "$(skip_needle)" 'Skip All')" miss
chk "replace needle: Replace / Заменить" "$(rx "$(replace_needle)" 'Replace')$(rx "$(replace_needle)" 'Заменить')" hithit
chk "record needle: en / ru" "$(rx "$(record_needle)" 'Record voice message')$(rx "$(record_needle)" 'Записать голосовое сообщение')" hithit
chk "stop needle: en / ru" "$(rx "$(stop_needle)" 'Stop recording')$(rx "$(stop_needle)" 'Остановить запись')" hithit
chk "record needle is not the stop button" "$(rx "$(record_needle)" 'Stop recording')" miss
chk "video note needle: Video message / Видеокружок" "$(rx "$(video_note_needle)" 'Video message')$(rx "$(video_note_needle)" 'Видеокружок')" hithit
chk "tile needle: Sticker: wl-sticker-5 (dots escaped)" "$(rx "$(sticker_tile_needle wl-sticker-5.png)" 'Sticker: wl-sticker-5')" hit
chk "tile needle: Стикер: ru label" "$(rx "$(sticker_tile_needle wl-sticker-5.png)" 'Стикер: wl-sticker-5')" hit
chk "tile needle: another pack's tile does not match" "$(rx "$(sticker_tile_needle wl-sticker-5.png)" 'Sticker: wl-sticker-6')" miss
chk "tile needle: a '.' in the stem is literal" "$(rx "$(sticker_tile_needle 'a.b.png')" 'Sticker: aXb')" miss
# ---- offline-send / cancel-upload verbs: found through the tree only, a miss says why, no click, no frame ----
mk_sem 'echo "MISS none"; exit 1'
reset; msg="$(media_ui cancel-control)"; rc=$?
chk "cancel-control miss: rc 1" "$rc" 1
chk "cancel-control miss: reason on stdout" "$(printf '%s' "$msg" | grep -c 'semantics missed (rc 1): MISS none')" 1
chk "cancel-control miss: no click" "$(cat "$tmp/clicks")" ""
reset; msg="$(media_ui has-cancel-control)"; rc=$?
chk "has-cancel-control miss: rc 1 and a reason" "$rc$(printf '%s' "$msg" | grep -c 'no cancel-upload control')" 11
reset; msg="$(media_ui bubble wl-off-1.pdf)"; rc=$?
chk "bubble miss: rc 1 and a reason" "$rc$(printf '%s' "$msg" | grep -c 'no node matching /wl-off-1.pdf/')" 11
reset; media_ui bubble-gone wl-off-1.pdf; chk "bubble-gone: name absent from a read tree is rc 0" "$?" 0
reset; media_ui not-failed; chk "not-failed: no not-sent node in a read tree is rc 0" "$?" 0
mk_sem 'echo "ACTED Tap"; exit 0'
reset; media_ui cancel-control; chk "cancel-control hit: rc 0" "$?" 0
chk "cancel-control hit: act with the cancel needle, no role" "$(sed -E 's/--pid [0-9]+ //' "$tmp/sem.calls")" 'act --regex ^(cancel upload|отменить отправку)'
chk "cancel-control hit: no click" "$(cat "$tmp/clicks")" ""
reset; media_ui has-cancel-control; chk "has-cancel-control hit: rc 0" "$?" 0
reset; media_ui bubble x; chk "bubble hit: rc 0" "$?" 0
reset; msg="$(media_ui bubble-gone wl-off-1.pdf)"; rc=$?
chk "bubble-gone: name still in the tree is rc 1 with a reason" "$rc$(printf '%s' "$msg" | grep -c 'is still in the tree')" 11
reset; msg="$(media_ui not-failed)"; rc=$?
chk "not-failed: not-sent node in the tree is rc 1 with a reason" "$rc$(printf '%s' "$msg" | grep -c 'shows the not-sent state')" 11
mk_sem 'echo "UNAVAILABLE no accessibility bus: x"; exit 2'
reset; msg="$(media_ui bubble-gone x)"; rc=$?
chk "bubble-gone: unreadable tree is NOT 'gone', rc 2" "$rc$(printf '%s' "$msg" | grep -c 'accessibility tree unavailable')" 21
reset; media_ui not-failed >/dev/null; chk "not-failed: unreadable tree is NOT 'not failed', rc 2" "$?" 2
chk "cancel needle: en / ru" "$(rx "$(cancel_needle)" 'Cancel upload')$(rx "$(cancel_needle)" 'Отменить отправку')" hithit
chk "cancel needle: not the chooser's Cancel" "$(rx "$(cancel_needle)" 'Cancel')" miss
chk "waiting needle: en / ru" "$(rx "$(waiting_needle)" 'Waiting to send…')$(rx "$(waiting_needle)" 'Ожидает отправки…')" hithit
chk "notsent needle: en / ru" "$(rx "$(notsent_needle)" 'Not sent — tap to retry')$(rx "$(notsent_needle)" 'Не отправлено — нажмите, чтобы повторить')" hithit
chk "notsent needle: not the waiting state" "$(rx "$(notsent_needle)" 'Waiting to send')" miss
# ---- a read timeout (rc 124) is retried once, as in wl_gates tree_read; the app's threads are dumped at the first miss.
# The 06.12 scn-20261206-063501 media_send_archive class: after the chooser's Open the tree read did not answer (rc 124,
# the app alive, sync rounds green), and stall_dump was not even defined in the app-send ui subprocess
# ("environment: line 10: stall_dump: command not found" in steps.tsv — the export -f list lacked stall_dump). ----
stall_dump() { echo "stall_dump $*" >>"$DUMPSF"; }
export stall_dump
export out log STAND_WL_RUN
SEMLOG="$tmp/sem.calls"; export SEMLOG
DUMPSF="$tmp/dumps"; export DUMPSF
mk_sem 'case "$(grep -c . "$SEMLOG")" in 1) exit 124;; *) echo ACTED; exit 0;; esac'
reset; : >"$tmp/dumps"; media_ui attach; rc=$?
chk "read timeout: retried once, the second read decides: rc 0" "$rc" 0
chk "read timeout: the reader was asked twice" "$(grep -c . "$tmp/sem.calls")" 2
chk "read timeout: one dump at the first miss" "$(cat "$tmp/dumps")" "stall_dump act-attach"
mk_sem 'exit 124'
reset; : >"$tmp/dumps"; media_sem_act attach "$(attach_needle)" >/dev/null 2>&1; rc=$?
chk "read timeout twice: rc 124" "$rc" 124
chk "read timeout twice: the reason names the read timeout, not the interrupted reader output" "$(grep -c 'attach: semantics missed (rc 124): the tree read did not answer within 6s' "$log")" 1
chk "read timeout twice: still exactly one dump" "$(cat "$tmp/dumps")" "stall_dump act-attach"
# the app-send ui subprocess runs media_ui through the exported functions (media_send_steps export -f): every rc 124
# call site of wl_scenario.sh must find stall_dump there, not "command not found"
mk_sem 'exit 124'
reset; : >"$tmp/dumps"
sub="$(export_fn_closure $export_roots; bash -c 'media_ui "$@"' media_ui attach 2>&1)"
chk "exported ui subprocess: no command not found on the rc 124 path" "$(printf '%s' "$sub" | grep -c 'command not found')" 0
chk "exported ui subprocess: the child records the dump" "$(cat "$tmp/dumps")" "stall_dump act-attach"
chk "exported ui subprocess: the reason names the read timeout" "$(grep -c 'attach: semantics missed (rc 124): the tree read did not answer within 6s' "$log")" 1
# ---- a miss (rc 1) saves the app's whole tree once per verb, capped per run, and names it in the reason: the 06.12
# scn-20261206-082554 sticker step missed its import button among 30 nodes and left nothing to fix it from ----
mk_sem 'case "$1" in tree) printf "1\tbutton\tshowing\t0,0,1,1\tStub node\t\n"; exit 0;; esac; echo "MISS no node of 30 matches /x/" >&2; exit 1'
rm -f "$out"/miss-*; reset; media_sem_act "make stickers from photos" x >/dev/null 2>&1; rc=$?
chk "miss dump: rc stays 1" "$rc" 1
chk "miss dump: file named after the verb" "$(ls "$out" | grep -c '^miss-make-stickers-from-photos\.txt$')" 1
chk "miss dump: the file is the tree read" "$(grep -c 'Stub node' "$out/miss-make-stickers-from-photos.txt")" 1
chk "miss dump: the reason names the dump" "$(grep -c "make stickers from photos: semantics missed (rc 1): MISS no node of 30 matches /x/; tree dump: $out/miss-make-stickers-from-photos.txt" "$log")" 1
reset; media_sem_act "make stickers from photos" x >/dev/null 2>&1
chk "miss dump: once per verb (no second tree read)" "$(grep -c '^tree' "$tmp/sem.calls")" 0
for v in a b c d; do media_sem_act "verb $v" x >/dev/null 2>&1; done
chk "miss dump: at most 3 files per run" "$(ls "$out" | grep -c '^miss-')" 3
mk_sem 'case "$1" in tree) echo TREE; exit 0;; esac; echo "UNAVAILABLE no accessibility bus: x"; exit 2'
rm -f "$out"/miss-*; reset; media_sem_act attach x >/dev/null 2>&1
chk "miss dump: an unavailable bus (rc 2) saves nothing" "$(ls "$out" | grep -c '^miss-')" 0
mk_sem 'case "$1" in tree) echo TREE; exit 0;; esac; echo ACTED; exit 0'
rm -f "$out"/miss-*; reset; media_sem_act attach x >/dev/null 2>&1
chk "miss dump: a hit saves nothing" "$(ls "$out" | grep -c '^miss-')" 0
# the media children run media_sem_act through the exported functions: the dump must work there too
mk_sem 'case "$1" in tree) echo TREE; exit 0;; esac; echo "MISS x" >&2; exit 1'
rm -f "$out"/miss-*; reset
sub="$(export_fn_closure $export_roots; bash -c 'media_ui "$@"' media_ui attach 2>&1)"
chk "miss dump in the exported ui subprocess: no command not found" "$(printf '%s' "$sub" | grep -c 'command not found')" 0
chk "miss dump in the exported ui subprocess: file written" "$(ls "$out" | grep -c '^miss-attach\.txt$')" 1
[ "$fails" = 0 ] && echo "TEST: PASS" || { echo "TEST: FAILED $fails"; exit 1; }
