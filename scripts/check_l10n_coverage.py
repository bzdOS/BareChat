# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
#!/usr/bin/env python3
"""Refuse to advertise a language the app does not actually speak.

Flutter resolves a missing key against the template locale, so an untranslated
string does not crash or show a placeholder -- it silently renders in English.
That failure mode is invisible to every test in this repository and to a
screenshot review by anyone who reads English, and it is loudest exactly where
it is least expected: two icons side by side in one header row, one labelled in
the user's language and the next in English.

That is how it was found, on 2026-08-27. A UX pass on a Russian-locale build
reported the room header carrying "Голосовой звонок" and "Видеозвонок" beside
nine English tooltips. The first reading was "hardcoded Russian strings"; the
truth was the opposite -- those two are the only ones with a Russian
translation, and the other nine fall back. Nothing rendered on screen showed it,
because tooltip text is not painted until hover.

What this checks, in order of severity:

  1. An ADVERTISED locale with zero translated strings. `L10n.supportedLocales`
     is generated from the files present in lib/l10n, so shipping a file that
     contains only `@key` metadata and no translations makes the app claim a
     language it renders entirely in English. That is a false claim, not an
     incomplete translation, and it fails.
  2. Coverage dropping below the recorded baseline for any locale.
  3. Reported, not failed: the overall picture, including how many template keys
     have no translation in ANY locale -- the strings this project added itself.

Exit 0 clean, 1 on a finding, 2 if the inputs cannot be read.
"""
import glob
import json
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ARB_DIR = os.path.join(ROOT, 'lib', 'l10n')
TEMPLATE = 'intl_en.arb'
GENERATED = os.path.join(ARB_DIR, 'l10n.dart')

# Re-recorded 2026-10-08 against origin/main, post-100% coverage push.
# Each floor is the locale's current translated-key count — the ratchet catches
# any drop below it. Template: 2644 keys; 24 have no translation in ANY locale.
# Lowered by 2 per locale on 2026-10-15, WITH A REASON, because the count
# cannot go back up on its own: commit 3031006 dropped the two dead sync-status
# keys (chatListRealtimeSyncTooltip, chatListSyncedLiveLabel) from the template
# AND from all 57 locale files — 58 files, 116 deletions — while the floors
# still counted them. Every locale then read 2 below its floor and the gate
# reported "a translation was removed" for 57 locales, describing a removal
# that was in fact a deletion of two strings nothing referenced any more. A
# floor for a key the template no longer has can only ever be a false alarm,
# so it moves down to the true count rather than standing as a wall.
# Raising a number here after a translation lands is the intended workflow;
# lowering one is a decision that needs a reason.
BASELINE = {
    'ar': 2573, 'az': 2573, 'be': 2573, 'bn': 2573, 'bo': 2573, 'ca': 2573, 'cs': 2573,
    'da': 2573, 'de': 2573, 'el': 2573, 'eo': 2573, 'es': 2573, 'et': 2573, 'eu': 2573,
    'fa': 2573, 'fi': 2573, 'fil': 2573, 'fr': 2573, 'ga': 2573, 'gl': 2573, 'he': 2573,
    'hi': 2573, 'hr': 2573, 'hu': 2573, 'ia': 2573, 'id': 2573, 'ie': 2573, 'it': 2573,
    'ja': 2573, 'ka': 2573, 'kab': 2573, 'ko': 2573, 'lt': 2573, 'lv': 2573, 'nb': 2573,
    'nl': 2573, 'pl': 2573, 'pt': 2573, 'pt_BR': 2573, 'pt_PT': 2573, 'ro': 2573,
    'ru': 2630,
    'sk': 2573, 'sl': 2573, 'sq': 2573, 'sr': 2573, 'sv': 2573, 'ta': 2573, 'te': 2573,
    'th': 2573, 'tr': 2573, 'uk': 2573, 'uz': 2573, 'vi': 2573, 'yue_Hant': 2573,
    'zh': 2573,
    'zh_Hant': 2573,
}


def load_arb(path):
    with open(path, encoding='utf-8') as fh:
        return json.load(fh)


def translated_keys(data):
    """Keys carrying an actual string, not @-prefixed metadata."""
    return {k for k, v in data.items()
            if not k.startswith('@') and isinstance(v, str) and v.strip()}


def advertised_locales():
    """Parse L10n.supportedLocales out of the generated file.

    Read from the generated Dart rather than from the file list on purpose: the
    question is what the APP claims, and that claim is what this check is about.
    If the generated file is missing, say so instead of falling back to the file
    list, which would answer a different question.
    """
    if not os.path.exists(GENERATED):
        return None
    with open(GENERATED, encoding='utf-8') as fh:
        text = fh.read()
    m = re.search(r'supportedLocales\s*=\s*<Locale>\[(.*?)\];', text, re.S)
    if not m:
        return None
    body = m.group(1)
    out = set()
    for lang, country in re.findall(r"Locale\('([\w-]+)'(?:\s*,\s*'([\w-]+)')?\)", body):
        out.add(f'{lang}_{country}' if country else lang)
    for lang, script in re.findall(
            r"Locale\.fromSubtags\(\s*languageCode:\s*'([\w-]+)'\s*,\s*"
            r"scriptCode:\s*'([\w-]+)'", body):
        out.add(f'{lang}_{script}')
    return out


