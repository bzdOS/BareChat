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
  3. An advertised language the app would throw on. intl and Flutter lack some
     of them, so under lib/ a DateFormat takes dateLocaleName(...) and a
     MaterialApp takes appLocalizationsDelegates
     (lib/barechat/features/locale_fallbacks.dart).
  4. Reported, not failed: the overall picture, including how many template keys
     have no translation in ANY locale -- the strings this project added itself.

Exit 0 clean, 1 on a finding, 2 if the inputs cannot be read.
"""
import glob
import json
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
# L10N_DIR / L10N_RU_ALLOW / L10N_LIB exist so the tests can point the check at a scratch tree.
ARB_DIR = os.environ.get('L10N_DIR') or os.path.join(ROOT, 'lib', 'l10n')
# ru is not ratcheted by a number: every template key must exist in intl_ru.arb
# unless it is listed (one key per line, '#' comments) in this file. Adding a
# string to en and ru needs no edit here, so patches no longer collide on a count.
RU_ALLOW = os.environ.get('L10N_RU_ALLOW') or os.path.join(ROOT, 'scripts', 'l10n_ru_allow.txt')
LIB_DIR = os.environ.get('L10N_LIB') or os.path.join(ROOT, 'lib')
FALLBACKS = os.path.join('barechat', 'features', 'locale_fallbacks.dart')
DATE_FORMAT = re.compile(r'\bDateFormat(?:\.\w+)?\(')
# The locale comes first, or second after a literal pattern.
NAMED = re.compile(r"""\s*(?:(?:'[^'\n]*'|"[^"\n]*")\s*,\s*)?dateLocaleName\(""")
RAW_DELEGATES = re.compile(r'\bL10n\.localizationsDelegates\b')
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
# Lowered by 1 per locale (those at 2556) on 2026-11-22, WITH A REASON: commit
# c883bd2b deliberately removed the template key chatListFindOpenChatsHint (it
# dropped the chat-list search hint). Verified per locale against c883bd2b^:
# every locale lost exactly that one key and nothing else; the orphan copies
# in the locale files were removed. ru, be and uk stay at their floors (their
# counts are well above them).
# Lowered again, per locale, by the number of translated template keys that were
# deleted (688-691 each, see patch cg5d): 697 template keys that nothing in lib/,
# test/ or tool/ referenced were removed from every arb (list and method in
# /var/tmp/barechat/cg5c-unused.md). The 697 were verified one by one, not
# assumed. The 'ru' floor was deliberately NOT lowered with the rest and now
# sits above ru's count, so the ratchet reports ru until the ru number is
# decided separately. Patch cg5e then removed 6 more test-only keys
# (chatListRoomsCount*, chatListRoomsUnreadSummary, three userSettings
# display-name sentences) and lowered every floor, ru included, by its own
# drop (the number of those keys that locale had translated).
BASELINE = {
    'ar': 1864, 'az': 1864, 'be': 1864, 'bn': 1864, 'bo': 1864, 'ca': 1864, 'cs': 1864,
    'da': 1864, 'de': 1864, 'el': 1864, 'eo': 1864, 'es': 1864, 'et': 1864, 'eu': 1864,
    'fa': 1864, 'fi': 1864, 'fil': 1864, 'fr': 1864, 'ga': 1864, 'gl': 1864, 'he': 1864,
    'hi': 1864, 'hr': 1864, 'hu': 1864, 'ia': 1864, 'id': 1864, 'ie': 1864, 'it': 1864,
    'ja': 1864, 'ka': 1864, 'kab': 1864, 'ko': 1864, 'lt': 1864, 'lv': 1864, 'nb': 1864,
    'nl': 1864, 'pl': 1864, 'pt': 1864, 'pt_BR': 1864, 'pt_PT': 1864, 'ro': 1864,
    'sk': 1864, 'sl': 1864, 'sq': 1864, 'sr': 1864, 'sv': 1864, 'ta': 1864, 'te': 1864,
    'th': 1864, 'tr': 1864, 'uk': 1864, 'uz': 1864, 'vi': 1864, 'yue_Hant': 1864,
    'zh': 1864,
    'zh_Hant': 1864,
}


def ru_allowlist():
    if not os.path.exists(RU_ALLOW):
        return set()
    with open(RU_ALLOW, encoding='utf-8') as fh:
        lines = (ln.split('#', 1)[0].strip() for ln in fh)
        return {ln for ln in lines if ln}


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


def unsafe_locale_uses():
    found = []
    for path in sorted(glob.glob(os.path.join(LIB_DIR, '**', '*.dart'), recursive=True)):
        name = os.path.relpath(path, LIB_DIR)
        # The generated strings name both in their doc comments only.
        if name == FALLBACKS:
            continue
        with open(path, encoding='utf-8') as fh:
            code = ''.join('\n' if line.lstrip().startswith('//') else line for line in fh)
        for match in DATE_FORMAT.finditer(code):
            if not NAMED.match(code, match.end()):
                line = code.count('\n', 0, match.start()) + 1
                found.append(f'lib/{name}:{line}: DateFormat without dateLocaleName(...)')
        for match in RAW_DELEGATES.finditer(code):
            line = code.count('\n', 0, match.start()) + 1
            found.append(f'lib/{name}:{line}: use appLocalizationsDelegates')
    return found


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
    if 'ru' in keys_by_locale:
        gone = sorted(template - keys_by_locale['ru'] - ru_allowlist())
        for k in gone:
            regressed.append(f'ru: key {k} is in intl_en.arb but not in intl_ru.arb '
                             f'(translate it, or list it in scripts/l10n_ru_allow.txt)')
    for loc, n in sorted(counts.items()):
        if loc == 'ru':
            continue
        floor = BASELINE.get(loc)
        if floor is None:
            regressed.append(f'{loc}: {n} translated and absent from BASELINE — '
                             f'add it (a new locale file must declare where it '
                             f'starts)')
        elif n < floor:
            regressed.append(f'{loc}: {n} translated, baseline {floor} — a '
                             f'translation was removed')

    # --- 3. languages the libraries do not know ------------------------------
    unsafe = unsafe_locale_uses()

    # --- 4. the picture ------------------------------------------------------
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

    if unsafe:
        print('\ncheck_l10n_coverage: A SHIPPED LANGUAGE WOULD THROW HERE:')
        for line in unsafe:
            print(f'  {line}')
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
