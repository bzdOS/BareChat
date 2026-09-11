# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
#!/usr/bin/env python3
"""Refuse a review-status claim the ARB files can't back up (REQ-L10N-006).

REQ-L10N-005 gave the language picker a badge driven by
`lib/barechat/features/locale_review_status.dart`'s `kLocaleReviewStatus` map,
specifically because a translation-key-coverage percentage cannot disclose
anything once every locale sits at 100% by construction (a translation pass
this project ran itself, read by no speaker of the language). The map is
supposed to record something a machine cannot compute on its own: whether a
person has actually read a locale's translation. That only works as long as
the map cannot drift from reality, and nothing checked that until now -- this
file's own audit entry (REQ-L10N-006) found `scripts/*.py` had zero hits for
"locale_review_status" or "LocaleReviewStatus" before this script existed.

Two ways the map can silently lie, and one is not a lie at all:

  1. STALE CLAIM -- an entry names a locale whose ARB file was later removed.
     The map still asserts a review of a translation that no longer ships.
     This is an orphan and it fails.
  2. FABRICATED PROMOTION -- an entry claims `communityReviewed` or
     `maintainerReviewed` for something other than 'en' with nothing recording
     WHO reviewed it or WHERE that's on record. 'en' is exempt by construction
     (it is the maintainer-authored template, not itself a translation --
     see the data file's own docstring) but every other promotion needs a
     same-line comment citing a reviewer or a PR, e.g.
     `'ja': LocaleReviewStatus.communityReviewed,  // reviewed by @handle, PR #123`.
     A promotion with no such comment is exactly the failure REQ-L10N-005 was
     written to stop, just moved from the ARB files to this map: a status
     nobody can verify, asserted anyway. This fails.
  3. AN ARB-ONLY LOCALE MISSING FROM THE MAP IS **NOT** A FINDING. This is the
     deliberate, documented default (`localeReviewStatus()` returns
     `unreviewed` for anything absent) and REQ-L10N-006's own <verify> clause
     says so explicitly: flagging it would pressure a maintainer into adding a
     fabricated entry just to silence this script -- the exact failure mode
     (2) above exists to catch. A locale is only ever flagged for being
     PRESENT and wrong, never for being ABSENT.

A fourth check, not drift but a typo class of its own: every status value used
must be one of `enum LocaleReviewStatus`'s own members, parsed from the same
file rather than hand-copied here -- a renamed or invented status name (e.g.
copy-paste damage turning `communityReviewed` into `communityReveiwed`) would
otherwise silently parse as "some status" and dodge every check above it.

Exit 0 clean, 1 on a finding, 2 if the inputs cannot be read.
"""
import glob
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ARB_DIR = os.path.join(ROOT, 'lib', 'l10n')
STATUS_FILE = os.path.join(
    ROOT, 'lib', 'barechat', 'features', 'locale_review_status.dart')

# 'en' is not a translation to be reviewed -- it is the maintainer-authored
# template every other locale translates FROM, so locale_review_status.dart
# marks it maintainerReviewed "by construction rather than by review" (its own
# words). Every other promotion needs a recorded reason; 'en' structurally
# cannot have one and does not need one.
NO_JUSTIFICATION_NEEDED = {'en'}

# A promotion's trailing same-line comment must cite something a reader could
# go check -- a name, a PR/issue number -- not just the word "reviewed" on its
# own, which anyone could type to silence this script for free.
JUSTIFICATION_RE = re.compile(
    r'review(?:ed)?\s+by\s+\S|\bPR\s*#?\d+|\bissue\s*#?\d+', re.I)


def locale_of(path):
    return os.path.basename(path)[len('intl_'):-len('.arb')]


def arb_locales():
    return {locale_of(p) for p in glob.glob(os.path.join(ARB_DIR, 'intl_*.arb'))}


def parse_enum_members(text):
    """The closed set of valid status values, read from the enum itself.

    Parsed rather than hand-copied so a rename here does not require updating
    two files in lockstep -- and so a value invented in the map that was never
    added to the enum (or a copy-paste typo of a real one) has something real
    to be compared against.
    """
    m = re.search(r'enum\s+LocaleReviewStatus\s*\{(.*?)\}', text, re.S)
    if not m:
        return None
    # Strip comments (### and /// both start with //) before splitting on
    # commas, else a doc comment mentioning a status name by name could be
    # mistaken for a member.
    body = re.sub(r'//.*', '', m.group(1))
    members = set()
    for part in body.split(','):
        part = part.strip()
        if re.fullmatch(r'[A-Za-z_]\w*', part):
            members.add(part)
    return members or None


