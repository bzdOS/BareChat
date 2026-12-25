#!/usr/bin/env python3

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Verify every requirements/settings.xml setting is reachable in both directions.

T0.2, seam 1 of the "plumbed but not reached" family that
check_backend_reachability.py started (see that file's docstring for the
REQ-MISC-024 bug it was written for). This is the settings-config version of
the same idea, applied both ways:

  1. declared in settings.xml, never read anywhere      -> dead config: the
     app persists a value nobody ever looks at.
  2. declared and read, but no UI control writes it      -> reachable in code
     but unreachable to the user: a feature they cannot turn on.
  3. read/written somewhere, but never declared in       -> the mirror bug of
     settings.xml at all                                    (1)+(2), and the
                                                              one that actually
                                                              cost this project
                                                              real bugs (see
                                                              below).

Why direction 3 is the valuable one
------------------------------------
`AppState.init()` only loads a persisted value into its `_bools`/`_doubles`
cache for keys that appear in the generated `kSettings` list (see
requirements/settings.xml's own module docstring and REQ-THEME-015's comment
on `reduceAnimations` in that file). A key that is read/written via
`boolOf`/`doubleOf`/`setBool`/`setDouble` but was never added to settings.xml
silently resets to its hardcoded fallback on every cold start, no matter what
the user chose — the exact bug REQ-THEME-015 already fixed once for
`reduceAnimations`/`chatBackground`. This checker's first run (2026-08-26)
found three more live instances of it (`linkPreviews`, `previewLines`,
`bubbleRadius` in lib/barechat/ui/media_settings.dart) — all three have been
registered in settings.xml as part of this change — plus a fifth key,
`mentionsOnly`, that turned out not to be a persistence bug but a routing
bug: lib/barechat/ui/chat_view.dart's "mentions only" menu item was reading
and writing a global, undeclared key instead of the real per-room
`AppState.isMentionsOnly`/`setMentionsOnly` API that room_settings.dart and
chat_list.dart already use correctly and that `AppState.shouldNotify` (the
only code that actually filters notifications) actually consults — the menu
item was a no-op dressed up with a success snackbar. Fixed in the same
change as this checker.

Why a plain grep for the key name is not enough
-------------------------------------------------
Two generated settings-page screens (lib/barechat/ui/app_settings_page.dart,
lib/barechat/ui/notification_settings_page.dart) render EVERY row in
`kSettings` generically, reading/writing each one via a loop variable
(`row.key`), never a literal string. That loop is the UI wiring itself, not
a use of any specific setting's value — the direct analogue of a same-name
FFI forwarder in check_backend_reachability.py. Because this checker only
matches LITERAL quoted keys (`.boolOf('someKey')`), that generic loop never
counts as either a "read" or a "write" for any individual key: every setting
still has to show up as a literal call somewhere to count as consumed, and
still needs a literal `setBool`/`setDouble`/`setString` call (or membership
in a page that gets a generic write loop) to count as user-controllable.

Deliberately-unexplained entries
---------------------------------
See ALLOWED below.

Usage: python3 scripts/check_settings_reachability.py
Exit 0 = every declared setting is read, and every read/write key is
         declared, or explained.
Exit 1 = at least one unexplained finding.
Exit 2 = parsed zero settings (regex drift) — a vacuous pass would be worse
         than a red build.
