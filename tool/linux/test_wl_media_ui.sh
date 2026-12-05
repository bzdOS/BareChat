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
for fn in say mask_logins sem_tree_save sem_has sem_act media_sem_act media_ui attach_needle files_needle chooser_app_re chooser_cancel_needle chooser_open_needle; do eval "$(sed -n "/^$fn() {/,/^}/p; /^$fn() { printf/p" "$src" | awk '!seen[$0]++ || 1')"; done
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
chk "hit: attach asked with the needle and no role" "$(sed -E 's/--pid [0-9]+ //' "$tmp/sem.calls")" 'act --regex ^(прикрепить файл|attach a file)'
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
# the chooser's buttons: the GTK names (mnemonic stripped) in English and Russian, not a node that merely contains the word
for t in Cancel Отмена; do printf '%s' "$t" | python3 -c "import re,sys; sys.exit(0 if re.search(sys.argv[1], sys.stdin.read(), re.I) else 1)" "$(chooser_cancel_needle)" && r=hit || r=miss; chk "cancel needle on $t" "$r" hit; done
for t in Open Открыть Select; do printf '%s' "$t" | python3 -c "import re,sys; sys.exit(0 if re.search(sys.argv[1], sys.stdin.read(), re.I) else 1)" "$(chooser_open_needle)" && r=hit || r=miss; chk "open needle on $t" "$r" hit; done
printf 'Opened files\n' | python3 -c "import re,sys; sys.exit(0 if re.search(sys.argv[1], sys.stdin.read(), re.I) else 1)" "$(chooser_open_needle)" && r=hit || r=miss
chk "open needle does not take 'Opened files'" "$r" miss
[ "$fails" = 0 ] && echo "TEST: PASS" || { echo "TEST: FAILED $fails"; exit 1; }
