#!/usr/bin/env python3

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Regenerate requirements/features.xml honestly, from the audited requirements map.

The old features.xml had 1442 <feature> entries citing only 69 distinct upstream
issues (20.9 features per cited issue), a third of which had an issue attribution
with nothing to do with the feature. It powered the "What's New" sheet users
actually see. This replaces it with one <feature> per requirement the code audit
verified as VERDICT="implemented" (82, not 1442) — sourced from requirements/map/
+ requirements/audit/, not invented.

Deliberately excludes partial/missing/unclear: "What's New" claims something
works, and a partial requirement (evidence exists but a real gap remains) is not
an honest "shipped" claim.

Each <feature>'s description text comes from an OPTIONAL <user_summary> child
tag on the requirement in requirements/map/<area>.xml when one has been
authored — a short, present-tense, plain-language sentence a user would read as
a feature announcement — falling back to polish(<goal> or <action>) when it
hasn't (REQ-MISC-031: <goal>/<action> are QA/engineering acceptance clauses
written for testers, not user-facing copy, and today only a small sample of
requirements carries a <user_summary>; migrating the rest is ongoing content
work, not a one-pass job — see requirements/audit/other.xml REQ-MISC-033 for
the count still outstanding).

Usage: python3 regen_features.py [--write]
"""
import glob
import os
import re
import sys
import xml.etree.ElementTree as ET

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
MAP_DIR = os.path.join(ROOT, 'requirements/map')
AUDIT_DIR = os.path.join(ROOT, 'requirements/audit')
OUT = os.path.join(ROOT, 'requirements/features.xml')
VERSION = '0.6.0'

# area -> default icon, reusing names already in lib/barechat/ui/icon_map.dart
# where a sensible match exists; unmatched names harmlessly fall back to
# Icons.check (see icon_map.dart's `_ => Icons.check`), so a miss here is a
# cosmetic downgrade, never a crash.
AREA_ICON = {
    'auth_login': 'login', 'build_ci': 'cloud', 'calls_voip': 'call',
    'chat_timeline': 'chat', 'e2ee_crypto': 'lock', 'emoji_stickers': 'add_reaction',
    'localization': 'language', 'media_files': 'collections', 'misc_small': 'auto_awesome',
    'moderation': 'admin_panel_settings', 'other': 'settings', 'platform': 'devices',
    'push_notifications': 'notifications', 'search_filter': 'search',
    'spaces_rooms': 'topic', 'ui_theme': 'palette',
}
# keyword overrides checked against the requirement's own action/goal text,
# tried before the area default — reuses existing icon_map.dart names.
KEYWORD_ICON = [
    (r'\bsearch\b', 'search'), (r'\bfilter\b', 'checklist'),
    (r'\bnotif', 'notifications'), (r'\bmute\b', 'volume_off'),
    (r'\bdelete\b|\bredact', 'delete_outline'), (r'\bpin(ned|s)?\b', 'topic'),
    (r'\breact', 'add_reaction'), (r'\bemoji\b', 'add_reaction'),
    (r'\bsticker', 'collections_bookmark'), (r'\bvoice\b|\baudio\b', 'call'),
    (r'\bvideo\b', 'videocam'), (r'\bimage\b|\bphoto\b|\bcamera\b', 'camera_alt'),
    (r'\bdark\b|\btheme\b|\bcolor\b', 'dark_mode'), (r'\bverif', 'verified'),
    (r'\bbackup\b|\brecover', 'cloud'), (r'\bdevice', 'devices'),
    (r'\bencrypt', 'lock'), (r'\blanguage\b|\blocale\b|\brtl\b', 'language'),
    (r'\bread receipt|\bread status|\bmark.*read', 'check_circle'),
    (r'\block\b|\bunlock\b|\bpassword\b|\bpin\b', 'lock'),
    (r'\bsync\b|\brefresh', 'autorenew'), (r'\bcopy\b', 'copy'),
]


def bump_icon(text, area):
    low = text.lower()
    for pat, icon in KEYWORD_ICON:
        if re.search(pat, low):
            return icon
    return AREA_ICON.get(area, 'check')


def title_from_tag(tag):
    words = tag[:-4].split('_') if tag.endswith('_req') else tag.split('_')
    return ' '.join(w.capitalize() for w in words)


def canonical_issue(ids):
    """The lowest-numbered id is the original request — closest to what the
    feature was actually asked for, out of the several issues a requirement
    can collapse."""
    return sorted(ids, key=lambda i: int(i[1:]))[0]


def polish(desc):
    """<goal> text is written as a clause ("access their account with...");
    What's New shows it as a standalone sentence, so capitalize and terminate it."""
    if not desc:
        return desc
    desc = desc[0].upper() + desc[1:]
    if desc[-1] not in '.!?':
        desc += '.'
    return desc