def parse_status_map(text):
    """Return {locale_code: (status_name, justified, raw_line)}.

    Scoped to the `kLocaleReviewStatus` map body specifically (not a bare
    regex over the whole file) so a locale code or status name mentioned in
    surrounding prose -- this file is full of it, by design -- can never be
    mistaken for a real entry.
    """
    m = re.search(
        r'Map<String,\s*LocaleReviewStatus>\s*kLocaleReviewStatus\s*=\s*\{'
        r'(.*?)\n\};',
        text, re.S)
    if not m:
        return None
    entries = {}
    for line in m.group(1).splitlines():
        stripped = line.strip()
        if not stripped or stripped.startswith('//'):
            continue
        entry_m = re.match(
            r"'([\w-]+)'\s*:\s*LocaleReviewStatus\.(\w+)\s*,?\s*(//(.*))?$",
            stripped)
        if not entry_m:
            continue
        code, status, _, comment = entry_m.groups()
        justified = bool(comment and JUSTIFICATION_RE.search(comment))
        entries[code] = (status, justified, stripped)
    return entries


def main():
    if not os.path.exists(STATUS_FILE):
        print(f'check_l10n_review_status: no data file at {STATUS_FILE}',
              file=sys.stderr)
        return 2
    with open(STATUS_FILE, encoding='utf-8') as fh:
        text = fh.read()

    enum_members = parse_enum_members(text)
    if not enum_members:
        print('check_l10n_review_status: could not parse `enum '
              f'LocaleReviewStatus` out of {STATUS_FILE} -- refusing to '
              'validate status values against an unknown set', file=sys.stderr)
        return 2

    status_map = parse_status_map(text)
    if status_map is None:
        print('check_l10n_review_status: could not parse '
              f'`kLocaleReviewStatus` out of {STATUS_FILE}', file=sys.stderr)
        return 2

    locales = arb_locales()
    if not locales:
        print(f'check_l10n_review_status: no intl_*.arb files under {ARB_DIR}',
              file=sys.stderr)
        return 2

    # --- 1. status values outside the known, closed set -----------------------
    unknown_status = sorted(
        (code, status) for code, (status, _, _) in status_map.items()
        if status not in enum_members)

    # --- 2. orphan entries: mapped locale with no ARB file --------------------
    orphans = sorted(code for code in status_map if code not in locales)

    # --- 3. promotion with no recorded justification ---------------------------
    unjustified = sorted(
        code for code, (status, justified, _) in status_map.items()
        if code not in NO_JUSTIFICATION_NEEDED
        and status != 'unreviewed'
        and not justified)

    unmapped = sorted(locales - set(status_map))

    print(f'check_l10n_review_status: {len(locales)} locale ARB file(s), '
          f'{len(status_map)} review-status entry/entries, '
          f'{len(enum_members)} known status value(s).')
    for status in sorted(enum_members):
        n = sum(1 for code, (s, _, _) in status_map.items()
                 if s == status and code in locales)
        print(f'  {status}: {n} locale(s)')
    print(f'  {len(unmapped)} locale(s) have no entry and default to '
          f'unreviewed -- not a finding, the documented safe default.')

    ok = True
    if unknown_status:
        ok = False
        print('\ncheck_l10n_review_status: UNKNOWN STATUS VALUE:')
        for code, status in unknown_status:
            print(f"  '{code}': LocaleReviewStatus.{status} is not one of "
                  f'{sorted(enum_members)} -- typo, or the enum changed '
                  f'without updating this entry?')

    if orphans:
        ok = False
        print('\ncheck_l10n_review_status: ORPHAN ENTRY (no matching ARB file):')
        for code in orphans:
            status, _, raw = status_map[code]
            print(f"  '{code}': LocaleReviewStatus.{status} but "
                  f"lib/l10n/intl_{code}.arb does not exist -- a review claim "
                  f"for a translation that no longer ships. Remove the entry.")

    if unjustified:
        ok = False
        print('\ncheck_l10n_review_status: PROMOTION WITH NO RECORDED '
              'JUSTIFICATION:')
        for code in unjustified:
            status, _, raw = status_map[code]
            print(f"  '{code}': LocaleReviewStatus.{status} has no trailing "
                  f"comment naming a reviewer or a PR/issue -- add one (e.g. "
                  f"`// reviewed by @handle, PR #1234`) or drop back to "
                  f"unreviewed until a real review has actually happened.")

    if not ok:
        return 1

    print('\nEvery entry names a locale that still ships, every promotion '
          'above unreviewed cites a reviewer or PR, and every status value '
          'is one the enum actually defines. This says nothing about whether '
          'those reviews were any good -- only that the claim on record is '
          'one a person could go check.')
    return 0


if __name__ == '__main__':
    sys.exit(main())
