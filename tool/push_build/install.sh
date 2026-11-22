#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_PUSH_BUILD_INSTALL
# purpose: Install the push-build service and timer units from the templates
#   next to this file, with the local values given as parameters.
# intent: Dry run by default: print the files it would write and the systemctl
#   commands it would run, change nothing. With --apply: write both units,
#   daemon-reload, enable --now the timer. A missing required parameter refuses.
# context: Usage: install.sh --tree DIR --env FILE --user NAME [--unit-dir DIR] [--apply]
#   --unit-dir defaults to the system unit directory. The systemctl command comes
#   from PB_SYSTEMCTL (default: systemctl) so a test can substitute it.
# END_PUSH_BUILD_INSTALL
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
SYSTEMCTL="${PB_SYSTEMCTL:-systemctl}"
TREE=""; ENVF=""; USR=""; UDIR=/etc/systemd/system; APPLY=0
die() { echo "install.sh: $*" >&2; exit 2; }
while [ $# -gt 0 ]; do
  case "$1" in
    --tree) [ $# -ge 2 ] || die "--tree needs a value"; TREE="$2"; shift 2;;
    --env) [ $# -ge 2 ] || die "--env needs a value"; ENVF="$2"; shift 2;;
    --user) [ $# -ge 2 ] || die "--user needs a value"; USR="$2"; shift 2;;
    --unit-dir) [ $# -ge 2 ] || die "--unit-dir needs a value"; UDIR="$2"; shift 2;;
    --apply) APPLY=1; shift;;
    *) die "unknown argument: $1";;
  esac
done
[ -n "$TREE" ] || die "missing --tree (automation tree)"
[ -n "$ENVF" ] || die "missing --env (environment file)"
[ -n "$USR" ] || die "missing --user"
for v in "$TREE" "$ENVF" "$USR" "$UDIR"; do
  case "$v" in *'|'*|*'&'*|*'\'*|*$'\n'*) die "unsupported character in value: $v";; esac
done
render() { sed -e "s|@TREE@|$TREE|g" -e "s|@ENVFILE@|$ENVF|g" -e "s|@USER@|$USR|g" "$1"; }
SVC="$UDIR/barechat-autobuild.service"; TMR="$UDIR/barechat-autobuild.timer"
if [ "$APPLY" = 0 ]; then
  echo "dry run (nothing changed); add --apply to install"
  echo "would write $SVC"
  echo "would write $TMR"
  echo "would run $SYSTEMCTL daemon-reload"
  echo "would run $SYSTEMCTL enable --now barechat-autobuild.timer"
  exit 0
fi
mkdir -p "$UDIR" || die "cannot create $UDIR"
render "$HERE/barechat-autobuild.service.in" > "$SVC" || die "cannot write $SVC"
render "$HERE/barechat-autobuild.timer.in" > "$TMR" || die "cannot write $TMR"
"$SYSTEMCTL" daemon-reload || die "daemon-reload failed"
"$SYSTEMCTL" enable --now barechat-autobuild.timer || die "enable failed"
echo "installed $SVC and $TMR"
