#!/usr/bin/env python3

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Verify every MatrixBackend method is actually reached by app code.

The sixth member of this project's FFI checker family. The other five
(check_ffi_symbols, check_ffi_types, check_gen, check_no_double_free,
check_raw_ffi_arity) all verify that the FFI plumbing is *consistent*. None of
them verify it is *used* — and that gap hid a real, user-visible bug.

The bug it was written for
--------------------------
`barechat_get_rooms` reads matrix-sdk's `client.joined_rooms()`, which is
backed by the persisted state store. It was declared on MatrixBackend,
implemented in RustSdkBackend, and forwarded by BareChatBackend — a complete,
correct, three-layer chain. Nothing ever called it. So the chat list was only
ever populated by a sync response, and a relaunch after process death showed
an empty room list until the network came back (REQ-MISC-024).

Every checker in this family passed. `dart analyze` passed too: `unused_element`
only fires for private (`_`-prefixed) declarations, and these are public.

Why a plain "is the name mentioned?" grep is not enough
------------------------------------------------------
It isn't, and this is the whole point of the script. The name *was* mentioned:

    Future<List<BCRoom>> getRooms() => _backend!.getRooms();

That is a pure forwarder. It keeps the chain alive on paper while consuming
nothing. A reachability check that counts forwarders as uses reports this
method as live — the first version of this check did exactly that and missed
the bug it was written to find. So a same-name pass-through is treated as
plumbing, not as a consumer.

Deliberately-unused entry points
--------------------------------
Some methods genuinely should have no caller. `refreshAccessToken` is a real
example: matrix-sdk's own `handle_refresh_tokens()` is enabled on every client
builder in native/barechat_core/src/lib.rs, so the SDK refreshes tokens
internally and the Dart-side manual escape hatch is redundant by design.

Those belong in ALLOWED below, each with a reason. An allowlist entry is a
claim that someone checked; keep the reason specific enough to re-audit.

Usage: python3 scripts/check_backend_reachability.py
Exit 0 = every method is either consumed or explicitly allowed.
Exit 1 = at least one unexplained unreachable method.
"""
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
IFACE = os.path.join(ROOT, 'lib/barechat/domain/matrix_backend.dart')
LIB = os.path.join(ROOT, 'lib')

# Methods with no app-side consumer ON PURPOSE. Keep the reason concrete —
# this list is the difference between "checked and fine" and "never looked".
ALLOWED = {
    'refreshAccessToken':
        "matrix-sdk refreshes tokens itself: every ClientBuilder in "
        "native/barechat_core/src/lib.rs calls .handle_refresh_tokens(), so "
        "this Dart-side manual refresh is a redundant escape hatch.",
    'sync':
        "superseded by the syncStart() + poll design in "
        "lib/barechat/domain/sync_usecase.dart; the one-shot sync call is "
        "kept for the FFI smoke test only.",
    'verifyDevice':
        "genuinely surplus, not a gap: device verification in "
        "lib/barechat/ui/devices_page.dart runs the INTERACTIVE SAS flow "
        "(verificationStart + BCSasVerificationDialog emoji comparison). "
        "verifyDevice is the non-interactive 'just mark it trusted' path, "
        "which the UI deliberately does not offer.",
    'getProfileField':
        "surplus single-field getter: the custom-profile-fields UI reads "
        "every field at once via listCustomProfileFields() "
        "(lib/barechat/ui/user_settings.dart:165), so the per-field getter "
        "has no caller. See REQ-MISC-016.",
    'searchMessages':
        "tracked as REQ-FIND-016 (missing), not swept under the rug: in-room "
        "search is currently a pure in-memory filter over the loaded "
        "timeline (filterSearchResults in ui/chat_controller.dart), so this "
        "server-side search endpoint is unreachable AND unproven. The "
        "requirement carries the gap; remove this entry when its UI lands.",
    'deleteStory':
        "tracked as REQ-MISC-025 (missing): a story can be posted and viewed "
        "but not taken down, because this method has no UI. The requirement "
        "carries the gap; remove this entry when the delete action lands.",
}

DECL_RE = re.compile(
    r'^\s{2}(?:Future<[^>]*>|Stream<[^>]*>|void|bool|String|int|double'
    r'|[A-Z][A-Za-z0-9<>?, ]*)\s+(\w+)\s*\(',
    re.M,
)


def declared_methods() -> list:
    with open(IFACE) as fh:
        return sorted(set(DECL_RE.findall(fh.read())))


def dart_sources() -> list:
    out = []
    for dirpath, _, filenames in os.walk(LIB):
        for name in filenames:
            if name.endswith('.dart'):
                out.append(os.path.join(dirpath, name))
    return out


def is_forwarder(text: str, name: str) -> bool:
    """True for `... name(args) => target.name(args);` — plumbing, not a use.

    Matches both the arrow form and an `async =>` body. The defining trait is
    that the call target has the SAME method name as the declaration wrapping
    it, i.e. the line only relays the call onward.
    """
    pattern = (r'\b%s\s*\([^)]*\)\s*(?:async\s*)?=>\s*[\w!.\[\]$]*\.%s\s*\('
               % (re.escape(name), re.escape(name)))
    return re.search(pattern, text) is not None


def consumers(names: list) -> dict:
    call_re = re.compile(r'\.(\w+)\s*\(')
    found = {}
    for path in dart_sources():
        # The interface file declares; it never consumes.
        if os.path.abspath(path) == os.path.abspath(IFACE):
            continue
        with open(path) as fh:
            for lineno, line in enumerate(fh, 1):
                hits = {m.group(1) for m in call_re.finditer(line)}
                for name in hits & set(names):
                    if is_forwarder(line, name):
                        continue
                    rel = os.path.relpath(path, ROOT)
                    found.setdefault(name, []).append(f'{rel}:{lineno}')
    return found


def main() -> int:
    names = declared_methods()
    if not names:
        print('check_backend_reachability: parsed 0 methods from '
              f'{os.path.relpath(IFACE, ROOT)} — the declaration regex has '
              'probably drifted from the file. Failing loudly rather than '
              'reporting a vacuous pass.')
        return 2

    used = consumers(names)
    unreached = [n for n in names if n not in used]
    unexplained = [n for n in unreached if n not in ALLOWED]
    stale_allows = sorted(set(ALLOWED) - set(unreached))

    print(f'check_backend_reachability: {len(names)} MatrixBackend methods, '
          f'{len(names) - len(unreached)} consumed, {len(unreached)} not.')

    if stale_allows:
        print('\nAllowlist entries that ARE now reached (remove them):')
        for name in stale_allows:
            print(f'  {name}  -> {used[name][0]}')

    if unexplained:
        print('\nNo app-side consumer, and not in the allowlist:')
        for name in unexplained:
            print(f'  {name}')
        print('\nEach of these is wired through the whole FFI chain and reaches '
              'nothing. That is either a feature that cannot be triggered, or a '
              'method that is genuinely surplus. Decide which, then fix the '
              'caller or add it to ALLOWED with a reason.')

    if unexplained or stale_allows:
        return 1
    print('OK: every backend method is consumed or explicitly allowed.')
    return 0


if __name__ == '__main__':
    sys.exit(main())
