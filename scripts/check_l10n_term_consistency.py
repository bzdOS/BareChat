#!/usr/bin/env python3

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Refuse a locale that renders one core domain term as two unrelated words.

Why this exists
---------------
The 57 locale ARB files were taken to 100% key coverage by fourteen agents
working in parallel with no shared glossary. Nothing in the existing gate set
can see the predictable consequence: `space` translated as "space" in one menu
and as "ruang kerja" in the next, `room` as "kamer" here and "chat" there. Every
structural check passes -- the JSON is valid, the placeholders bind, no value is
verbatim English -- and the app still reads as though three people wrote it,
because three people did.

What it does NOT do
-------------------
It does not judge translation quality, and it cannot. It never asks whether a
rendering is *correct*; only whether ONE locale uses two mutually exclusive
words for the same English concept. A locale that renders `room` wrongly but
renders it wrongly everywhere is invisible here, by design -- that is a job for
a native speaker, and claiming otherwise would be the "metric without a quality
gate" failure this project has already paid for once. In particular this checker
can never be satisfied by *degrading* a translation: the only way to silence a
finding is to make two renderings agree, and agreeing on a bad word still leaves
the locale exactly as reviewable as before.

How a term's rendering is located without a dictionary
------------------------------------------------------
We do not know which word in a Finnish sentence means "room". We do not need
to. For an English concept T we take the set IN of English keys whose value
contains T, and the set OUT of all the others. A word of the target language is
a candidate rendering of T when it is common inside IN and rare outside it --
contrastive document frequency, computed per locale against that locale's own
file, so no bilingual resource is required.

The hard part: inflection
-------------------------
In Russian, Polish and Finnish the same noun correctly takes a dozen surface
forms, so comparing whole words would flag every inflecting language and the
checker would be switched off inside a day. Three defences, in order of how much
work they do:

  1. Candidates are counted as STEMS -- the first `STEM_LEN` characters of the
     casefolded word. "комната / комнате / комнаты / комнатой" is one stem;
     "комната" versus "чат" is two. This is a crude suffix-stripper and that is
     deliberate: it needs to be wrong in the safe direction, merging forms that
     differ rather than splitting them.
  2. Prefixing languages defeat a prefix stem, so the clitics that actually
     occur -- the Hebrew and Arabic definite article and prepositions -- are
     stripped before stemming (`CLITIC_PREFIXES`).
  3. A term that legitimately becomes a MULTI-WORD phrase ("ruang kerja",
     "salle de discussion") yields several high-scoring stems that are not
     alternatives but companions. Two stems are merged when they co-occur in
     the same value often enough (`COOCCUR_MERGE`); only stems that are
     largely mutually exclusive can be reported against each other. Without
     this rule the checker reports every locale that uses a compound, which is
     most of them.

Scripts written without spaces (Chinese, Japanese, Thai, Khmer, Tibetan ...)
have no word boundaries to tokenise on, so for those locales candidates are
character 2- and 3-grams and a shorter n-gram contained in a longer one is
merged into it. This mode is measurably noisier -- an n-gram is not a word --
so its thresholds are stricter and it is listed separately in the output.