"""
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SETTINGS_XML = os.path.join(ROOT, 'requirements/settings.xml')
SEARCH_DIRS = [os.path.join(ROOT, 'lib'), os.path.join(ROOT, 'test'), os.path.join(ROOT, 'tool')]

# Pages whose settings page renders EVERY row generically — reading AND
# writing every key in that page via `row.key`, never a literal string. A
# key on one of these pages is user-controllable even with zero literal
# setBool/setDouble/setString call sites of its own.
GENERIC_UI_PAGES = {'settings', 'notifications'}

# key -> concrete reason. Never "not used" — say what the situation actually
# is and why it's fine to leave alone.
ALLOWED = {
    'joinDirect':
        "genuine gap, not a bug: lib/barechat/ui/chat_list.dart's "
        "_joinRoom() reads AppState().boolOf('joinDirect') to decide "
        "whether to skip the knock-fallback dialog after a failed direct "
        "join, but nothing ever writes it (no setBool call, no settings.xml "
        "entry, no deep-link/query-param wiring) and it is not in "
        "settings.xml, so it is permanently false and the skip-dialog "
        "branch is dead. The always-false fallback is the same as today's "
        "behavior either way (the confirm dialog always shows), so this is "
        "inert rather than user-visible-broken. A real fix means deciding "
        "whether 'skip the knock dialog' should be a real setting, a "
        "one-off deep-link flag, or removed outright — a product call, not "
        "a checker fix.",
    'not_a_real_setting':
        "not a setting at all: test/barechat/app_state_test.dart uses this "
        "literal string on purpose to prove stringOf() returns the empty "
        "fallback (not a throw) for a key that was never registered, "
        "rather than to read any real config.",
}

KEY_RE = re.compile(r'key="([a-zA-Z0-9_]+)"')
PAGE_RE = re.compile(r'page="([a-zA-Z0-9_]+)"')
SETTING_BLOCK_RE = re.compile(r'<setting\b[^>]*/>', re.S)


def declared_settings() -> dict:
    """key -> page, parsed straight from the XML source (not the generated
    file), so this checker also catches codegen drift on its own turf."""
    with open(SETTINGS_XML) as fh:
        text = fh.read()
    out = {}
    for block in SETTING_BLOCK_RE.findall(text):
        km = KEY_RE.search(block)
        if not km:
            continue
        pm = PAGE_RE.search(block)
        out[km.group(1)] = pm.group(1) if pm else 'settings'
    return out


def dart_sources() -> list:
    out = []
    for base in SEARCH_DIRS:
        for dirpath, _, filenames in os.walk(base):
            for name in filenames:
                if name.endswith('.dart'):
                    out.append(os.path.join(dirpath, name))
    return out


# A key is written either as a literal or as a `SettingKeys.name` constant
# (check_pref_key_literals.py requires the constant).
_KEY = r"(?:'([a-zA-Z0-9_]+)'|SettingKeys\.(\w+))"
READ_RE = re.compile(r"\.(?:boolOf|doubleOf|stringOf)\(\s*" + _KEY)
WRITE_RE = re.compile(r"\.(?:setBool|setDouble|setString)\(\s*" + _KEY)


def key_constants() -> dict:
    """SettingKeys constant name -> the key it holds."""
    out = {}
    for path in dart_sources():
        with open(path) as fh:
            text = fh.read()
        body = re.search(r'class SettingKeys\b.*?^}', text, re.M | re.S)
        if body:
            out.update(re.findall(r"static const (?:String )?(\w+)\s*=\s*'([a-zA-Z0-9_]+)'", body.group(0)))
    return out

# The trap this checker walked into, and the rule that closes it. A setting
# whose only write sits in `void _passthrough(bool v) => App.setBool('k', v);`
# looked user-controllable forever: the literal key is right there in a UI
# file, so the line counted as a control. It is not a control -- nothing calls
# the helper, so nothing the user can touch reaches the write. That is the same
# shape check_backend_reachability.py calls out in its docstring ("a forwarder
# is not a consumer; X() => _backend!.X() looks like a call and is not one"),
# and it was the one direction of THIS check that had no answer to it.
#
# Two forms are recognised, both cheap and both erring toward reporting: an
# arrow body that relays the call, and a call that appears nowhere but in the
# body of a private helper the tree never mentions again. What this still
# cannot see is a call graph through public helpers or callbacks -- stated
# here rather than pretended away, because a blind spot written down can be
# judged and one left implicit cannot.
ARROW_BODY = re.compile(r'(\w+)\s*\([^)]*\)\s*(?:async\s*)?=>')
PRIV_CALL = re.compile(r'\b(_[A-Za-z0-9_]+)\s*\(')


def uncalled_private_helpers() -> set:
    """Private helpers mentioned exactly once across the tree: the definition."""
    seen = {}
    for path in dart_sources():
        with open(path) as fh:
            for line in fh:
                for m in PRIV_CALL.finditer(line):
                    seen.setdefault(m.group(1), []).append(line)
    return {name for name, lines in seen.items() if len(lines) == 1}


def scan() -> tuple:
    orphans = uncalled_private_helpers()
    constants = key_constants()
    reads, writes = {}, {}
    for path in dart_sources():
        with open(path) as fh:
            for lineno, line in enumerate(fh, 1):
                if _is_forwarder_body(line, orphans):
                    continue
                rel = os.path.relpath(path, ROOT)
                for found, regex in ((reads, READ_RE), (writes, WRITE_RE)):
                    for m in regex.finditer(line):
                        key = m.group(1) or constants.get(m.group(2))
                        if key:
                            found.setdefault(key, []).append(f'{rel}:{lineno}')
    return reads, writes


def _is_forwarder_body(line: str, orphans: set) -> bool:
    """True when this line only relays a call from a helper nothing reaches."""
    if '=>' not in line:
        return False
    if not (READ_RE.search(line) or WRITE_RE.search(line)):
        return False
    m = ARROW_BODY.search(line)
    return m is not None and m.group(1) in orphans


def main() -> int:
    declared = declared_settings()
    if not declared:
        print('check_settings_reachability: parsed 0 settings from '
              f'{os.path.relpath(SETTINGS_XML, ROOT)} — the <setting> regex '
              'has probably drifted from the file. Failing loudly rather '
              'than reporting a vacuous pass.')
        return 2

    reads, writes = scan()

    never_read = sorted(k for k in declared if k not in reads)
    no_ui = sorted(
        k for k in declared
        if k in reads and declared[k] not in GENERIC_UI_PAGES and k not in writes
    )
    undeclared = sorted(set(reads) - set(declared))

    findings = {}
    for k in never_read:
        findings.setdefault(k, []).append('declared but never read')
    for k in no_ui:
        findings.setdefault(k, []).append(
            f"read but no UI control writes it (page=\"{declared[k]}\" has no "
            "generic write loop and no literal setBool/setDouble/setString "
            "call site)")
    for k in undeclared:
        findings.setdefault(k, []).append(
            'read/written in code but not declared in settings.xml — '
            'AppState.init() will never restore a persisted value for it '
            '(see REQ-THEME-015 in settings.xml for the bug this causes)')

    print(f'check_settings_reachability: {len(declared)} declared settings, '
          f'{len(never_read)} never read, {len(no_ui)} with no UI control, '
          f'{len(undeclared)} read/written but undeclared.')

    unexplained = {k: v for k, v in findings.items() if k not in ALLOWED}
    stale_allows = sorted(k for k in ALLOWED if k not in findings)

    if stale_allows:
        print('\nAllowlist entries with NO finding any more (remove them):')
        for k in stale_allows:
            print(f'  {k}')

    if unexplained:
        print('\nUnexplained findings:')
        for k, reasons in sorted(unexplained.items()):
            for r in reasons:
                print(f'  {k}: {r}')
        print('\nEach of these is either dead config, a feature the user '
              'cannot reach, or a setting whose persistence is silently '
              'broken because it was never registered in settings.xml. '
              'Decide which, then fix it (settings.xml + dart run '
              'tool/gen.dart, or the missing UI, or the caller) or add it '
              'to ALLOWED with a reason.')

    if unexplained or stale_allows:
        return 1
    print('OK: every setting is read, user-controllable, and declared, '
          'or explicitly explained.')
    return 0


if __name__ == '__main__':
    sys.exit(main())
