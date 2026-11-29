#!/usr/bin/env python3

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Capture a screen's rendered UI structure as committable XML.

Why this exists
---------------
A UX/UI pass done by a person or an agent costs a great deal and produces
screenshots, which are evidence of one moment and cannot be diffed, queried or
regression-checked. This produces the same information as STRUCTURE: every node
the app exposes to assistive technology, with its label, its global rectangle,
its available actions, its semantic flags, and its position in the tree.

Once a screen is captured, `scripts/check_ui_snapshot.py` can answer questions
statically, for free, with no app running and no agent in the loop:

  * which tappable controls have no accessible name (a screen-reader defect AND
    the reason coordinate-free automation cannot address them),
  * which text nodes OVERLAP each other (on 2026-08-27 the message timestamp
    and status icons were found painted on top of the message body, dark on
    dark, on the app's main screen),
  * which tap targets are below the 48dp minimum,
  * which visible strings are absent from every ARB key, i.e. hardcoded English,
  * how much of a screen is actually translated in a given locale, per screen
    rather than per key,
  * runs of sibling text nodes that restate each other (the same screen shipped
    FIVE stacked italic hint lines below the message and THREE separate hints
    around one composer field).

What this is NOT
----------------
This is a RUNTIME snapshot: it records what actually rendered, which is its
whole value and also its limit. It cannot tell you about a screen nobody
captured, and a stale snapshot describes a build that no longer exists — which
is why every file records the build id and the capture time, and why
`check_ui_snapshot.py` refuses to judge a snapshot older than the sources it
describes. For what is DECLARED rather than rendered — hardcoded strings and
missing Semantics wrappers visible in the source itself — see the separate
static analyzer pass under `tool/`. The two are complementary: the analyzer is
free and instant and sees only declarations; this is accurate and sees only what
ran.

Usage:
  # with the app already running under `flutter run` (debug build required --
  # the extensions are kDebugMode-gated, so a release build exposes nothing)
  python3 scripts/ui_snapshot.py --vm-service <uri-or-flutter-run-logfile> \
      --screen login --out ui-snapshots/

Exit 0 on a captured snapshot, 1 on any failure to reach the app.
"""
import argparse
import datetime
import os
import sys
import xml.etree.ElementTree as ET

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import devctl_vmservice as vmservice  # noqa: E402

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def resolve_uri(arg: str) -> str:
    """Accept either a VM Service URI or a `flutter run` logfile to mine it from."""
    if arg.startswith('http://') or arg.startswith('ws://'):
        return vmservice.http_to_ws(arg)
    with open(arg, encoding='utf-8', errors='replace') as fh:
        found = vmservice.find_uri_in_text(fh.read())
    if not found:
        raise SystemExit(f'no VM Service URI found in {arg} — is the app running '
                         f'in DEBUG mode? a release build exposes none.')
    return vmservice.http_to_ws(found)


# A live session prints its own base URL into the tree ("Сервер: http://…"), and
# a snapshot is committed to the canon — the address of the stand must not
# travel with it. SNAPSHOT_SERVER_URL names the base URL the launch is logged
# into, so the recipe redacts exactly that string instead of guessing one; the
# default is the mask itself, so an unset variable redacts nothing rather than
# inventing an address to look for.
# The one neutral address every platform shows and writes (https, so no
# plaintext warning); SNAPSHOT_DISPLAY_URL overrides it for all callers.
DISPLAY_SERVER_DEFAULT = 'https://matrix.example.org'
SERVER_MASK = os.environ.get('SNAPSHOT_DISPLAY_URL') or DISPLAY_SERVER_DEFAULT

# The signed-in capture account never reaches a committed snapshot: its mxid and
# its display name are replaced by one fixed placeholder pair before anything is
# written (the same pair on every platform). snapshot_capture.sh exports both
# from the account it signs in with; unset, nothing is replaced.
ANON_USER = os.environ.get('SNAPSHOT_ANON_USER', '')
ANON_NAME = os.environ.get('SNAPSHOT_ANON_NAME', '')
ANON_USER_MASK = '@snapshot-user:example.org'
ANON_NAME_MASK = 'Snapshot User'


# Screen markers — at least one must be present for the capture to be valid.
# Key = screen name prefix (login, chat_list, chat_view, timeline, settings).
# Value = list of label/tooltip substrings that MUST appear on that screen.
SCREEN_MARKERS = {
    'login': ['Имя пользователя', 'Пароль', 'Username', 'Password', 'Войти в BareChat', 'Домашний сервер'],
    'chat_list': ['Поиск чатов', 'Синхронизировано', 'Все', 'Непрочитанные'],
    'chat_view': ['Понятно', 'Message options', 'Назад к комнатам', 'Сообщение...'],
    'timeline': ['Понятно', 'Message options', 'Назад к комнатам', 'Сообщение...'],
    'settings': ['Ваш публичный профиль', 'Закрыть', 'Настройки', 'Отображаемое имя', 'Сервер', 'Синхронизация'],
}


def _check_screen_marker(screen: str, nodes: list) -> tuple[bool, str]:
    """Verify the captured screen matches the expected screen by checking for required markers."""
    if not nodes:
        return False, 'no nodes returned'
    
    # Find the base screen name (e.g., 'login' from 'login-android')
    base_screen = screen.split('-')[0]
    markers = SCREEN_MARKERS.get(base_screen)
    if not markers:
        return True, f'no marker requirement for {base_screen}'
    
    # Collect all visible text (label + tooltip + value)
    texts = []
    for n in nodes:
        if n.get('label'):
            texts.append(n['label'])
        if n.get('tooltip'):
            texts.append(n['tooltip'])
        if n.get('value'):
            texts.append(n['value'])
    
    # Check if at least one marker is present
    for marker in markers:
        for text in texts:
            if marker in text:
                return True, f'marker "{marker}" found'
    
    # Report what we actually have for debugging
    sample_texts = [t for t in texts if t][:10]
    return False, f'NO REQUIRED MARKER for {base_screen} (need one of {markers}); sample texts: {sample_texts}'


def _mask(text: str) -> str:
    live = os.environ.get('SNAPSHOT_SERVER_URL', SERVER_MASK)
    # Matched without its trailing slash so the slash the app actually rendered
    # stays where it was: masking "http://host/" as a whole would swallow it and
    # write the mask for a string that ended in "/".
    base = live.rstrip('/')
    if base and base != SERVER_MASK:
        text = text.replace(base, SERVER_MASK)
    # The full mxid first, then the bare display name: the name is a substring of
    # the mxid, so this order rewrites the mxid into the placeholder mxid and
    # every remaining occurrence of the name into the placeholder name.
    if ANON_USER:
        text = text.replace(ANON_USER, ANON_USER_MASK)
    if ANON_NAME:
        text = text.replace(ANON_NAME, ANON_NAME_MASK)
    return text


def to_xml(screen: str, payload: dict) -> ET.Element:
    """Flat node list -> nested XML, reconstructed from depth/parent."""
    nodes = payload.get('nodes', [])
    attrs = {
        'name': screen,
        'buildId': str(payload.get('buildId', 'unknown')),
        'capturedAt': datetime.datetime.now().isoformat(timespec='seconds'),
        'nodeCount': str(len(nodes)),
    }
    # Window size travels with the snapshot or the snapshot cannot be compared to
    # anything. Absent (an older build's extension) is recorded as absent rather
    # than defaulted -- check_ui_snapshot refuses to ratchet an unsized snapshot,
    # which is the honest outcome: a number measured under unknown conditions is
    # not a smaller number, it is an unknown one.
    for src, dst in (('windowW', 'windowW'), ('windowH', 'windowH'),
                     ('devicePixelRatio', 'devicePixelRatio')):
        if payload.get(src) is not None:
            attrs[dst] = f'{float(payload[src]):.1f}'
    root = ET.Element('screen', attrs)

    # A node flagged `hidden` is not on the screen, and neither is anything
    # below it: its subtree is dropped with it. Keeping the subtree would be the
    # worse error of the two — an off-screen row is exactly what must not reach a
    # committed snapshot, since a server address lives in one of them.
    parent_of = {n['id']: n.get('parent') for n in nodes}
    hidden = {n['id'] for n in nodes if 'hidden' in (n.get('flags') or [])}

    def off_screen(nid) -> bool:
        seen = set()
        cur = nid
        while cur is not None and cur not in seen:
            if cur in hidden:
                return True
            seen.add(cur)
            cur = parent_of.get(cur)
        return False

    nodes = [n for n in nodes if not off_screen(n['id'])]
    # `root` was already built from `attrs`, so the count is corrected on the
    # element itself: an attribute that disagrees with the file is worse than a
    # missing one, because it looks like a measurement.
    root.set('nodeCount', str(len(nodes)))

    # The dump is emitted in pre-order, so a parent always precedes its
    # children and a single pass suffices. Nodes whose parent was filtered out
    # (a parent with no label, no value and no actions is not emitted) attach to
    # the nearest emitted ancestor instead of being dropped — losing a subtree
    # because its container was uninteresting would defeat the point.
    by_id = {}
    for n in nodes:
        el = ET.Element('node', {'id': str(n['id']), 'depth': str(n.get('depth', 0))})
        rect = n.get('rect') or [0, 0, 0, 0]
        left, top, right, bottom = (round(float(v), 1) for v in rect)
        el.set('rect', f'{left},{top},{right},{bottom}')
        el.set('w', str(round(right - left, 1)))
        el.set('h', str(round(bottom - top, 1)))
        if n.get('label'):
            el.set('label', _mask(n['label']))
        if n.get('value'):
            el.set('value', _mask(n['value']))
        # tooltip is a SEPARATE accessible name from label, and it must be written
        # here along with the TOOLTIP_ONLY marker beside it. Dropping either
        # collapses the Dart side's three states (labelled / tooltip-only /
        # nameless) into two, which makes the REASON a node was not flagged
        # unlabeled invisible: a tapped leaf with no label attribute looks like an
        # unflagged defect when it is in fact named by tooltip.
        if n.get('tooltip'):
            el.set('tooltip', _mask(n['tooltip']))
        if n.get('UNLABELED_ACTIONABLE'):
            el.set('unlabeledActionable', 'true')
        if n.get('TOOLTIP_ONLY_NOT_FINDABLE_BY_LABEL'):
            el.set('tooltipOnly', 'true')
        acts = n.get('actions') or []
        if acts:
            el.set('actions', ','.join(acts))
        flags = n.get('flags') or []
        if flags:
            el.set('flags', ','.join(flags))
        by_id[n['id']] = el

        parent_el = by_id.get(n.get('parent'))
        while parent_el is None and n.get('parent') is not None:
            break  # parent was filtered out; fall through to root
        (parent_el if parent_el is not None else root).append(el)

    return root


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument('--vm-service', required=True,
                    help='VM Service URI, or a `flutter run` logfile to mine it from')
    ap.add_argument('--screen', required=True,
                    help='name for this screen, e.g. login, chat_list, timeline')
    ap.add_argument('--out', default=os.path.join(ROOT, 'ui-snapshots'),
                    help='directory to write <screen>.xml into')
    ap.add_argument('--timeout', type=float, default=60.0)
    args = ap.parse_args()

    uri = resolve_uri(args.vm_service)
    payload = vmservice.call(uri, 'ext.barechat.semantics', {}, timeout=args.timeout)
    if not payload.get('nodes'):
        print('ui_snapshot: the app returned ZERO semantics nodes. That is not an '
              'empty screen — it means the semantics tree was unavailable. Failing '
              'rather than writing a snapshot that would read as "this screen has '
              'no controls".', file=sys.stderr)
        return 1

    # Verify we captured the correct screen
    ok, msg = _check_screen_marker(args.screen, payload['nodes'])
    if not ok:
        print(f'ui_snapshot: SCREEN MISMATCH — {msg}', file=sys.stderr)
        return 1
    print(f'ui_snapshot: screen marker OK — {msg}')

    tree = to_xml(args.screen, payload)
    ET.indent(tree, space='  ')
    os.makedirs(args.out, exist_ok=True)
    path = os.path.join(args.out, f'{args.screen}.xml')
    ET.ElementTree(tree).write(path, encoding='utf-8', xml_declaration=True)

    n = len(payload['nodes'])
    unlabeled = sum(1 for x in payload['nodes'] if x.get('UNLABELED_ACTIONABLE'))
    print(f'ui_snapshot: wrote {os.path.relpath(path, ROOT)} — {n} nodes, '
          f'{unlabeled} unlabeled-actionable, buildId={payload.get("buildId")}')
    if payload.get('buildId') in (None, 'unknown'):
        print('  NOTE: buildId is unknown, so this snapshot cannot be tied to a '
              'specific build. `flutter run` does not stamp one; a stamped build '
              'comes from `flutter build ... $(python3 scripts/devctl.py build-args)`.')
    return 0


if __name__ == '__main__':
    sys.exit(main())
