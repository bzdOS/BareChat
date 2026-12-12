#!/usr/bin/env python3

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

"""Verify that the requirements indexes still describe the area files they index.

`requirements/map/index.xml` and `requirements/audit/index.xml` are the only
files anyone reads to learn the SHAPE of this project's requirements — how many
there are, how many are done. That is exactly what makes them the part most able
to stop being true: nothing breaks when an area file grows and its index row does
not, so nothing ever said so.

Found on 2026-08-28, and it had been wrong for weeks:

  * the audit index claimed "111 implemented, 145 partial, 85 missing, 9 unclear"
    about a tree with ZERO requirements in a `partial` verdict — the project's
    "no partial as a resting state" rule had been driven to completion and the
    summary still described the state before it;
  * the map index claimed 39 REQ-PLAT requirements against a file holding 53;
  * every other row was frozen at the same 2026-08-09 audit;
  * a fifth verdict, `closed`, had been introduced and the index schema had no
    attribute able to express it, so those requirements were silently absent from
    the totals rather than visibly uncounted;
  * both indexes name a regeneration command in their own header comment
    (`scripts/promote_requirements.py`, `scripts/promote_audit.py`) and NEITHER
    script exists, which is the mechanical reason the drift never got corrected.

`scripts/reconcile_check.py` printed OK throughout. It was not wrong — it checks
`requirements/reconcile/*.md` SUMMARY lines against their tables — but it reads
as a verdict on the requirements documentation as a whole, and the indexes lay
outside anything it looks at. An instrument that cannot see a class of drift must
not be the reason anyone believes that class is absent.

So this checker treats the area files as ground truth and each index row as a
claim about them, the same way reconcile_check treats a report's tables:

    python3 scripts/check_requirements_index.py         # verify, exit 1 on drift
    python3 scripts/check_requirements_index.py --fix   # rewrite from the areas

Exit 0 clean, 1 on drift, 2 if the inputs cannot be read.
"""
import glob
import os
import re
import sys
import xml.etree.ElementTree as ET

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
MAP_INDEX = os.path.join(ROOT, 'requirements', 'map', 'index.xml')
AUDIT_INDEX = os.path.join(ROOT, 'requirements', 'audit', 'index.xml')

# Every verdict the audit is allowed to carry. `closed` is the fifth, added when
# the project settled that some requirements are permanently decided rather than
# outstanding; `partial` remains listed because a file may still contain one and
# this checker's job is to REPORT that, not to pretend the value is unspeakable.
VERDICTS = ('implemented', 'partial', 'missing', 'unclear', 'closed')


def area_files(kind):
    """Area files for `map` or `audit`, index.xml excluded."""
    out = []
    for p in sorted(glob.glob(os.path.join(ROOT, 'requirements', kind, '*.xml'))):
        if os.path.basename(p) != 'index.xml':
            out.append(p)
    return out


def rel(path):
    return os.path.relpath(path, ROOT)


def measure_map(path):
    root = ET.parse(path).getroot()
    reqs = [c for c in root if c.get('ID')]
    noise = 0
    for c in root:
        if c.tag.endswith('_noise'):
            noise += sum(1 for _ in c.iter('issue'))
    return {
        'REQUIREMENTS': len(reqs),
        # OPEN is generated from the upstream issue archive; a missing attribute
        # means zero open issues, not an unknown count.
        'WITH_OPEN_ISSUES': sum(1 for c in reqs if int(c.get('OPEN') or 0) > 0),
        'NOISE': noise,
    }


def measure_audit(path):
    root = ET.parse(path).getroot()
    reqs = [c for c in root if c.get('ID')]
    counts = {v: 0 for v in VERDICTS}
    unknown = []
    for c in reqs:
        v = (c.get('VERDICT') or '').strip().lower()
        if v in counts:
            counts[v] += 1
        else:
            unknown.append((c.get('ID'), c.get('VERDICT')))
    out = {'REQUIREMENTS': len(reqs)}
    out.update({v.upper(): counts[v] for v in VERDICTS})
    return out, unknown


def index_rows(path):
    """FILE attribute -> (element, its declared numbers)."""
    root = ET.parse(path).getroot()
    rows = {}
    for el in root:
        f = el.get('FILE')
        if f:
            rows[f] = el
    return root, rows


