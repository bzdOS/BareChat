#!/usr/bin/env python3

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Verify every route in lib/config/routes.dart has a way in, and every
in-app navigation call points at a route that actually exists.

T0.2, seam 2 of the "plumbed but not reached" family check_backend_
reachability.py started (see that file's docstring for the REQ-MISC-024 bug
it was written for, and check_settings_reachability.py for the settings.xml
version of the same idea). This is the go_router version: a route can be
declared, fully implemented, and completely unreachable, because
lib/config/routes.dart only ever registers *what* a URL renders — nothing
about whether any code in the app ever navigates to that URL.

This has already happened twice in this exact file: read the REQ-MEDIA-034
comment above the 'media' settings route and the REQ-THEME-017/REQ-PLAT-033
comment above the 'app' settings route in lib/config/routes.dart — both
describe a fully-implemented settings screen with a route that nothing in
the running app could reach, discovered by hand while trying to verify the
screen on a real device. This checker automates that same manual discovery.

The two directions this checks
-------------------------------
1. declared in routes.dart, no `context.go`/`context.push`/`App.router.go`/
   `App.router.push` call anywhere in lib/, and not the deep-link target
   (see lib/barechat/features/deep_links.dart) -> a screen nothing can open.
2. a literal navigation call target that matches no declared route at all
   -> a button wired to a 404. This direction found a real bug on this
   checker's first run: lib/utils/platform_infos.dart's About dialog had
   `context.go('/logs')` and `context.go('/configs')` buttons left over from
   upstream FluffyChat, routing to screens BareChat never ported — tapping
   either hit go_router's unknown-route error page. Both buttons were
   removed as part of this change (no log-viewer/advanced-config screen
   exists in this codebase to route to instead).

