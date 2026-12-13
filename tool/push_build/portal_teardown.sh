#!/bin/sh
# START_AI_HEADER
# MODULE: tool/push_build/portal_teardown.sh
# PURPOSE: When the push build service stops, unmount the xdg-document-portal FUSE mounts its runs
#   left under PB_STATE. A run killed by a signal (supersede, restart) loses its portal daemon
#   before the daemon unmounts $HOME/.cache/doc; the dead mount then pins the run directory, so
#   prune can never remove it. The service is the owner of these mounts: it ends them when it ends.
# INPUT: PB_STATE (the service environment file); PB_MOUNTS overrides /proc/self/mounts (tests);
#   PB_FUSERMOUNT overrides the unmount command (tests).
# OUTPUT: one line per unmounted mount point on stdout; exit 0 always (teardown never fails the unit).
# END_AI_HEADER
st="${PB_STATE:-/var/lib/barechat-autobuild}"
real="$(readlink -f -- "$st" 2>/dev/null)"; real="${real:-$st}"
[ -n "$real" ] && [ "$real" != / ] || exit 0
mounts="${PB_MOUNTS:-/proc/self/mounts}"
um="${PB_FUSERMOUNT:-}"
if [ -z "$um" ]; then
  if command -v fusermount3 >/dev/null 2>&1; then um="fusermount3 -uz"; else um="fusermount -uz"; fi
fi
awk -v p="$real/" '$3 == "fuse.portal" && index($2, p) == 1 { print $2 }' "$mounts" 2>/dev/null |
while IFS= read -r m; do
  if $um "$m" 2>/dev/null; then echo "portal unmounted: $m"; fi
done
exit 0