def check(index_path, kind, measure, keys, fix):
    """Compare one index against its area files. Returns (problems, changed)."""
    problems = []
    unknown_verdicts = []
    try:
        root, rows = index_rows(index_path)
    except (ET.ParseError, OSError) as err:
        print(f'check_requirements_index: cannot read {rel(index_path)}: {err}',
              file=sys.stderr)
        raise SystemExit(2)

    totals = {k: 0 for k in keys}
    n_areas = 0
    changed = False

    on_disk = {}
    for path in area_files(kind):
        if kind == 'audit':
            got, unknown = measure(path)
            unknown_verdicts += [(rel(path), i, v) for i, v in unknown]
        else:
            got = measure(path)
        on_disk[rel(path)] = got
        for k in keys:
            totals[k] += got.get(k, 0)
        n_areas += 1

    # An area file present on disk but absent from the index is the drift that
    # hides best: the index stays internally consistent and simply omits a whole
    # area, so a reader sees a complete-looking list.
    for f in sorted(on_disk):
        if f not in rows:
            problems.append(f'{f}: area file exists but has NO row in '
                            f'{rel(index_path)} — it is invisible to anyone '
                            f'reading the index')
    for f in sorted(rows):
        if f not in on_disk:
            problems.append(f'{f}: indexed but the file does not exist')

    for f in sorted(set(rows) & set(on_disk)):
        el, got = rows[f], on_disk[f]
        for k in keys:
            declared = el.get(k)
            want = got.get(k, 0)
            if declared is None:
                problems.append(f'{f}: no {k} attribute; the file says {want}')
            elif int(declared) != want:
                problems.append(f'{f}: {k} says {declared}, the file says {want}')
            if fix:
                if declared is None or int(declared) != want:
                    el.set(k, str(want))
                    changed = True

    return problems, unknown_verdicts, totals, n_areas, root, changed


def rewrite_attributes(index_path, root):
    """Write attribute values back WITHOUT reserialising the document.

    ElementTree would drop the licence header and the regeneration comment, and
    reformat every line -- turning a numeric correction into an unreviewable
    diff. The rows are one line each and machine-generated, so a line-oriented
    substitution is both safe and readable in review.
    """
    with open(index_path, encoding='utf-8') as fh:
        text = fh.read()
    for el in root:
        f = el.get('FILE')
        if not f:
            continue
        for k, v in el.attrib.items():
            if k == 'FILE':
                continue
            # Anchor on this row's FILE so a value is never rewritten in another
            # row that happens to carry the same number.
            pattern = re.compile(
                rf'(FILE="{re.escape(f)}"[^>]*?\b{k}=")(\d+)(")')
            text, n = pattern.subn(lambda m: m.group(1) + v + m.group(3), text)
            if n == 0 and not re.search(
                    rf'FILE="{re.escape(f)}"[^>]*?\b{k}="', text):
                # Attribute absent entirely (e.g. a verdict the schema predates):
                # append it to that row rather than silently dropping the value.
                text = re.sub(rf'(FILE="{re.escape(f)}")([^>]*?)(/>)',
                              rf'\1\2 {k}="{v}"\3', text, count=1)
    with open(index_path, 'w', encoding='utf-8') as fh:
        fh.write(text)


def split_sentences(body, n):
    """(first n sentences without their trailing period, the untouched rest).

    The generated part of an annotation is a fixed NUMBER of leading sentences,
    not "everything up to the first period" -- the map index's generated text is
    itself two sentences, and an earlier version of this function assumed one.
    The result was a check that could never pass: it compared one sentence
    against two and reported drift on an index it had just rewritten correctly.
    Caught by falsifying this checker rather than by reading it.
    """
    parts = body.split('.')
    head = '.'.join(parts[:n]).strip()
    rest = '.'.join(parts[n:])
    return head, rest


