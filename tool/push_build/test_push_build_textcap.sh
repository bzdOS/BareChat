#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_PUSH_BUILD_TEXTCAP_TEST
# purpose: Check push_build.sh cuts verdict text by characters and caps the shared .dart_tool.
# intent: (1) the text cut (cutc) over Cyrillic text whose cut point falls inside a letter gives
#   valid UTF-8 of the right length; a step name with a stray half letter is cleaned. (2) the
#   .dart_tool cap removes only .dart_tool/flutter_build above the threshold, keeps it below, and
#   does nothing with an empty build tree. Temp dirs only; no real build tree is touched.
# context: Usage: tool/push_build/test_push_build_textcap.sh [script]. Functions are taken from the script.
# END_PUSH_BUILD_TEXTCAP_TEST
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="${1:-$HERE/push_build.sh}"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0; total=0
chk() { total=$((total+1)); if [ "$2" != "$3" ]; then fail=$((fail+1)); printf 'FAIL %s: want [%s] got [%s]\n' "$1" "$3" "$2" >&2; fi; }
# pull a function definition (one-line or multi-line) out of the script
getfn() { awk -v n="$1" '$0 ~ "^"n"\\(\\) \\{" {p=1} p {print} p && /^}/ {exit} p && /\}$/ && !/^ / && $0 !~ /\{$/ {exit}' "$SCRIPT"; }
for f in cutc clean_step cap_dart_tool; do eval "$(getfn "$f")"; done
now() { echo t; }; say() { printf '%s\n' "$*" >> "$T/say.log"; }
valid() { python3 -I -c 'import sys; sys.stdin.buffer.read().decode("utf-8")' && echo valid || echo INVALID; }

# ---- (1) character-safe cut ----
txt='ответ не пришёл на сообщение reply'   # Cyrillic letters are 2 bytes; odd N lands inside one
for n in 5 7 11 13; do
  out="$(printf '%s' "$txt" | LC_ALL=C cutc "$n" 2>/dev/null)"
  chk "cutc $n valid utf8" "$(printf '%s' "$out" | valid)" valid
  chk "cutc $n chars" "$(printf '%s' "$out" | python3 -I -c 'import sys; print(len(sys.stdin.buffer.read().decode("utf-8")))')" "$n"
done
chk "cutc ascii" "$(printf 'abcdef' | cutc 3)" abc
chk "clean_step drops stray byte" "$(clean_step "$(printf 'reply\xd0')")" reply
chk "clean_step keeps name" "$(clean_step send_text-1.x)" send_text-1.x

# ---- (2) .dart_tool cap ----
mk() { rm -rf "$T/wt"; mkdir -p "$T/wt/.dart_tool/flutter_build" "$T/state"; : > "$T/wt/.dart_tool/package_config.json"
       head -c 300000 /dev/zero > "$T/wt/.dart_tool/flutter_build/big"; }
STATE="$T/state"
mk; WT="$T/wt" PB_DART_TOOL_MAX_KB=100 cap_dart_tool
chk "above cap: flutter_build removed" "$([ -e "$T/wt/.dart_tool/flutter_build" ] && echo kept || echo gone)" gone
chk "above cap: package_config kept" "$([ -e "$T/wt/.dart_tool/package_config.json" ] && echo kept || echo gone)" kept
chk "above cap: said a line" "$(grep -c 'DART_TOOL cap' "$T/say.log")" 1
mk; WT="$T/wt" PB_DART_TOOL_MAX_KB=100000 cap_dart_tool
chk "below cap: flutter_build kept" "$([ -e "$T/wt/.dart_tool/flutter_build/big" ] && echo kept || echo gone)" kept
mk; WT="" PB_DART_TOOL_MAX_KB=1 cap_dart_tool
chk "empty WT: nothing removed" "$([ -e "$T/wt/.dart_tool/flutter_build/big" ] && echo kept || echo gone)" kept
chk "empty WT: said a line" "$(grep -c 'refusing' "$T/say.log")" 1

if [ "$fail" = 0 ]; then echo "PASS test_push_build_textcap: $total checks"; else echo "FAIL test_push_build_textcap: $fail of $total"; exit 1; fi
