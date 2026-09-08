#!/usr/bin/env python3

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Structural integrity check for the 58 locale ARB files in lib/l10n/.

This does NOT judge translation quality — no automated check can. It verifies
the things that break the app regardless of how good the wording is:

  * the file is valid JSON;
  * every placeholder the English template passes in is still present in the
    translation (a dropped `{count}` silently loses information the sentence
    was built around);
  * the translation introduces no placeholder the template does not supply (an
    invented `{for}` has nothing to bind to at runtime);
  * ICU plural/select blocks are balanced and use real category keywords.

Why this exists
---------------
BareChat is about to gain machine-generated translations for locales nobody on
the project can proofread. That is a deliberate, recorded decision — the
translations are labelled generated rather than verified. It is only a
defensible decision if the *structural* failure modes are caught mechanically,
because those are the ones that turn a merely-awkward translation into a
crash or a sentence with a hole in it.

Running it against the inherited FluffyChat translations found real pre-existing
defects of exactly this kind, so the check is not hypothetical.

Why this needs a real parser and not a regex
--------------------------------------------
A `\\{(\\w+)` scan looks sufficient and is not. In

    {count, plural, =1{票} other{{count} 票}}

the only argument is `count`. The `{票}` is the BODY of the `=1` category, i.e.
literal text, and `\\w` is Unicode-aware in Python so the scan happily reports
`票` as an undeclared placeholder. The same false positive fires for every
language whose singular form is a single word — Danish `=1{for}`, Greek
`{πριν}` — and a checker that cries wolf on correct translations is worse than
no checker, because people learn to ignore it and it blocks CI for no reason.

So the value is parsed properly: a `{...}` group is a placeholder reference
only when its whole content is an identifier (optionally followed by a
`plural`/`select` clause). Category bodies are recursed into as text, which is
where genuine nested references like `other{{count} 票}` are found.

Severity
--------
Two different failures, deliberately reported as such:

  * an INTRODUCED placeholder has nothing to bind to — the message references
    an argument the template never passes, which breaks at build or render time;
  * a DROPPED placeholder still compiles, but the sentence silently loses the
    value it was built around ("file too big, max is X" without the X).

