# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
#!/usr/bin/env python3
"""Refuse a locale entry for a key the template does not have.

A key that exists only in a locale file translates nothing. There is no call
site, no `L10n.of(context).thatKey`, and gen-l10n does not emit a getter for it,
so the string is unreachable at runtime by construction. It costs a line in a
file and buys nothing.

Two ways they appear, and the distinction matters:

  * STALE -- the template once had the key and a later rename or removal left
    the translation behind. Harmless, and worth removing when noticed.
  * INVENTED -- somebody added an entry for a key that never existed. This is
    the one to guard against, because it is what a translation pass produces
    when it works from a word list rather than from the template. On 2026-08-27
    a pass added 861 keys to intl_ru.arb of which 276 were real and 585 were
    invented: `accessibility`, `added`, `adjust`, `always`, `app`, all with
    plausible Russian values and no English string anywhere in the app.

Neither is caught by anything else here. The coverage checker measures the
intersection with the template, so it correctly reported 44% and was not fooled
-- but nothing rejected the other 585 lines, and a reader comparing "861 keys
added" against "coverage rose 12 points" has no way to see why those two numbers
disagree.

The ratchet is per-locale and counts orphans, not percentages: a locale may not
gain orphans. Losing them is always allowed and needs no ceremony.

Exit 0 clean, 1 on a finding, 2 if the inputs cannot be read.
"""
import glob
import json
import os
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ARB_DIR = os.path.join(ROOT, 'lib', 'l10n')
TEMPLATE = 'intl_en.arb'

# Orphan counts re-verified 2026-10-08 against origin/main.
# Originally recorded 2026-08-27 after removing the 585 invented Russian keys.
# Every entry here is a STALE key -- the template had it once. A locale may
# only ever go DOWN. Adding a locale means adding it here with the count it
# starts at, which is deliberately a moment where someone has to look.
BASELINE = {
    'ar': 4, 'az': 0, 'be': 2, 'bn': 0, 'bo': 0, 'ca': 5, 'cs': 4, 'da': 0,
    'de': 5, 'el': 0, 'eo': 3, 'es': 5, 'et': 5, 'eu': 5, 'fa': 5, 'fi': 5,
    'fil': 0, 'fr': 5, 'ga': 5, 'gl': 5, 'he': 3, 'hi': 0, 'hr': 5, 'hu': 5,
    'ia': 0, 'id': 5, 'ie': 4, 'it': 5, 'ja': 4, 'ka': 0, 'kab': 2, 'ko': 4,
    'lt': 4, 'lv': 2, 'nb': 5, 'nl': 5, 'pl': 5, 'pt': 0, 'pt_BR': 5, 'pt_PT': 4,
    'ro': 4, 'ru': 0, 'sk': 2, 'sl': 0, 'sq': 0, 'sr': 3, 'sv': 4, 'ta': 2,
    'te': 0, 'th': 0, 'tr': 4, 'uk': 5, 'uz': 2, 'vi': 1, 'yue_Hant': 0, 'zh': 5,
    'zh_Hant': 5,
}


def load(path):
    with open(path, encoding='utf-8') as fh:
        return json.load(fh)


def keys_of(data):
    """Translated keys, ignoring @-prefixed metadata."""
    return {k for k, v in data.items()
            if not k.startswith('@') and isinstance(v, str)}


def locale_of(path):
    return os.path.basename(path)[len('intl_'):-len('.arb')]


def main():
    tpl_path = os.path.join(ARB_DIR, TEMPLATE)
    if not os.path.exists(tpl_path):
        print(f'check_l10n_orphan_keys: no template at {tpl_path}',
              file=sys.stderr)
        return 2
    template_raw = load(tpl_path)
    template = keys_of(template_raw)
    if not template:
        print('check_l10n_orphan_keys: template has no strings -- refusing to '
              'call every locale key an orphan against an empty template',
              file=sys.stderr)
        return 2

    orphans, regressed, unknown = {}, [], []
    for path in sorted(glob.glob(os.path.join(ARB_DIR, 'intl_*.arb'))):
        loc = locale_of(path)
        if loc == 'en':
            continue
        try:
            data = load(path)
        except (json.JSONDecodeError, OSError) as err:
            print(f'check_l10n_orphan_keys: {os.path.basename(path)} '
                  f'unreadable: {err}', file=sys.stderr)
            return 2
        # A key present in the template only as `@key` metadata still counts as
        # known: the template owns the metadata and the string may be pending.
        extra = sorted(k for k in keys_of(data)
                       if k not in template and f'@{k}' not in template_raw)
        orphans[loc] = extra
        floor = BASELINE.get(loc)
        if floor is None:
            unknown.append((loc, len(extra)))
        elif len(extra) > floor:
            regressed.append((loc, len(extra), floor, extra))

    total = sum(len(v) for v in orphans.values())
    print(f'check_l10n_orphan_keys: {len(orphans)} locale(s), {total} key(s) '
          f'with no counterpart in the template.')

    if unknown:
        print('\ncheck_l10n_orphan_keys: LOCALE NOT IN BASELINE:')
        for loc, n in unknown:
            print(f'  {loc}: {n} orphan(s) and no recorded floor — add it, so '
                  f'a new locale declares what it starts with')
        return 1

    if regressed:
        print('\ncheck_l10n_orphan_keys: NEW ORPHAN KEYS:')
        for loc, n, floor, extra in regressed:
            print(f'  {loc}: {n} orphan(s), baseline {floor}')
            for key in extra[:10]:
                print(f'      {key}')
            if len(extra) > 10:
                print(f'      ... and {len(extra) - 10} more')
        print('\nA key the template does not have translates nothing: gen-l10n '
              'emits no getter for it, so no call site can reach it. Remove the '
              'entries, or add the string to intl_en.arb first if it is meant '
              'to exist. Raising a baseline here is not a fix -- the line would '
              'still be dead.')
        return 1

    print('\nNo locale gained an orphan key. Note this says nothing about '
          'translation quality — only that every entry corresponds to a string '
          'the app can actually ask for.')
    return 0


if __name__ == '__main__':
    sys.exit(main())