Honest false-negative rate
--------------------------
High, and unavoidable:

  * a term used inconsistently only two or three times across 2578 keys is
    below `MIN_SUPPORT` and will not be seen -- the thresholds are set where
    the findings are confirmable by reading them, not where recall is maximal;
  * an inconsistency between two words that happen to share their first four
    characters is invisible to the stemmer;
  * a paraphrase that drops the term entirely ("join" for "join room") is
    silence, not a finding;
  * only the curated `TERMS` below are examined, and only the concepts that are
    frequent in the template. Everything else in 2578 keys is unexamined;
  * a concept anchored on a verb that also modifies other concepts' nouns is
    close to blind everywhere, not just in the locales it happens to miss.
    `verification` is the clearest case: "verify" is the same verb for
    verifying a device, a session, a backup and a key, so its rendering's
    GLOBAL frequency (the precision denominator is the stem's count across
    every key in the file, not just this concept's) is diluted by all of
    those *other* concepts' keys. Surveying every locale's own dominant
    `verification` rendering against MIN_PRECISION found it clears the floor
    in only 7 of 57 (hu, id, ka, kab, ko, pl, te) -- in the other 50 this
    concept can report nothing, split or not, regardless of how consistent or
    inconsistent the locale actually is. `encryption` is exposed to the same
    mechanism for the same reason ("encrypt" applies to messages, backups and
    keys alike). This was found while falsifying the checker (see below), not
    predicted in advance, and is left undisturbed here rather than patched,
    because widening the denominator changes what every other locale's finding
    means and deserves its own falsification pass, not a fix folded into this
    one's.

So a clean run means "no locale renders one of these fifteen terms two
incompatible ways often enough to be sure", NOT "the terminology is consistent".

`ALLOWED` holds locale/term pairs verified to be legitimate variation, in the
house style of `check_l10n_english_echo.py`. Each entry carries the reason.
Never add one to force a green result -- an unreviewed entry is worse than a
failing check, because it looks like review.

Falsified (2026-09-09)
----------------------
Ran clean on the tree as committed: 57 locales x 15 terms -> 6 split
renderings (et:session, et:space, eu:space, id:space, kab:encryption,
kab:password). All six read in full and confirmed as genuine competing
renderings, not stemmer artefacts. `nl:member` ("lid" vs "leden") was
independently re-checked key by key against the English source -- singular
English is "lid" everywhere including inside plural ICU blocks, plural English
is "leden" everywhere, no exception -- confirming the ALLOWED entry rather than
taking it on trust.

Falsified in both directions, on a real defect rather than a synthetic one:

  * First attempt (deliberately picked to learn the tool's actual limits, not
    a lucky one): changed 5 of French's 33 `verification` keys from
    "vérification" to "validation" (newVerificationRequest, verifyStart,
    devicesSettingUpVerification, loginSendVerificationCode,
    loginVerificationCodeLabel). NOT caught. Root cause traced and is now the
    false-negative bullet above, not a bug: fr's own dominant "vérification"
    never clears MIN_PRECISION (0.25, need 0.55) because "vérifier" is shared
    with the `device`/`session`/`key`/`backup` concepts, so with no reportable
    dominant stem the concept never emits a pair regardless of what the
    alternate does. Reverted before moving on (`git checkout -- lib/l10n/intl_fr.arb`);
    `git diff --stat lib/l10n/intl_fr.arb` empty afterwards.
  * Second attempt, on a concept without that entanglement: changed 6 of
    German's 39 `session` keys from "Sitzung" to the loanword "Session"
    (commandHint_discardsession, dehydrate, devicesCurrentSessionHeading,
    devicesCurrentSessionLabel, userSettingsExportSessionTitle,
    userSettingsSessionLabel) -- a realistic drift, since apps mixing German
    copy with English tech loanwords do exactly this.
      $ python3 scripts/check_l10n_term_consistency.py
      check_l10n_term_consistency: 57 locales x 15 terms — 7 split renderings.
        de:
          "session" over 39 keys:
            sitz~ in 33 keys
            sess~ in 6 keys
              commandHint_discardsession: Session verwerfen
              dehydrate: Session exportieren und Gerät löschen
      EXIT: 1
    `de` named, the exact 6 edited keys under `sess~`, count up from 6 to 7.
    Reverted (`git checkout -- lib/l10n/intl_de.arb`); re-run returned to
    "6 split renderings" with `de` absent, exit 1 from the six pre-existing
    findings only -- the injected finding, and only it, disappeared.
  * `git status --porcelain` after both reverts: empty. No `.arb` file was
    left modified by this falsification pass.

Verdict: worth keeping. It caught a real, confirmable defect and cleared on
revert, with no allowance-list entry added to force either result. Its blind
spot on verb-anchored concepts (above) is a real gap, but a gap in coverage,
not a false positive -- the six findings it does produce were all independently
verified, and `nl:member` shows it does not cry wolf on genuine inflection.

Usage: python3 scripts/check_l10n_term_consistency.py [--verbose] [--all]
Exit 0 = no reportable split. Exit 1 = at least one. Exit 2 = inputs unreadable.
"""
import glob
import json
import os
import re
import sys
import unicodedata

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
L10N = os.path.join(ROOT, 'lib', 'l10n')
TEMPLATE = os.path.join(L10N, 'intl_en.arb')

# Concepts worth holding to one rendering, chosen from what is actually frequent
# in the template (`room` 264 occurrences, `device` 195, `message` 260 ...) and
# restricted to nouns/actions that name a thing in the product's model. A word
# that is merely common English ("settings", "open") is not a term: it has no
# single correct rendering to be inconsistent about.
TERMS = {
    'room': ('room', 'rooms'),
    'space': ('space', 'spaces'),
    'device': ('device', 'devices'),
    'session': ('session', 'sessions'),
    'key': ('key', 'keys'),
    'backup': ('backup', 'backups'),
    'invitation': ('invitation', 'invitations'),
    'message': ('message', 'messages'),
    'homeserver': ('homeserver', 'homeservers'),
    # Deliberately ONE part of speech per concept. Lumping `encryption` with
    # `encrypted` reported every inflecting language, because a verbal noun and
    # a past participle are *correctly* different words ("шыфраванне" vs
    # "зашыфраваныя"); the split was in the checker's concept, not the locale.
    'encryption': ('encryption',),
    'verification': ('verification',),
    'password': ('password', 'passwords'),
    'recovery': ('recovery',),
    'sticker': ('sticker', 'stickers'),
    'member': ('member', 'members'),
}

# Languages whose orthography does not separate words with spaces. Word
# tokenisation is meaningless for these, so they use the n-gram mode.
NO_WORD_BREAKS = {
    'zh', 'zh_Hant', 'yue', 'yue_Hant', 'ja', 'th', 'km', 'lo', 'my', 'bo',
}

# Clitics glued to the front of a word, which a prefix stem would otherwise
# split into a spurious second rendering. Only the ones that actually occur in
# these files are listed; guessing at more would weaken the stemmer.
# Abjad scripts write the vowels the inflection lives in as optional letters, or
# not at all, and form plurals by rewriting the word from the inside ("جهاز" ->
# "أجهزة", "عضو" -> "أعضاء"). No prefix stem can survive that, so for these
# locales the vowel carriers and hamza forms are removed first, leaving roughly
# the consonantal root: "جهز" from both, "عض" from both. It is not a real
# morphological analyser and it over-merges; over-merging is the safe direction.
WEAK_LETTERS = {
    'ar': 'اأإآءؤئوىيةَُِّْٰـ',
    'fa': 'اأإآءؤئوىيهَُِّْٔـ',
    'he': 'אהוי',
    # Berber is not an abjad, but its morphology behaves like one here: a noun
    # marks case ("state") and number by rewriting its vowels, so tasarut /
    # tsarutt / tisura are one word and tiɣimit / tɣimit are one word. The same
    # blunt instrument applies -- drop the vowels, keep the skeleton.
    'kab': 'aeiouə',
}
# Celtic initial mutations rewrite the front of the word grammatically: lenition
# inserts an `h` after the first consonant (seomra -> sheomra, cúltaca ->
# chúltaca) and prothesis prefixes t-/n-/h- (an tseomra). Nothing downstream can
# tell those from a different word, so they are undone first. Without this rule
# Irish alone accounted for seven of the checker's findings and every one of
# them was correct grammar.
CELTIC = {'ga', 'gd', 'br', 'cy', 'gv'}
VOWELS = 'aeiou'

# Hebrew final forms are the same letter as their medial form.
HEBREW_FINALS = str.maketrans({'ם': 'מ', 'ן': 'נ', 'ץ': 'צ', 'ך': 'כ', 'ף': 'פ'})

CLITIC_PREFIXES = {
    'he': ('ומ', 'שה', 'ה', 'ב', 'ל', 'מ', 'ו', 'כ', 'ש'),
    'ar': ('وال', 'بال', 'لل', 'فال', 'ال', 'و', 'ب', 'ل', 'ف', 'ك'),
    'fa': ('ال',),
}

# Verified-legitimate locale/term pairs. `locale:term`, with the reason, which
# is the point of the entry: a bare identifier here is indistinguishable from a
# checker being silenced.
ALLOWED = frozenset({
    # Read in context before adding. The six other findings of this checker's
    # first run were confirmed to be real inconsistencies and are deliberately
    # NOT listed here: et:session, et:space, eu:space, id:space, kab:encryption,
    # kab:password. Fixing translations is a separate job from owning the gate.
    #
    # "lid" / "leden" is one Dutch noun with an irregular plural, and the
    # stemmer cannot see through a vowel change in the root. Every occurrence
    # was read: singular where English is singular, plural where plural,
    # including inside the plural blocks ("=1{1 lid} other{{count} leden}").
    'nl:member',
})

STEM_LEN = 4
# A candidate must name at least this share of the term's keys, and at least
# this many of them outright. Below it, two renderings cannot be told from one
# rendering plus a couple of paraphrases.
MIN_SUPPORT = 0.15
MIN_KEYS = 5
# ... and must be this specific to the term's keys, or it is just a common word.
MIN_PRECISION = 0.55
# Two stems appearing together in this share of the values where either appears
# are one multi-word rendering, not two competing ones.
COOCCUR_MERGE = 0.30
# A second rendering is only an ALTERNATIVE to the dominant one if this share of
# its keys do not contain the dominant rendering at all. Without this gate the
# checker reports the neighbouring noun of every compound: "paket" scored highly
# on the `sticker` keys in Azerbaijani purely because "sticker pack" exists, and
# it sat in all 20 keys the dominant "stiker" already covered.
DISJOINT_SHARE = 0.60
# Stems this close are one word under some consonant alternation the folder does
# not know about -- Azerbaijani otaq/otağ, Irish lenition, a plural -i/-e.
MAX_MERGE_EDITS = 1
# The n-gram mode has no word boundaries to lean on, so it must clear more.
NGRAM_MIN_SUPPORT = 0.25
NGRAM_MIN_PRECISION = 0.70
NGRAM_MIN_KEYS = 8

WORD_RE = re.compile(r"[^\W\d_]+", re.UNICODE)
CJK_RE = re.compile(
    r'[぀-ヿ㐀-䶿一-鿿豈-﫿'
    r'฀-๿ក-៿က-႟ༀ-࿿]+')
# Latin-script tokens embedded in any locale ("Matrix", "PIN", a URL) are the
# same string in every value that has them and carry no evidence about how the
# locale renders anything.
LATIN_RE = re.compile(r'^[a-z]+$')


def messages(arb: dict) -> dict:
    return {k: v for k, v in arb.items()
            if not k.startswith('@') and isinstance(v, str)}


def strip_icu(text: str) -> str:
    """Drop placeholder names and category keywords, keep the prose.

    `{count, plural, one{...} other{...}}` contributes `count`, `plural`,
    `one` and `other` to a word scan, and those are the same in all 58 files.
    """
    text = re.sub(r'\{\s*[A-Za-z_][A-Za-z0-9_]*\s*(?:,\s*'
                  r'(?:plural|select|selectordinal)\s*,)?', ' ', text)
    return re.sub(r'(?<![^\W\d_])(?:=\d+|zero|one|two|few|many|other)\s*\{',
                  ' ', text).replace('{', ' ').replace('}', ' ')


def fold(word: str, locale: str = '') -> str:
    """Casefold, drop combining marks, and for abjads drop the weak letters."""
    # NFC afterwards: NFD splits a Hangul syllable into jamo, which are not
    # combining marks and so survive the filter as separate letters, and "복구"
    # would otherwise be stemmed as its own decomposition.
    word = unicodedata.normalize('NFC', ''.join(
        c for c in unicodedata.normalize('NFD', word.casefold())
        if not unicodedata.combining(c)))
    if locale in CELTIC:
        if len(word) > 2 and word[1] == 'h' and word[0] not in VOWELS:
            word = word[0] + word[2:]
        elif len(word) > 2 and word[0] in 'tnh' and (
                word[1] in VOWELS or word[:2] in ('ts', 'th')):
            word = word[1:]
    if locale == 'he':
        word = word.translate(HEBREW_FINALS)
    weak = WEAK_LETTERS.get(locale)
    if weak:
        stripped = ''.join(c for c in word if c not in weak)
        # An all-weak word ("و", "היא") would vanish; keep the original then.
        if len(stripped) >= 2:
            word = stripped
    return word


def close_enough(a: str, b: str) -> bool:
    """Levenshtein distance <= MAX_MERGE_EDITS, without a dependency."""
    if abs(len(a) - len(b)) > MAX_MERGE_EDITS:
        return False
    prev = list(range(len(b) + 1))
    for i, ca in enumerate(a, 1):
        cur = [i]
        for j, cb in enumerate(b, 1):
            cur.append(min(prev[j] + 1, cur[j - 1] + 1,
                           prev[j - 1] + (ca != cb)))
        prev = cur
    return prev[-1] <= MAX_MERGE_EDITS


def tokens(value: str, locale: str) -> set:
    """Stems present in one value. Set, not list: we count keys, not hits."""
    text = strip_icu(value)
    if locale in NO_WORD_BREAKS:
        out = set()
        for run in CJK_RE.findall(text):
            for n in (2, 3):
                for i in range(len(run) - n + 1):
                    out.add(run[i:i + n])
        return out
    clitics = CLITIC_PREFIXES.get(locale, ())
    out = set()
    for raw in WORD_RE.findall(text):
        word = fold(raw, locale)
        if len(word) < 3:
            continue
        for pre in clitics:
            if word.startswith(pre) and len(word) - len(pre) >= 3:
                word = word[len(pre):]
                break
        out.add(word[:STEM_LEN])
    return out


def english_keys(en: dict) -> dict:
    """concept -> set of template keys whose value uses one of its words."""
    out = {}
    for concept, words in TERMS.items():
        pattern = re.compile(
            r'(?<![A-Za-z])(?:' + '|'.join(sorted(words, key=len, reverse=True))
            + r')(?![A-Za-z])', re.I)
        out[concept] = {k for k, v in en.items() if pattern.search(strip_icu(v))}
    return out


def merge_companions(cands: dict, inside: dict) -> list:
    """Collapse stems that co-occur into one multi-word rendering.

    `cands` is stem -> key set (restricted to the term's keys). Returns a list
    of groups, each a list of stems, ordered by the group's key coverage.
    """
    stems = sorted(cands, key=lambda s: -len(cands[s]))
    parent = {s: s for s in stems}

    def find(s):
        while parent[s] != s:
            s = parent[s]
        return s

    for i, a in enumerate(stems):
        for b in stems[i + 1:]:
            ka, kb = cands[a], cands[b]
            union = len(ka | kb)
            if union and len(ka & kb) / union >= COOCCUR_MERGE:
                parent[find(b)] = find(a)
            elif close_enough(a, b):
                parent[find(b)] = find(a)
            elif (a in b or b in a) and min(len(a), len(b)) >= 2:
                # n-gram mode: "房间" inside "房间列表" is the same rendering.
                parent[find(b)] = find(a)
    groups = {}
    for s in stems:
        groups.setdefault(find(s), []).append(s)
    return sorted(groups.values(),
                  key=lambda g: -len(set().union(*(cands[s] for s in g))))


def analyse(locale: str, loc_msgs: dict, en: dict, concept_keys: dict) -> list:
    ngram = locale in NO_WORD_BREAKS
    min_support = NGRAM_MIN_SUPPORT if ngram else MIN_SUPPORT
    min_prec = NGRAM_MIN_PRECISION if ngram else MIN_PRECISION
    min_keys = NGRAM_MIN_KEYS if ngram else MIN_KEYS

    by_key = {k: tokens(v, locale) for k, v in loc_msgs.items() if k in en}
    # The folded text of each value, for the containment test below: a stem that
    # looks like a rival rendering is usually one half of a COMPOUND written as
    # one word -- Danish "gendannelsesnøgle", Dutch "herstelsleutel", Finnish
    # "palautusavain" all contain the dominant rendering of `key` inside them,
    # and a token-level comparison cannot see that.
    if locale in NO_WORD_BREAKS:
        flat = {k: strip_icu(loc_msgs[k]) for k in by_key}
    else:
        flat = {k: ' '.join(fold(w, locale)
                            for w in WORD_RE.findall(strip_icu(loc_msgs[k])))
                for k in by_key}
    total = {}
    for stems in by_key.values():
        for s in stems:
            total[s] = total.get(s, 0) + 1

    # Candidates per concept, then ownership. The concepts overlap in English --
    # every "recovery key" key is both a `recovery` key and a `key` key -- so
    # the Estonian stem "taas" (taaste, recovery) scores on 47 of the 105 `key`
    # keys and looks like a rival rendering of `key`. It is not: it is the
    # rendering of a DIFFERENT term that happens to stand next to this one. A
    # stem is therefore assigned to the single concept it discriminates best,
    # and is not considered a candidate for any other. This costs recall -- an
    # inconsistency in a term whose keys are a subset of another term's can be
    # attributed to the wrong concept and vanish -- and buys the difference
    # between eight findings and twenty.
    per_concept = {}
    for concept in sorted(TERMS):
        inside = {k: by_key[k] for k in concept_keys[concept] if k in by_key}
        if len(inside) < min_keys * 2:
            continue
        hits = {}
        for k, stems in inside.items():
            for s in stems:
                hits.setdefault(s, set()).add(k)
        cands = {}
        for s, ks in hits.items():
            support = len(ks) / len(inside)
            precision = len(ks) / total[s]
            if len(ks) >= min_keys and support >= min_support:
                # Ownership is decided over a pool that ignores the precision
                # floor: it is a comparison between concepts, not a detection,
                # and a term whose keys are a SUBSET of another's can never
                # clear precision on its own keys. Estonian "taas" covers
                # 42/42 `recovery` keys at precision 0.54 -- under the floor,
                # so requiring it here left the stem unowned and it went on to
                # be reported as a rival rendering of `key`.
                cands[s] = (ks, support * precision,
                            precision >= min_prec)
        per_concept[concept] = (inside, cands)

    owner = {}
    for concept, (_, cands) in per_concept.items():
        for s, (_, score, _reportable) in cands.items():
            if s not in owner or score > owner[s][1]:
                owner[s] = (concept, score)

    findings = []
    for concept in sorted(per_concept):
        if f'{locale}:{concept}' in ALLOWED:
            continue
        inside, scored = per_concept[concept]
        cands = {s: ks for s, (ks, _, reportable) in scored.items()
                 if reportable and owner[s][0] == concept}
        if len(cands) < 2:
            continue
        groups = merge_companions(cands, inside)
        rendered = []
        for g in groups:
            ks = set().union(*(cands[s] for s in g))
            rendered.append((g, ks))
        rendered = [(g, ks) for g, ks in rendered
                    if len(ks) >= min_keys and len(ks) / len(inside) >= min_support]
        if len(rendered) < 2:
            continue
        # Only keep the renderings that are alternatives to the dominant one,
        # rather than the other half of a compound noun.
        top = rendered[0][0]

        def lacks_dominant(k):
            return not any(stem in flat[k] for stem in top)

        rendered = [rendered[0]] + [
            (g, {k for k in ks if lacks_dominant(k)}) for g, ks in rendered[1:]]
        rendered = [rendered[0]] + [
            (g, ks) for g, ks in rendered[1:]
            if len(ks) >= min_keys
            and len(ks) / len(inside) >= min_support]
        if len(rendered) < 2:
            continue
        findings.append((concept, len(inside), rendered))
    return findings


def sample(loc_msgs: dict, keys: set, n: int = 2) -> list:
    return [f'{k}: {loc_msgs[k][:70]}' for k in sorted(keys)[:n]]


def main() -> int:
    verbose = '--verbose' in sys.argv
    show_all = '--all' in sys.argv

    try:
        with open(TEMPLATE) as fh:
            en = messages(json.load(fh))
    except (OSError, json.JSONDecodeError) as err:
        print(f'check_l10n_term_consistency: cannot read the template: {err}')
        return 2
    if not en:
        print('check_l10n_term_consistency: template has no messages — '
              'refusing to report a vacuous pass.')
        return 2

    concept_keys = english_keys(en)
    thin = [c for c, ks in concept_keys.items() if len(ks) < MIN_KEYS * 2]
    if thin:
        print('check_l10n_term_consistency: these terms are too rare in the '
              f'template to judge and are skipped: {sorted(thin)}')

    report = {}
    locales = 0
    for path in sorted(glob.glob(os.path.join(L10N, 'intl_*.arb'))):
        locale = os.path.basename(path)[len('intl_'):-len('.arb')]
        if locale == 'en':
            continue
        try:
            with open(path) as fh:
                loc = messages(json.load(fh))
        except (OSError, json.JSONDecodeError) as err:
            print(f'check_l10n_term_consistency: {locale}: unreadable: {err}')
            return 2
        locales += 1
        found = analyse(locale, loc, en, concept_keys)
        if found:
            report[locale] = (loc, found)

    n = sum(len(v[1]) for v in report.values())
    print(f'check_l10n_term_consistency: {locales} locales x '
          f'{len(TERMS)} terms — {n} split renderings.')

    if report:
        print('\nSPLIT — one English term rendered by two mutually exclusive '
              'words in the same locale:')
        for locale in sorted(report):
            loc, found = report[locale]
            ngram = ' (n-gram mode, noisier)' if locale in NO_WORD_BREAKS else ''
            print(f'  {locale}{ngram}:')
            for concept, n_keys, rendered in found:
                print(f'    "{concept}" over {n_keys} keys:')
                for g, ks in rendered if (verbose or show_all) else rendered[:3]:
                    print(f'      {"+".join(sorted(g))}~ in {len(ks)} keys')
                    for line in sample(loc, ks, 2 if verbose else 1):
                        print(f'        {line}')
        print('  -> pick one rendering per term and use it everywhere, or, if '
              'both are genuinely correct in their own context, add '
              '`locale:term` to ALLOWED with the reason.')
        return 1

    print('OK: no locale splits one of these terms into two unrelated words.')
    return 0


if __name__ == '__main__':
    sys.exit(main())
