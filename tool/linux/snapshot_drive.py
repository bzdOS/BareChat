#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Drive a debug BareChat window by what its semantics tree names.

Used by tool/linux/snapshot_capture.sh. Controls are found by label, tooltip or
value in the live semantics tree and clicked at the centre of their rectangle
(window origin is 0,0: the capture session runs the window maximised without
decoration), so no screen coordinate is written down anywhere. Text for a
field is read from stdin and typed with `xdotool type --file -`, so a password
never appears in an argument list.

  snapshot_drive.py <applog> wait  <text> [seconds]   wait until a node mentions <text>
  snapshot_drive.py <applog> click <text> [index]     click the node mentioning <text>
  snapshot_drive.py <applog> type  <text>             click the node, then type stdin into it
  snapshot_drive.py <applog> gone  <text> [seconds]   wait until no node mentions <text>

<text> prefixed with `=` must match the label exactly. Needs DISPLAY and
XAUTHORITY of the session in the environment.
"""
import os
import subprocess
import sys
import time

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', '..', 'scripts'))
import devctl_vmservice as vm  # noqa: E402


def _uri(log):
    with open(log, encoding='utf-8', errors='replace') as fh:
        found = vm.find_uri_in_text(fh.read())
    if not found:
        raise SystemExit(f'snapshot_drive: no VM Service URI in {log}')
    return vm.http_to_ws(found)


def _nodes(log):
    return vm.call(_uri(log), 'ext.barechat.semantics', {}, timeout=30).get('nodes') or []


def _match(n, text):
    names = [n.get('label') or '', n.get('tooltip') or '']
    if text.startswith('='):
        return text[1:] in names
    return any(text in s for s in names)


def _hits(log, text):
    return [n for n in _nodes(log) if _match(n, text) and 'hidden' not in (n.get('flags') or [])]


def _click(n):
    l, t, r, b = n['rect']
    x, y = int((l + r) / 2), int((t + b) / 2)
    subprocess.run(['xdotool', 'mousemove', str(x), str(y), 'click', '1'], check=True)


def main():
    if len(sys.argv) < 4:
        raise SystemExit(__doc__)
    log, cmd, text = sys.argv[1:4]
    rest = sys.argv[4:]
    if cmd in ('wait', 'gone'):
        deadline = time.time() + float(rest[0] if rest else 60)
        while time.time() < deadline:
            try:
                found = bool(_hits(log, text))
            except Exception:
                found = None
            if found is not None and found == (cmd == 'wait'):
                return 0
            time.sleep(1)
        print(f'snapshot_drive: timeout ({cmd} {text!r})', file=sys.stderr)
        return 1
    hits = _hits(log, text)
    idx = int(rest[0]) if rest else 0
    if len(hits) <= idx:
        print(f'snapshot_drive: no node {idx} for {text!r} ({len(hits)} found)', file=sys.stderr)
        return 1
    _click(hits[idx])
    if cmd == 'type':
        time.sleep(0.5)
        subprocess.run(['xdotool', 'key', 'ctrl+a'], check=True)
        subprocess.run(['xdotool', 'type', '--delay', '20', '--file', '-'], check=True)
    elif cmd != 'click':
        raise SystemExit(__doc__)
    return 0


if __name__ == '__main__':
    sys.exit(main())