How route paths are reconstructed
-----------------------------------
lib/config/routes.dart nests routes structurally (a GoRoute's own `routes:
[...]` children use *relative* path segments, not full paths) and this
script does not implement a real Dart parser. It reconstructs full paths the
same fuzzy-but-reviewable way as the rest of this checker family: every
`path: '...'` line's INDENTATION depth stands in for its tree depth (this
file is `dart format`-clean, so indentation is a reliable proxy for
nesting), tracked with a simple stack. If routes.dart's formatting or
nesting shape changes enough to break that assumption, this script's own
sanity check (parsed-zero-routes) will not catch it silently — the fix is to
hand-verify the printed path list against the file once, same as any other
checker in this family after a structural change nearby.

Matching a declared path against a call site
-----------------------------------------------
A declared path segment starting with `:` (e.g. `:roomid`) matches any call
site segment; a call site segment containing Dart string interpolation
(`$`) matches any declared segment. This is deliberately permissive in the
same direction check_backend_reachability.py's forwarder detection is
deliberately strict — false negatives here (missing a real dead end) are
cheaper to live with than false positives that teach people to ignore this
checker, per this project's already-learned lesson about checkers that cry
wolf on correct code.

Deliberately-unexplained entries
---------------------------------
See ALLOWED below.

Usage: python3 scripts/check_route_reachability.py
Exit 0 = every declared route is reachable, and every navigation target is
         declared, or explicitly explained.
Exit 1 = at least one unexplained finding.
Exit 2 = parsed zero routes or zero navigation calls (regex/indentation
         drift) — a vacuous pass would be worse than a red build.
"""
import json
import os
import re
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ROUTES_FILE = os.path.join(ROOT, 'lib/config/routes.dart')
LIB = os.path.join(ROOT, 'lib')

# route path -> concrete reason. Never "not used" — say what actually
# reaches it (or doesn't) and why that's fine.
ALLOWED = {
    '/': "the redirect-only bootstrap route (redirects to /bc/rooms or "
         "/bc/login) — go_router resolves it on app start, never via an "
         "explicit context.go/push call anywhere in the app.",
    '/bc/local': "the shell of the app without a Matrix account. Opened by "
                 "context.go(localHomeRoute) from the login screen's 'Continue "
                 "without an account' button and from the signed-in list's "
                 "guard when there is no account, and by a chat page's back "
                 "when nothing is under it; the path is the constant in "
                 "lib/barechat/ui/local_location.dart, not a string literal "
                 "this matcher can see. test/barechat/local_home_test.dart "
                 "opens it through the real route table.",
    '/bc/local/:conv': "one conversation of that shell. Opened by "
                       "context.push(localChatRoute(id)) in local_chat_list.dart "
                       "and local_home.dart and by the shell's own pane carry "
                       "when the window narrows; localChatRoute() builds the "
                       "path, so there is no literal here for this matcher (the "
                       "same blind spot as /bc/rooms/:roomid). "
                       "test/barechat/local_home_test.dart opens it through the "
                       "real route table.",
}

# A route is one way to a screen. Stories had none: the feed was a widget nothing
# constructed and the viewer was pushed only from it, while a scenario fixture
# mounted the feed itself and read as coverage. tool/unreached_lint.dart reads
# the syntax tree for that and for its two neighbours: a handler a widget takes
# and never calls, and a private method of the UI nothing public reaches.
#
# "file name" -> why it may stay so. A new finding is red, and so is an entry
# with no finding left.
UNREACHED = {
    'lib/barechat/ui/widgets/stories_bar.dart StoriesBar':
        "stories: no feed on any screen; the code is kept (25.12)",
    'lib/barechat/ui/widgets/stories_bar.dart _AddStorySlot': "part of the stories feed",
    'lib/barechat/ui/widgets/stories_bar.dart _StoryAvatarSlot': "part of the stories feed",
    'lib/barechat/ui/story_viewer.dart StoryViewerScreen': "opened only from the stories feed",
    'lib/barechat/ui/story_composer.dart StoryComposerPage': "opened only from the stories feed",
    'lib/barechat/ui/story_visibility_settings.dart BCStoryVisibilitySettings':
        "stories: its entry and route are out of the settings; the code is kept (25.12)",
    'lib/barechat/ui/chat_view.dart _showScheduleSendSheet':
        "Send later: the button returns with the new composer",
    'lib/barechat/ui/widgets/chat_input.dart BCInputBar.onScheduleSend':
        "Send later: the button returns with the new composer",
    'lib/barechat/ui/widgets/bubble/inputs.dart BCMessageBubbleInputs.onSelectableTap':
        "only compared with null for a tooltip and passed by nobody",
    'lib/barechat/ui/image_editor.dart BCImageEditor':
        "nothing opens it; BCImageFilterEditor is the editor in use",
    'lib/barechat/ui/image_editor.dart _CropView': "part of BCImageEditor",
    'lib/barechat/ui/widgets/loading_wrapper.dart LoadingWrapper': "nothing uses it",
}

# A schema scenario whose fixture mounts a screen no person can bring up drives
# the widget, not the app: it is NOT coverage. These are the known ones.
FIXTURES_FILE = os.path.join('test', 'barechat', 'schema_scenarios_test.dart')
NOT_COVERAGE = {'story-view', 'story-delete', 'story-compose', 'story-compose-video'}


def unreached(root: str) -> list:
    """The findings of tool/unreached_lint.dart over `root`/lib."""
    proc = subprocess.run(
        ['dart', 'run', os.path.join(ROOT, 'tool', 'unreached_lint.dart'), root],
        cwd=ROOT, capture_output=True, text=True, timeout=600)
    lines = proc.stdout.strip().splitlines()
    if proc.returncode != 0 or not lines:
        raise RuntimeError('unreached_lint did not run: ' + (proc.stderr or proc.stdout)[-600:])
    # `dart run` may put its build notice on the same line as the result
    return json.loads(lines[-1][lines[-1].index('['):])


def mounting_scenarios(text: str, screens: set) -> dict:
    """scenario id -> the unreachable screens its fixture constructs."""
    text = re.sub(r'//[^\n]*', '', text)
    builders = {}
    for m in re.finditer(r'^Fixture (\w+)\(.*?^}', text, re.M | re.S):
        built = {s for s in screens if re.search(r'\b%s\s*\(' % s, m.group(0))}
        if built:
            builders[m.group(1)] = built
    return {
        m.group(1): builders[m.group(2)]
        for m in re.finditer(r"'([\w-]+)':\s*(\w+)\(", text)
        if m.group(2) in builders
    }


def report_unreached(findings: list, fixtures: str, allowed: dict, not_coverage: set) -> list:
    """Lines to print for what is wrong; empty when nothing is."""
    found = {f"{f['file']} {f['name']}": f['kind'] for f in findings}
    out = [f'  {found[key]} {key}: no person can get to it'
           for key in sorted(found) if key not in allowed]
    out += [f'  {key}: excused but no longer found; remove the entry'
            for key in sorted(allowed) if key not in found]
    screens = {f['name'] for f in findings if f['kind'] == 'screen' and not f['name'].startswith('_')}
    mounted = mounting_scenarios(fixtures, screens)
    out += [f'  scenario {s}: its fixture mounts {", ".join(sorted(mounted[s]))}, '
            'which no person can reach; it is not coverage'
            for s in sorted(mounted) if s not in not_coverage]
    out += [f'  scenario {s}: listed as not coverage but mounts nothing unreachable; remove it'
            for s in sorted(not_coverage - set(mounted))]
    return out


PATH_RE = re.compile(r"^( *)path: '([^']*)'")


def declared_routes() -> list:
    """Returns [(full_path, line_no)], reconstructed via indentation depth."""
    out = []
    stack = []  # list of (indent, full_path)
    with open(ROUTES_FILE) as fh:
        for lineno, line in enumerate(fh, 1):
            m = PATH_RE.match(line)
            if not m:
                continue
            indent, seg = len(m.group(1)), m.group(2)
            while stack and stack[-1][0] >= indent:
                stack.pop()
            if seg.startswith('/'):
                full = seg
            else:
                parent = stack[-1][1] if stack else ''
                full = parent.rstrip('/') + '/' + seg
            stack.append((indent, full))
            out.append((full, lineno))
    return out


NAV_RE = re.compile(
    r"(?:context|App\.router|GoRouter\.of\(context\))"
    r"\.(?:go|push|pushReplacement|goNamed|pushNamed)(?:<[^>]*>)?\(\s*'([^']*)'"
)


# Room links are built by one helper, lib/barechat/ui/room_location.dart:
# roomLocation(id) is `/bc/rooms/<id>` and roomLocation(id, suffix: '/settings')
# appends the suffix. Its doc says every in-app navigation to a room goes through
# it, and nothing else uses it, so each call is a navigation to that path; the
# literal-only NAV_RE cannot see through it (12.12: all five room routes read as
# unreachable on correct code). The call may span lines and nest one call level.
ROOM_LOCATION_RE = re.compile(r"\broomLocation\(((?:[^()]|\([^()]*\))*)\)", re.S)
ROOM_SUFFIX_RE = re.compile(r"suffix:\s*'([^']*)'")
ROOM_LOCATION_FILE = os.path.join('lib', 'barechat', 'ui', 'room_location.dart')


def dart_sources() -> list:
    out = []
    for dirpath, _, filenames in os.walk(LIB):
        for name in filenames:
            if name.endswith('.dart'):
                out.append(os.path.join(dirpath, name))
    return out


def nav_targets() -> dict:
    """literal nav target -> [file:line, ...]."""
    out = {}
    for path in dart_sources():
        with open(path) as fh:
            text = fh.read()
        rel = os.path.relpath(path, ROOT)
        # Track line numbers by counting newlines up to each match start.
        for m in NAV_RE.finditer(text):
            target = m.group(1).split('?', 1)[0]  # strip an inline query string
            lineno = text.count('\n', 0, m.start()) + 1
            out.setdefault(target, []).append(f'{rel}:{lineno}')
        if rel == ROOM_LOCATION_FILE:
            continue  # the helper's own definition is not a navigation
        for m in ROOM_LOCATION_RE.finditer(text):
            sm = ROOM_SUFFIX_RE.search(m.group(1))
            target = ('/bc/rooms/$roomId' + (sm.group(1) if sm else '')).split('?', 1)[0]
            lineno = text.count('\n', 0, m.start()) + 1
            out.setdefault(target, []).append(f'{rel}:{lineno}')
    return out


def segments_match(declared: str, actual: str) -> bool:
    d = [s for s in declared.split('/') if s != '']
    a = [s for s in actual.split('/') if s != '']
    if len(d) != len(a):
        return False
    for ds, aas in zip(d, a):
        if ds == aas:
            continue
        if ds.startswith(':'):
            continue
        if '$' in aas:
            continue
        return False
    return True


def main() -> int:
    routes = declared_routes()
    targets = nav_targets()

    if not routes:
        print('check_route_reachability: parsed 0 routes from '
              f'{os.path.relpath(ROUTES_FILE, ROOT)} — the indentation-based '
              'path reconstruction has probably drifted from the file. '
              'Failing loudly rather than reporting a vacuous pass.')
        return 2
    if not targets:
        print('check_route_reachability: parsed 0 navigation calls '
              '(context.go/push, App.router.go/push) anywhere under lib/ — '
              'the call-site regex has probably drifted. Failing loudly '
              'rather than reporting a vacuous pass.')
        return 2

    # REQ-MISC-005/041: room links append `?event=<id>` and image/video/map
    # views carry all their state via `extra:`, not path segments, but that
    # doesn't change which literal PATH they navigate to — already handled
    # by nav_targets() stripping the query string and go_router matching
    # `extra:` orthogonally to the path.
    #
    # Deep links (lib/barechat/features/deep_links.dart) only ever resolve a
    # room id + optional event id and hand it to main.dart's navigateToRoom,
    # which itself performs a normal context.go('/bc/rooms/$roomId...') call
    # — so it is covered by the context.go scan above, not a second
    # reachability source in this codebase today. If deep_links.dart grows a
    # branch that navigates somewhere else directly, this comment (and this
    # checker) will go stale silently; that is a known limitation, not a bug
    # in this pass.

    unreachable = []
    for full_path, lineno in routes:
        if any(segments_match(full_path, t) for t in targets):
            continue
        unreachable.append((full_path, lineno))

    dangling = []
    declared_paths = [p for p, _ in routes]
    for target, sites in sorted(targets.items()):
        if any(segments_match(p, target) for p in declared_paths):
            continue
        dangling.append((target, sites))

    print(f'check_route_reachability: {len(routes)} declared routes, '
          f'{len(routes) - len(unreachable)} reachable, {len(unreachable)} not; '
          f'{len(targets)} distinct navigation targets, {len(dangling)} match '
          'no declared route.')

    unexplained_unreachable = [(p, l) for p, l in unreachable if p not in ALLOWED]
    unexplained_dangling = [(t, s) for t, s in dangling if t not in ALLOWED]
    stale_allows = sorted(
        k for k in ALLOWED
        if k not in {p for p, _ in unreachable} and k not in {t for t, _ in dangling}
    )

    if stale_allows:
        print('\nAllowlist entries with NO finding any more (remove them):')
        for k in stale_allows:
            print(f'  {k}')

    if unexplained_unreachable:
        print('\nDeclared routes with no context.go/push/App.router call and '
              'no deep-link path to them:')
        for p, l in unexplained_unreachable:
            print(f'  {p}  (routes.dart:{l})')

    if unexplained_dangling:
        print('\nNavigation calls whose target matches no declared route '
              '(a button wired to a 404):')
        for t, sites in unexplained_dangling:
            print(f'  {t!r}  <- {sites[0]}')

    if unexplained_unreachable or unexplained_dangling:
        print('\nEach of these is either a screen nothing can open, or a '
              'control pointing at a route that does not exist. Decide '
              'which, then wire up the missing call site, add the missing '
              'route, or add it to ALLOWED with a reason.')

    try:
        findings = unreached(ROOT)
    except (RuntimeError, OSError, subprocess.TimeoutExpired) as error:
        print(f'check_route_reachability: {error}')
        return 2
    with open(os.path.join(ROOT, FIXTURES_FILE), encoding='utf-8') as fh:
        wrong = report_unreached(findings, fh.read(), UNREACHED, NOT_COVERAGE)
    print(f'{len(findings)} screens, handlers and methods no person can get to; '
          f'scenarios that are not coverage: {", ".join(sorted(NOT_COVERAGE))}.')
    if wrong:
        print('\nWire it up, delete it, or excuse it in UNREACHED with a reason:')
        print('\n'.join(wrong))

    if unexplained_unreachable or unexplained_dangling or stale_allows or wrong:
        return 1
    print('OK: every route is reachable and every navigation target is declared, '
          'or explicitly explained.')
    return 0


if __name__ == '__main__':
    sys.exit(main())
