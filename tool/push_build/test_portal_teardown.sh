#!/bin/bash
# Test portal_teardown.sh: only fuse.portal mounts under PB_STATE are unmounted, through a symlinked
# PB_STATE too; other mounts are left alone; the script exits 0 even when the unmount fails.
HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="${1:-$HERE/portal_teardown.sh}"
total=0; fail=0; names=""
chk() { total=$((total+1)); if [ "$2" != "$3" ]; then fail=$((fail+1)); names="$names [$1]"; printf 'FAIL %s: want [%s] got [%s]\n' "$1" "$3" "$2" >&2; fi; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/real"; ln -s "$T/real" "$T/state"
cat > "$T/mounts" <<M
portal $T/real/run-aaaaaaaaaaaa/windows/scn/x/homeB-1/.cache/doc fuse.portal rw,user_id=1003 0 0
portal $T/other/hm/.cache/doc fuse.portal rw,user_id=1003 0 0
tmpfs $T/real/run-bbbbbbbbbbbb/tmp tmpfs rw 0 0
portal $T/realx/hm/.cache/doc fuse.portal rw 0 0
M
printf '#!/bin/sh\necho "$1" >> "%s/called"\n' "$T" > "$T/um"; chmod +x "$T/um"
out="$(PB_STATE="$T/state" PB_MOUNTS="$T/mounts" PB_FUSERMOUNT="$T/um" sh "$SCRIPT")"; rc=$?
chk "exits 0" "$rc" 0
chk "unmounts only the portal under PB_STATE" "$(cat "$T/called")" "$T/real/run-aaaaaaaaaaaa/windows/scn/x/homeB-1/.cache/doc"
chk "names what it unmounted" "$(printf '%s\n' "$out" | grep -c '^portal unmounted: ')" 1
printf '#!/bin/sh\nexit 1\n' > "$T/um"
out="$(PB_STATE="$T/state" PB_MOUNTS="$T/mounts" PB_FUSERMOUNT="$T/um" sh "$SCRIPT")"; rc=$?
chk "failed unmount still exits 0" "$rc" 0
chk "failed unmount is not reported as done" "$out" ""
out="$(PB_STATE=/ PB_MOUNTS="$T/mounts" PB_FUSERMOUNT="$T/um" sh "$SCRIPT")"; rc=$?
chk "PB_STATE=/ does nothing" "$rc$out" 0
if [ "$fail" = 0 ]; then echo "test_portal_teardown: $total/$total ok"; else echo "test_portal_teardown: $((total-fail))/$total ok, $fail FAILED:$names"; exit 1; fi