def fix_annotation(index_path, sentences, n):
    """Replace only the leading generated sentences of <annotation>.

    The prose after them is history a human wrote ("Re-audited 2026-08-09 against
    Wave 1 ... see the audit notes") and is still true as history. Regenerating the
    whole element would delete it, which is how a mechanical fix quietly destroys
    the part of a document that machines cannot reproduce.
    """
    with open(index_path, encoding='utf-8') as fh:
        text = fh.read()
    m = re.search(r'(<annotation>)(.*?)(</annotation>)', text, re.S)
    if not m:
        return False
    _, rest = split_sentences(m.group(2), n)
    new = m.group(1) + sentences + '.' + rest + m.group(3)
    if new == m.group(0):
        return False
    with open(index_path, 'w', encoding='utf-8') as fh:
        fh.write(text[:m.start()] + new + text[m.end():])
    return True


def annotation_head(path, n):
    root = ET.parse(path).getroot()
    for el in root.iter('annotation'):
        body = ' '.join((el.text or '').split())
        return split_sentences(body, n)[0]
    return None


def main(argv):
    fix = '--fix' in argv
    all_problems = []

    map_problems, _, map_totals, map_areas, map_root, _ = check(
        MAP_INDEX, 'map', measure_map,
        ('REQUIREMENTS', 'WITH_OPEN_ISSUES', 'NOISE'), fix)
    audit_keys = ('REQUIREMENTS',) + tuple(v.upper() for v in VERDICTS)
    audit_problems, unknown, audit_totals, audit_areas, audit_root, _ = check(
        AUDIT_INDEX, 'audit', measure_audit, audit_keys, fix)

    # --- the annotation sentences, which are what a human actually reads -------
    want_map = (f'{map_totals["REQUIREMENTS"]} requirements across {map_areas} '
                f'areas, derived from 1453 upstream issues. '
                f'{map_totals["WITH_OPEN_ISSUES"]} requirements still have at '
                f'least one open issue')
    parts = ', '.join(f'{audit_totals[v.upper()]} {v}' for v in VERDICTS
                      if audit_totals[v.upper()] or v != 'partial')
    want_audit = (f'{audit_totals["REQUIREMENTS"]} requirements audited against '
                  f'the codebase: {parts}')

    # The map's generated text is two sentences, the audit's is one.
    got_map = annotation_head(MAP_INDEX, 2)
    got_audit = annotation_head(AUDIT_INDEX, 1)
    if got_map != want_map:
        map_problems.append(f'annotation says "{got_map}"\n'
                            f'          the files say "{want_map}"')
    if got_audit != want_audit:
        audit_problems.append(f'annotation says "{got_audit}"\n'
                              f'          the files say "{want_audit}"')

    if unknown:
        for f, rid, v in unknown:
            all_problems.append(f'{f}: {rid} has VERDICT="{v}", which is not one '
                                f'of {", ".join(VERDICTS)} — it is counted '
                                f'nowhere')

    if fix:
        rewrite_attributes(MAP_INDEX, map_root)
        rewrite_attributes(AUDIT_INDEX, audit_root)
        fix_annotation(MAP_INDEX, want_map, 2)
        fix_annotation(AUDIT_INDEX, want_audit, 1)
        print(f'check_requirements_index: rewrote {rel(MAP_INDEX)} and '
              f'{rel(AUDIT_INDEX)} from the area files.')
        if unknown:
            print('\nNOT fixed — an unrecognised VERDICT cannot be counted for '
                  'you, because guessing which bucket it belongs in is the '
                  'error this checker exists to prevent:')
            for f, rid, v in unknown:
                print(f'  {f}: {rid} VERDICT="{v}"')
            return 1
        return 0

    print(f'check_requirements_index: map {map_totals["REQUIREMENTS"]} '
          f'requirement(s) in {map_areas} area(s); audit '
          f'{audit_totals["REQUIREMENTS"]} audited — '
          + ', '.join(f'{audit_totals[v.upper()]} {v}' for v in VERDICTS))

    if map_problems:
        print(f'\nDRIFT in {rel(MAP_INDEX)}:')
        for p in map_problems:
            print(f'  {p}')
    if audit_problems:
        print(f'\nDRIFT in {rel(AUDIT_INDEX)}:')
        for p in audit_problems:
            print(f'  {p}')
    for p in all_problems:
        print(f'  {p}')

    if map_problems or audit_problems or all_problems:
        print('\nRun with --fix to regenerate the indexes from the area files. '
              '(The header comments name promote_requirements.py / '
              'promote_audit.py; neither exists — this is the replacement.)')
        return 1

    print('\nOK: both indexes match the area files they index')
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
