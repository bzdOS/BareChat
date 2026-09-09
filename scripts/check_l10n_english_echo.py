# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
#!/usr/bin/env python3
"""Refuse a "translation" that is just the English string copied.

Flutter already falls back to the template locale for a missing key, so an entry
whose value equals the English one changes nothing a user sees. What it does
change is the coverage number: it counts as translated. That makes it the exact
shape of failure this project has hit before under a different name -- a metric
rising while the thing it is supposed to measure does not.

It is also the cheapest way for a well-meaning translation pass to appear
finished. Copying is faster than translating, produces no error anywhere, and
survives every other check in this repository: the JSON is valid, the ICU
placeholders match perfectly, `flutter gen-l10n` is happy, and the coverage
checker reports progress. Nothing distinguishes it from real work except reading
the strings.

Not every identical value is a copy, and the ones that are not are numerous
enough that a naive check would cry wolf and be switched off:

  * proper nouns and product names -- Matrix, Element, GitHub, Tor;
  * strings that are the same word in both languages, which is common for
    Latin-script locales and for loanwords elsewhere;
  * a lone emoji, a punctuation mark, a format placeholder on its own
    (`{count}`), a URL, a version number;
  * short technical tokens that are conventionally left untranslated.

So the rule is not "identical is forbidden" but "identical is forbidden where
the string is long enough, and contains enough letters, that a genuine
translation would have changed it". A locale in a non-Latin script has no excuse
at all for a long identical string: if the target language does not use the Latin
alphabet, an identical multi-word value is a copy.

Exit 0 clean, 1 on a finding, 2 if the inputs cannot be read.

`--porcelain` prints one `locale:key` line per finding and nothing else, with
the same exit codes. The grouped default output exists because a human reading
it needs the value and the script's reasoning, but that shape has already cost
this project a real miss: the per-locale header reads
`  he (non-Latin script, 1 finding(s)):` with the key on an indented line under
it, so a coordinator who grepped the output for `he:appVersionLabel` -- the
exact form used in ALLOWED, and the form a person would naturally search --
matched nothing and merged the branch. The finding was there; the format hid
it. The default output also truncates each locale to eight rows with an
`... and N more` line, so grep against it can miss a finding that IS spelled
out elsewhere in the same run. Porcelain has no headers, no truncation and no
prose, so a naive grep for a locale or a `locale:key` pair cannot come back
empty while the finding exists.
"""
import glob
import json
import os
import re
import sys
import unicodedata

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ARB_DIR = os.path.join(ROOT, 'lib', 'l10n')
TEMPLATE = 'intl_en.arb'

# Locales whose written form is not Latin. An identical multi-word value in one
# of these is a copy with no plausible innocent reading, so they are held to the
# strict threshold below.
NON_LATIN = {
    'ar', 'be', 'bn', 'bo', 'el', 'fa', 'he', 'hi', 'ja', 'ka', 'ko', 'ru',
    'sr', 'ta', 'te', 'th', 'uk', 'yue', 'yue_Hant', 'zh', 'zh_Hant',
}

# Word counts at which an identical value stops being explicable.
MIN_WORDS_NON_LATIN = 2
MIN_WORDS_LATIN = 4

# Values that are legitimately identical whatever the locale.
EXEMPT_EXACT = {
    'Matrix', 'Element', 'FluffyChat', 'BareChat', 'GitHub', 'GitLab', 'Tor',
    'OK', 'Ok', 'ID', 'URL', 'PIN', 'SSO', 'QR', 'E2EE', 'Emoji', 'emoji',
    'Matrix ID', 'Matrix-ID', 'Homeserver', 'homeserver',
}

# Values consisting only of these are structural, not prose.
STRUCTURAL = re.compile(
    r'^[\s\d\W]*$'                      # digits, spaces, punctuation only
    r'|^\{[A-Za-z_][A-Za-z0-9_]*\}$'    # a bare placeholder
    r'|^https?://'                      # a URL
    r'|^[a-z_]+$'                       # a lone snake_case token
)

# Per-locale allowances for a specific key, when a human decided the identical
# value is correct. Format: 'locale:key'. Keep the reason in the comment.
ALLOWED = {
    # 'BareChat v{version}' -- a brand name, the letter v and a placeholder. There
    # is nothing in it to translate, and after ICU stripping it reads as two
    # words, which is why the length rule reaches it.
    'ru:appVersionLabel',
    'zh:appVersionLabel',
    'uk:appVersionLabel',
    'be:appVersionLabel',
    'ar:appVersionLabel',
    'bn:appVersionLabel',
    'hi:appVersionLabel',
    'he:appVersionLabel',
    'el:appVersionLabel',
    'bo:appVersionLabel',
    'ja:appVersionLabel',
    'ka:appVersionLabel',
    'ko:appVersionLabel',
    'ta:appVersionLabel',
    'yue_Hant:appVersionLabel',
    'zh_Hant:appVersionLabel',
    'te:appVersionLabel',
    'th:appVersionLabel',
    # Norwegian Bokmal imperative of "sende" (to send) is "send" -- a genuine
    # cognate identical to the English imperative, not a copy-paste artifact.
    'nb:chatViewCmdLennyDesc',
    # Danish imperative of "at sende" (to send) is "Send" -- identical to the
    # English imperative, a genuine cognate, not a copy-paste artifact.
    'da:chatViewCmdLennyDesc',
}