def locale_of(path):
    name = os.path.basename(path)[len('intl_'):-len('.arb')]
    return name


def main():
    tpl_path = os.path.join(ARB_DIR, TEMPLATE)
    if not os.path.exists(tpl_path):
        print(f'check_l10n_coverage: no template at {tpl_path}', file=sys.stderr)
        return 2
    template = translated_keys(load_arb(tpl_path))
    if not template:
        print('check_l10n_coverage: template has no strings -- refusing to '
              'compute coverage against an empty denominator', file=sys.stderr)
        return 2

    files = sorted(glob.glob(os.path.join(ARB_DIR, 'intl_*.arb')))
    coverage, counts, keys_by_locale = {}, {}, {}
    for path in files:
        loc = locale_of(path)
        if loc == 'en':
            continue
        try:
            keys = translated_keys(load_arb(path))
        except (json.JSONDecodeError, OSError) as err:
            print(f'check_l10n_coverage: {os.path.basename(path)} unreadable: '
                  f'{err}', file=sys.stderr)
            return 2
        keys_by_locale[loc] = keys
        coverage[loc] = 100.0 * len(keys & template) / len(template)
        counts[loc] = len(keys & template)

    advertised = advertised_locales()
    if advertised is None:
        print('check_l10n_coverage: could not read L10n.supportedLocales from '
              f'{GENERATED}. Run `flutter gen-l10n` first -- guessing the '
              'advertised list from the files present would answer a different '
              'question than the one this check asks.', file=sys.stderr)
        return 2

    # --- 1. advertised but entirely untranslated -----------------------------
    # Counted against the TEMPLATE, not against the file's own key count. A file
    # can carry keys the template does not have -- stale entries left behind by a
    # renamed string, or a translation platform's scaffolding -- and those
    # translate nothing a user will ever see. An earlier version of this check
    # asked only "does the file contain any string at all", and a probe with one
    # key that was not in the template passed it while covering 0%.
    empty = sorted(loc for loc in advertised
                   if loc in keys_by_locale
                   and not (keys_by_locale[loc] & template))
    # --- 2. ratchet ----------------------------------------------------------
    regressed = []
    for loc, n in sorted(counts.items()):
        floor = BASELINE.get(loc)
        if floor is None:
            regressed.append(f'{loc}: {n} translated and absent from BASELINE — '
                             f'add it (a new locale file must declare where it '
                             f'starts)')
        elif n < floor:
            regressed.append(f'{loc}: {n} translated, baseline {floor} — a '
                             f'translation was removed')

    # --- 3. the picture ------------------------------------------------------
    everywhere_missing = set(template)
    for keys in keys_by_locale.values():
        everywhere_missing -= keys
    print(f'check_l10n_coverage: template {len(template)} strings, '
          f'{len(keys_by_locale)} other locale(s), {len(advertised)} advertised.')
    print(f'  {len(everywhere_missing)} template string(s) have no translation '
          f'in ANY locale — the strings this project added itself.')
    best = sorted(coverage.items(), key=lambda kv: -kv[1])
    if best:
        print(f'  best coverage: {best[0][0]} at {best[0][1]:.0f}%; '
              f'worst: {best[-1][0]} at {best[-1][1]:.0f}%')

    if empty:
        print('\ncheck_l10n_coverage: ADVERTISED WITH NO TRANSLATIONS AT ALL:')
        for loc in empty:
            data_keys = len(load_arb(os.path.join(ARB_DIR, f'intl_{loc}.arb')))
            print(f'  {loc}: 0 translated strings ({data_keys} metadata entries). '
                  f'Every screen renders in English while the app offers this '
                  f'language in its picker.')
        print('\nEither translate it or drop lib/l10n/intl_<loc>.arb, which is '
              'what generates the entry in L10n.supportedLocales. Offering a '
              'language and rendering English is a false claim; not offering it '
              'is merely a gap.')
        return 1

    if regressed:
        print('\ncheck_l10n_coverage: COVERAGE REGRESSION:')
        for line in regressed:
            print(f'  {line}')
        return 1

    print('\nAll advertised locales have at least one translation and none is '
          'below its baseline. That is NOT a statement that the app is '
          'translated: at these levels a user sees mostly English either way.')
    return 0


if __name__ == '__main__':
    sys.exit(main())