def describe(el, action, goal):
    """What's New copy for one requirement: prefer its own <user_summary> — a
    short, present-tense, plain-language sentence an end user would read as a
    feature announcement — and fall back to polish(goal or action) when the
    requirement doesn't carry one yet (REQ-MISC-031: <goal>/<action> are
    QA/engineering acceptance clauses, not user copy, and today only a small
    hand-migrated sample of requirements has a <user_summary>). The fallback
    path is byte-for-byte what shipped before this field existed, so adding
    the tag to the schema and this preference is zero-visible-effect for every
    requirement that doesn't use it yet."""
    user_summary = (el.findtext('user_summary') or '').strip()
    if user_summary:
        return polish(user_summary)
    return polish(goal or action)


def esc(t):
    return (t or '').replace('&', '&amp;').replace('<', '&lt;').replace('>', '&gt;').replace('"', '&quot;')


def main():
    write = '--write' in sys.argv
    implemented = {}   # tag -> area
    for p in sorted(glob.glob(os.path.join(AUDIT_DIR, '*.xml'))):
        if p.endswith('index.xml'):
            continue
        area = os.path.basename(p)[:-4]
        for el in ET.parse(p).getroot():
            if el.tag.endswith('_audit') and el.get('VERDICT') == 'implemented':
                implemented[el.tag[:-6]] = area

    features = []
    for p in sorted(glob.glob(os.path.join(MAP_DIR, '*.xml'))):
        if p.endswith('index.xml'):
            continue
        area = os.path.basename(p)[:-4]
        for el in ET.parse(p).getroot():
            if not el.tag.endswith('_req') or el.tag not in implemented:
                continue
            action = (el.findtext('action') or '').strip()
            goal = (el.findtext('goal') or '').strip()
            issues_text = (el.findtext('issues') or '').strip()
            ids = re.findall(r'#\d+', issues_text)
            features.append({
                'tag': el.tag, 'area': area, 'title': title_from_tag(el.tag),
                'desc': describe(el, action, goal), 'icon': bump_icon(f'{el.tag} {action} {goal}', area),
                'issue': canonical_issue(ids) if ids else '',
                # Provenance label for a requirement that did NOT come from the
                # FluffyChat issue archive. Every requirement in the original
                # map traces to an upstream issue, so "FC #<n>" used to cover
                # all of them; work BareChat originated itself has no such
                # number, and inventing one would be a lie in a user-visible
                # string (whats_new.dart renders this). A non-'#' token in
                # <issues> is used verbatim instead — e.g. 'BareChat'.
                'origin': '' if ids else issues_text,
            })

    missing_desc = [f['tag'] for f in features if not f['desc']]
    print(f'implemented requirements found: {len(implemented)}')
    print(f'feature entries generated: {len(features)}')
    if missing_desc:
        print(f'WARNING: {len(missing_desc)} with no goal/action text: {missing_desc}')
    print(f'\nicon distribution:')
    from collections import Counter
    for icon, n in Counter(f['icon'] for f in features).most_common():
        print(f'  {icon:<20} {n}')

    if not write:
        print('\n(dry run — pass --write to overwrite requirements/features.xml)')
        print('\nsample:')
        for f in features[:5]:
            print(f'  [{f["area"]}] {f["title"]!r} (icon={f["icon"]}, issue=FC {f["issue"]})')
            print(f'      {f["desc"][:100]}')
        return 0

    out = ['<?xml version="1.0" encoding="UTF-8"?>',
           '<!--',
           '  BareChat module requirements: features (What\'s New / feature list).',
           '',
           '  GENERATED from requirements/map/ + requirements/audit/ by',
           '  scripts/regen_features.py — one <feature> per requirement the code',
           '  audit verified as actually implemented (not merely mapped, and not',
           '  partial/missing). Do not hand-edit; edit the requirement in',
           '  requirements/map/<area>.xml and re-audit instead.',
           '',
           '  tool/gen.dart turns this into lib/barechat/generated/features.g.dart,',
           '  which powers the What\'s New sheet.',
           '-->',
           '<module name="features">']
    for f in sorted(features, key=lambda f: (f['area'], f['tag'])):
        issue_attr = f'FC {f["issue"]}' if f['issue'] else f.get('origin', '')
        out.append(f'  <feature version="{VERSION}" issue="{esc(issue_attr)}" '
                   f'icon="{esc(f["icon"])}" title="{esc(f["title"])}">')
        out.append(f'    {esc(f["desc"])}')
        out.append('  </feature>')
    out.append('</module>')

    open(OUT, 'w').write('\n'.join(out) + '\n')
    ET.parse(OUT)
    print(f'\nwrote {OUT} ({len(features)} features)')
    return 0


if __name__ == '__main__':
    sys.exit(main())