Usage: python3 scripts/check_arb_integrity.py [--verbose]
Exit 0 = no structural defects. Exit 1 = at least one.
"""
import glob
import json
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
L10N = os.path.join(ROOT, 'lib/l10n')
TEMPLATE = os.path.join(L10N, 'intl_en.arb')

# Placeholder names are Dart identifiers, so deliberately ASCII-only: this is
# what keeps CJK/Greek/Cyrillic category bodies from being mistaken for
# argument names.
IDENT = r'[A-Za-z_][A-Za-z0-9_]*'
SIMPLE_RE = re.compile(r'^\s*(' + IDENT + r')\s*$')
COMPLEX_RE = re.compile(
    r'^\s*(' + IDENT + r')\s*,\s*(?:plural|select|selectordinal)\s*,(.*)$',
    re.S,
)
# `=1{`, `one{`, `other{` … the head of one category inside a plural/select.
CATEGORY_RE = re.compile(r'\s*(?:=\d+|' + IDENT + r')\s*\{')


def _split_group(text: str, start: int):
    """Given text[start] == '{', return (inner, index_after_closing_brace).

    Returns (None, len(text)) when the group never closes.
    """
    depth = 0
    for i in range(start, len(text)):
        if text[i] == '{':
            depth += 1
        elif text[i] == '}':
            depth -= 1
            if depth == 0:
                return text[start + 1:i], i + 1
    return None, len(text)


def placeholders(text: str) -> set:
    """Argument names a message actually references, ICU-aware."""
    if not isinstance(text, str):
        return set()

    found = set()

    def walk(fragment: str) -> None:
        i = 0
        while i < len(fragment):
            ch = fragment[i]
            if ch != '{':
                i += 1
                continue
            inner, after = _split_group(fragment, i)
            if inner is None:
                return  # unbalanced; reported separately
            simple = SIMPLE_RE.match(inner)
            if simple:
                found.add(simple.group(1))
            else:
                complex_ = COMPLEX_RE.match(inner)
                if complex_:
                    found.add(complex_.group(1))
                    walk_categories(complex_.group(2))
                else:
                    # Not a placeholder shape (e.g. a stray literal group) —
                    # still recurse, a nested reference may live inside.
                    walk(inner)
            i = after

    def walk_categories(fragment: str) -> None:
        """Sequence of `category{body}` pairs; only the bodies are text."""
        i = 0
        while i < len(fragment):
            m = CATEGORY_RE.match(fragment, i)
            if not m:
                i += 1
                continue
            brace = m.end() - 1
            body, after = _split_group(fragment, brace)
            if body is None:
                return
            walk(body)
            i = after

    walk(text)
    return found


# Locales whose CLDR plural rules have exactly one category ("other"). A
# translation into one of these legitimately drops a plural block: there is no
# second form to select, and "{count} 人" is the idiomatic rendering, not a
# lossy one. Flagging them made this rule report a dozen correct translations
# as defects on its first run -- and a check that cries wolf gets switched off.
NO_PLURAL_MORPHOLOGY = {
    'ja', 'ko', 'th', 'vi', 'zh', 'zh_Hant', 'yue', 'yue_Hant', 'id', 'ms',
    'ka', 'bo', 'my', 'km', 'lo',
}

# Pre-existing dropped plural forms, all inherited FluffyChat translations and
# all on the same three participant/reply/vote counters. Listed explicitly rather
# than tolerated by count, so a NEW one fails while these do not: tolerating a
# known defect by CLASS is what let a test helper absorb an unrelated overflow in
# this project once already. Fixing one means deleting its line here.
# CLDR plural category a bare integer selects, per locale family. `=1` placed
# BEFORE the category that also matches 1 is dead code: gen-l10n resolves the
# category first, so the literal branch never fires and whatever it said is lost.
# Flutter warns ("The plural part specified below is overridden by a later plural
# part") and keeps building, so the warning scrolls past in a release build and
# the intended wording silently does not ship -- "Переслать одно сообщение?" lost
# to "Переслать 1 сообщение?".
ONE_SELECTS = {'ru', 'uk', 'be', 'pl', 'cs', 'sk', 'hr', 'sr', 'lt', 'lv', 'ro',
               'ar', 'he', 'ga', 'gd', 'br', 'mt', 'sl', 'bs', 'de', 'en', 'es',
               'it', 'nl', 'pt', 'pt_BR', 'pt_PT', 'sv', 'da', 'nb', 'fi', 'et',
               'el', 'hu', 'tr', 'ca', 'eu', 'gl', 'bn', 'hi', 'fa', 'ka', 'kab'}
DEAD_LITERAL = re.compile(r'=1\s*\{')

ALLOWED_LOST_FORMS = {
    'ar:countParticipants', 'be:countParticipants', 'ca:countParticipants', 'cs:countParticipants',
    'de:countParticipants', 'eo:countParticipants', 'es:countParticipants', 'et:countParticipants',
    'eu:countParticipants', 'fa:countParticipants', 'fa:countReplies', 'fa:countVotes',
    'fi:countParticipants', 'fil:countParticipants', 'fr:countParticipants', 'ga:countParticipants',
    'gl:countParticipants', 'he:countParticipants', 'hr:countParticipants', 'hu:countParticipants',
    'ie:countParticipants', 'it:countParticipants', 'kab:countParticipants', 'lt:countParticipants',
    'nb:countParticipants', 'nl:countParticipants', 'pl:countParticipants', 'pt_BR:countParticipants',
    'pt_PT:countParticipants', 'ro:countParticipants', 'ru:countParticipants', 'sk:countParticipants',
    'sl:countParticipants', 'sr:countParticipants', 'sv:countParticipants', 'ta:countParticipants',
    'tr:countParticipants', 'uk:countParticipants', 'uz:countParticipants',
}

PLURALISED = re.compile(
    r'\{\s*(' + IDENT + r')\s*,\s*(plural|select|selectordinal)\s*,')


def icu_forms(text: str) -> set:
    """{(placeholder, kind)} for every plural/select block in the string.

    Placeholder parity alone does not notice a translation that keeps `{count}`
    and throws the plural block away: "Forward {count, plural, =1{one message}
    other{{count} messages}}" reduced to "Передать {count} сообщений" passes
    every other rule here -- the placeholder is present, the braces balance,
    there is no bogus category keyword -- while the string has silently lost
    pluralisation and renders "Передать 1 сообщений" for one message.

    That is a lossy translation of exactly the kind this file exists to catch,
    and it slipped through because balance and vocabulary were checked but
    STRUCTURE was not.
    """
    return {(m.group(1), m.group(2)) for m in PLURALISED.finditer(text)}


def unbalanced_braces(text: str) -> bool:
    if not isinstance(text, str):
        return False
    depth = 0
    for ch in text:
        if ch == '{':
            depth += 1
        elif ch == '}':
            depth -= 1
            if depth < 0:
                return True
    return depth != 0


def messages(arb: dict) -> dict:
    """Message entries only — `@`-prefixed keys are metadata, `@@` are config."""
    return {k: v for k, v in arb.items()
            if not k.startswith('@') and isinstance(v, str)}


def main() -> int:
    verbose = '--verbose' in sys.argv

    try:
        with open(TEMPLATE) as fh:
            template = json.load(fh)
    except (OSError, json.JSONDecodeError) as err:
        print(f'check_arb_integrity: cannot read the template '
              f'{os.path.relpath(TEMPLATE, ROOT)}: {err}')
        return 2

    en = messages(template)
    if not en:
        print('check_arb_integrity: template has no messages — refusing to '
              'report a vacuous pass.')
        return 2

    breakage = {}   # references an argument the template never passes
    lossy = {}      # compiles, but silently omits a supplied value
    checked = 0
    locales = 0

    for path in sorted(glob.glob(os.path.join(L10N, 'intl_*.arb'))):
        locale = os.path.basename(path)[len('intl_'):-len('.arb')]
        if locale == 'en':
            continue
        locales += 1
        try:
            with open(path) as fh:
                arb = json.load(fh)
        except json.JSONDecodeError as err:
            breakage.setdefault(locale, []).append(f'invalid JSON: {err}')
            continue
        except OSError as err:
            breakage.setdefault(locale, []).append(f'unreadable: {err}')
            continue

        for key, value in messages(arb).items():
            if key not in en:
                # A translation for a key the template dropped. Harmless dead
                # weight, not a structural defect — gen-l10n ignores it.
                continue
            checked += 1
            want, got = placeholders(en[key]), placeholders(value)
            missing, extra = want - got, got - want
            if extra:
                breakage.setdefault(locale, []).append(
                    f'{key}: references {sorted(extra)}, which the template '
                    f'never passes')
            if unbalanced_braces(value):
                breakage.setdefault(locale, []).append(
                    f'{key}: unbalanced braces')
            if missing:
                lossy.setdefault(locale, []).append(
                    f'{key}: omits {sorted(missing)} that the template supplies')
            # Structure, not just vocabulary: a translation may add a plural form
            # the template lacks (Russian needs one where English does not), but
            # dropping one the template HAS loses pluralisation silently.
            # A `=1` branch that appears before a `one` branch, in a locale
            # where 1 selects `one`, can never be reached.
            if (locale in ONE_SELECTS and DEAD_LITERAL.search(value)
                    and re.search(r'=1\s*\{', value)
                    and re.search(r'(?<![A-Za-z])one\s*\{', value)
                    and value.index('=1') < re.search(r'(?<![A-Za-z])one\s*\{', value).start()):
                lossy.setdefault(locale, []).append(
                    f'{key}: has a `=1` branch before `one`, which selects 1 in '
                    f'this locale — the literal branch is unreachable and its '
                    f'wording never ships')
            lost_forms = (set()
                          if locale in NO_PLURAL_MORPHOLOGY
                          or f'{locale}:{key}' in ALLOWED_LOST_FORMS
                          else icu_forms(en[key]) - icu_forms(value))
            if lost_forms:
                lossy.setdefault(locale, []).append(
                    f'{key}: drops the ' +
                    ', '.join(f'{kind} form on {{{name}}}'
                              for name, kind in sorted(lost_forms)) +
                    ' that the template has, so the string no longer varies '
                    'with it')

    n_break = sum(len(v) for v in breakage.values())
    n_lossy = sum(len(v) for v in lossy.values())
    print(f'check_arb_integrity: {locales} locales, {checked} translated '
          f'messages checked — {n_break} broken, {n_lossy} lossy.')

    def dump(title, bucket, note):
        if not bucket:
            return
        print(f'\n{title}')
        for locale in sorted(bucket):
            errs = bucket[locale]
            shown = errs if verbose else errs[:3]
            print(f'  {locale} ({len(errs)}):')
            for err in shown:
                print(f'    {err}')
            if not verbose and len(errs) > len(shown):
                print(f'    ... {len(errs) - len(shown)} more (--verbose)')
        print(f'  -> {note}')

    dump('BROKEN — will not bind at runtime:', breakage,
         'fix the translation, or delete the key from that locale so it falls '
         'back to English. A missing translation is strictly better than a '
         'broken one.')
    dump('LOSSY — compiles, but the sentence loses a value it was built around:',
         lossy,
         'usually a translator rephrasing the sentence without the number/name. '
         'Reword it to carry the placeholder, or drop the key to fall back.')

    if breakage or lossy:
        return 1

    print('OK: no structural defects.')
    return 0


if __name__ == '__main__':
    sys.exit(main())