def load(path):
    with open(path, encoding='utf-8') as fh:
        return json.load(fh)


def words(text):
    return [w for w in re.split(r'\s+', text.strip()) if w]


# ICU machinery is not prose and must be removed before judging a string. The
# names inside {placeholders} are English identifiers by definition -- counting
# their letters made `'{date}, {timeOfDay}'` look like four translatable words in
# seven locales, which is a checker reporting its own input format as a defect.
ICU = re.compile(r'\{[^{}]*\}|\b(?:plural|select|other|one|few|many|zero|two)\b'
                 r'|[=#]\d*')


def prose(text):
    """The human-readable part: ICU structure and placeholders stripped."""
    stripped = text
    # repeat: nested plural forms leave outer braces behind on one pass
    for _ in range(4):
        new = ICU.sub(' ', stripped)
        if new == stripped:
            break
        stripped = new
    return stripped


def has_letters(text, minimum=3):
    return sum(1 for ch in text if unicodedata.category(ch).startswith('L')) >= minimum


def locale_of(path):
    return os.path.basename(path)[len('intl_'):-len('.arb')]


def main(argv=()):
    porcelain = '--porcelain' in argv
    tpl_path = os.path.join(ARB_DIR, TEMPLATE)
    if not os.path.exists(tpl_path):
        print(f'check_l10n_english_echo: no template at {tpl_path}', file=sys.stderr)
        return 2
    template = {k: v for k, v in load(tpl_path).items()
                if not k.startswith('@') and isinstance(v, str)}
    if not template:
        print('check_l10n_english_echo: template has no strings -- nothing to '
              'compare against, refusing to report a clean result',
              file=sys.stderr)
        return 2

    findings = []
    scanned = 0
    for path in sorted(glob.glob(os.path.join(ARB_DIR, 'intl_*.arb'))):
        loc = locale_of(path)
        if loc == 'en':
            continue
        try:
            data = load(path)
        except (json.JSONDecodeError, OSError) as err:
            print(f'check_l10n_english_echo: {os.path.basename(path)} '
                  f'unreadable: {err}', file=sys.stderr)
            return 2
        threshold = (MIN_WORDS_NON_LATIN if loc in NON_LATIN
                     else MIN_WORDS_LATIN)
        for key, value in data.items():
            if key.startswith('@') or not isinstance(value, str):
                continue
            english = template.get(key)
            if english is None or value != english:
                continue
            scanned += 1
            if f'{loc}:{key}' in ALLOWED:
                continue
            if value.strip() in EXEMPT_EXACT or STRUCTURAL.match(value.strip()):
                continue
            body = prose(value)
            if not has_letters(body):
                continue
            if len(words(body)) < threshold:
                continue
            findings.append((loc, key, value))

    # One line per finding, in a stable order, and nothing else on stdout --
    # not the scanned count, not the closing prose. Anything else printed here
    # would be a line a consumer has to learn to skip.
    if porcelain:
        for loc, key, _value in sorted(findings):
            print(f'{loc}:{key}')
        return 1 if findings else 0

    print(f'check_l10n_english_echo: {scanned} value(s) identical to the '
          f'English template across all locales.')

    if findings:
        print(f'\ncheck_l10n_english_echo: {len(findings)} of them are long '
              f'enough that a real translation would have changed the text:')
        by_locale = {}
        for loc, key, value in findings:
            by_locale.setdefault(loc, []).append((key, value))
        for loc in sorted(by_locale):
            rows = by_locale[loc]
            script = 'non-Latin script' if loc in NON_LATIN else 'Latin script'
            print(f'\n  {loc} ({script}, {len(rows)} finding(s)):')
            for key, value in rows[:8]:
                shown = value if len(value) <= 70 else value[:67] + '...'
                print(f'    {key}: {shown!r}')
            if len(rows) > 8:
                print(f'    ... and {len(rows) - 8} more')
        print('\nAn entry equal to the English one is invisible at runtime -- '
              'Flutter already falls back -- so it adds nothing except a higher '
              'coverage number. Translate it, remove it, or add it to ALLOWED '
              'with a reason if the identical value is genuinely correct. '
              'Removing it is honest; leaving it is a coverage figure that '
              'means less than it says.')
        return 1

    print('\nNo long identical values. That is not a statement that the '
          'translations are good -- only that none of them is the English '
          'string copied verbatim.')
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
