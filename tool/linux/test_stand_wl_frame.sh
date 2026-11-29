#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_TEST_STAND_WL_FRAME
# purpose: Offline test that wl_frame crops to the app client area, with stub swaymsg and grim.
# intent: Prints `TEST: OK n/n` or `TEST: FAIL k of n: <names>`, exit 0/1.
# context: STAND_TEST_WL_DIR points at another copy of tool/linux (default: this one).
# END_TEST_STAND_WL_FRAME
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"; dir="${STAND_TEST_WL_DIR:-$here}"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/bin" "$tmp/run/xdg"; : >"$tmp/run/xdg/sway-ipc.1.sock"
cat >"$tmp/tree.json" <<J
{"type":"root","nodes":[{"type":"output","nodes":[{"type":"workspace","nodes":[
 {"type":"con","pid":0,"nodes":[],"rect":{"x":0,"y":0,"width":9,"height":9}},
 {"type":"con","pid":4242,"focused":true,"nodes":[],"floating_nodes":[],
  "rect":{"x":10,"y":20,"width":804,"height":628},
  "deco_rect":{"x":10,"y":20,"width":804,"height":24},
  "window_rect":{"x":2,"y":26,"width":800,"height":600}}],"floating_nodes":[]}]}]}
J
cat >"$tmp/bin/swaymsg" <<S
#!/bin/sh
[ -e "$tmp/swayfail" ] && exit 1
cat "$tmp/\${TREE:-tree.json}"
S
printf '#!/bin/sh\necho "grim $*" >>"%s"\n' "$tmp/ev" >"$tmp/bin/grim"
chmod +x "$tmp/bin/"*; export PATH="$tmp/bin:$PATH"
n=0; bad=""
t() { local name="$1"; shift; n=$((n + 1)); "$@" >/dev/null 2>&1 || bad="$bad $name"; }
fin() { if [ -z "$bad" ]; then echo "TEST: OK $n/$n"; exit 0; fi; echo "TEST: FAIL $(echo $bad | wc -w) of $n:$bad"; exit 1; }
. "$dir/stand_wl.sh" 2>/dev/null || { n=1; bad=" stand_wl.sh-missing"; fin; }
export STAND_IO=wayland STAND_WL_RUN="$tmp/run"
: >"$tmp/ev"; wl_frame "$tmp/f.png" 2>/dev/null
t crop_exact grep -qx "grim -g 12,46 800x600 $tmp/f.png" "$tmp/ev"
t origin_recorded test "$(wl_frame_origin)" = "12 46"
# resized window: geometry is re-read at each capture
sed -i 's/"width":800,"height":600/"width":640,"height":400/' "$tmp/tree.json"
: >"$tmp/ev"; wl_frame "$tmp/g.png" 2>/dev/null
t recomputed grep -qx "grim -g 12,46 640x400 $tmp/g.png" "$tmp/ev"
# no window_rect: rect minus title height
jq 'del(..|.window_rect?)' "$tmp/tree.json" >"$tmp/t2" && mv "$tmp/t2" "$tmp/tree.json"
: >"$tmp/ev"; wl_frame "$tmp/h.png" 2>/dev/null
t deco_fallback grep -qx "grim -g 10,44 804x604 $tmp/h.png" "$tmp/ev"
# swaymsg fails: full frame plus one warning
touch "$tmp/swayfail"
: >"$tmp/ev"; wl_frame "$tmp/i.png" 2>"$tmp/err"; rc=$?
t origin_zero_on_full test "$(wl_frame_origin)" = "0 0"
t full_on_fail grep -qx "grim $tmp/i.png" "$tmp/ev"
t one_warning test "$(wc -l <"$tmp/err")" -eq 1
t rc_zero test "$rc" -eq 0
# no app view
rm "$tmp/swayfail"; echo '{"type":"root","nodes":[]}' >"$tmp/empty.json"
: >"$tmp/ev"; TREE=empty.json wl_frame "$tmp/j.png" 2>/dev/null
t full_no_view grep -qx "grim $tmp/j.png" "$tmp/ev"
fin
