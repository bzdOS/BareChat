#!/usr/bin/env bash
# Install a BareChat .deb into a clean throwaway container and verify it.
# Usage: deb-in-container.sh <path.deb> [image]
# Default image: ubuntu:24.04 (must already exist locally; never pulled).
# Container runs with --rm, --network none, deb mounted read-only.
# Exit: 0 all checks pass, 2 usage, 3 image missing, other = check failure.
set -euo pipefail

DEFAULT_IMAGE="ubuntu:24.04"
usage() { echo "usage: $0 <path.deb> [image]" >&2; exit 2; }

[ $# -ge 1 ] && [ $# -le 2 ] || usage
DEB="$1"
IMAGE="${2:-$DEFAULT_IMAGE}"
[ -f "$DEB" ] || { echo "error: no such file: $DEB" >&2; usage; }
case "$DEB" in *.deb) ;; *) echo "error: not a .deb: $DEB" >&2; usage ;; esac

if ! docker image inspect "$IMAGE" >/dev/null 2>&1; then
  echo "error: image '$IMAGE' is not present locally (this script never pulls)" >&2
  exit 3
fi

DEB_ABS="$(cd "$(dirname "$DEB")" && pwd)/$(basename "$DEB")"

read -r -d '' INNER <<'INNER_EOF' || true
fail=0
check() { # name, command...
  local n="$1"; shift
  if "$@" >/dev/null 2>&1; then echo "PASS $n"; else echo "FAIL $n"; fail=1; fi
}
cp /pkg/in.deb /tmp/x.deb
if ! apt-get install -y --no-download /tmp/x.deb >/tmp/apt.log 2>&1; then
  # offline: fall back to dpkg and judge dependencies explicitly
  dpkg -i /tmp/x.deb >/tmp/dpkg.log 2>&1 || true
  if ! apt-get check >/dev/null 2>&1; then
    echo "FAIL dependencies (unmet; offline image lacks them)"; fail=1
  fi
fi
check "dpkg -s barechat" dpkg -s barechat
check "binary /usr/bin/barechat" test -x /usr/bin/barechat
check "binary /usr/lib/barechat/barechat" test -x /usr/lib/barechat/barechat
if grep -q 'not found' <<<"$(ldd /usr/lib/barechat/barechat 2>&1)"; then
  echo "FAIL ldd: missing libraries"; ldd /usr/lib/barechat/barechat 2>&1 | grep 'not found'; fail=1
else
  echo "PASS ldd: no missing libraries"
fi
check "desktop file" test -f /usr/share/applications/barechat.desktop
check "icon 256x256" test -f /usr/share/icons/hicolor/256x256/apps/barechat.png
if [ "$fail" = 0 ]; then echo "SUMMARY: all checks passed"; else echo "SUMMARY: checks FAILED"; fi
exit "$fail"
INNER_EOF

rc=0
docker run --rm --network none -v "$DEB_ABS:/pkg/in.deb:ro" "$IMAGE" bash -c "$INNER" || rc=$?
if [ "$rc" -eq 0 ]; then echo "deb-in-container: OK ($DEB in $IMAGE)"; else echo "deb-in-container: FAILED rc=$rc" >&2; fi
exit "$rc"
