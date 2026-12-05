# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
#!/usr/bin/env python3
"""WCAG AA contrast of BareChat's design-system colour pairs.

REQ-THEME-038 / REQ-THEME-041: the colours are read from
schema/design_tokens.xml (the only source of the app's colours), for both the
light and the dark theme, and the pairs the app actually paints are checked
with the WCAG 2.1 SC 1.4.3 relative-luminance formula (published, six lines;
inlined so the script needs no package).

Pairs and bars:
  ink, ink2 on bg, bg1, sur, sur2       4.5  (text)
  accInk on acc                         4.5  (text on the accent)
  acc on bg, sur                        3.0  (large text / UI element)
  red, blue on sur                      4.5  (text)
  ink3 on sur                           3.0  (hint text)

Exit 0 when every pair meets its bar or matches a recorded BASELINE entry,
1 on any unaccounted-for failure, a regressed baseline or a stale baseline
entry, 2 if the data file cannot be processed. The bar is never adjusted to
make a pair pass and a design colour is never changed here: a failing design
pair is recorded in BASELINE with its measured ratio.
"""
import os
import sys
import xml.etree.ElementTree as ET

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
TOKENS = os.path.join(ROOT, 'schema', 'design_tokens.xml')

# (foreground, backgrounds, bar)
PAIRS = (
    (('ink', 'ink2'), ('bg', 'bg1', 'sur', 'sur2'), 4.5),
    (('accInk',), ('acc',), 4.5),
    (('acc',), ('bg', 'sur'), 3.0),
    (('red', 'blue'), ('sur',), 4.5),
    (('ink3',), ('sur',), 3.0),
)

# Design pairs known to miss their bar, "<theme>: <fg> on <bg>" -> ratio
# measured when recorded. A recorded ratio is a floor: a pair that gets worse
# still fails, and an entry that matches no failing pair is itself a failure.
# Filled from the measurement of design system 0.9, never by changing a
# design colour.
BASELINE = {}
BASELINE_TOLERANCE = 0.01


def load_colors(path=TOKENS):
    """{'light': {id: '#rrggbb'}, 'dark': {...}} from the token file."""
    root = ET.parse(path).getroot()
    out = {'light': {}, 'dark': {}}
    for c in root.find('colors'):
        for theme in out:
            out[theme][c.get('id')] = c.get(theme)
    return out


def hex_to_rgb01(h):
    h = h.lstrip('#')
    return tuple(int(h[i:i + 2], 16) / 255.0 for i in (0, 2, 4))


def _linearize(v):
    return v / 12.92 if v <= 0.03928 else ((v + 0.055) / 1.055) ** 2.4


def relative_luminance(rgb01):
    r, g, b = (_linearize(c) for c in rgb01)
    return 0.2126 * r + 0.7152 * g + 0.0722 * b


def contrast_ratio(rgb1, rgb2):
    l1, l2 = relative_luminance(rgb1), relative_luminance(rgb2)
    return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)


def main(path=TOKENS):
    try:
        colors = load_colors(path)
        results = []
        for theme in ('light', 'dark'):
            for fgs, bgs, bar in PAIRS:
                for fg in fgs:
                    for bg in bgs:
                        results.append((
                            f'{theme}: {fg} on {bg}',
                            hex_to_rgb01(colors[theme][bg]),
                            hex_to_rgb01(colors[theme][fg]), bar))
    except (OSError, ET.ParseError, KeyError, ValueError) as err:
        print(f'check_theme_contrast: cannot read {path}: {err!r}',
              file=sys.stderr)
        return 2

    fails, baselined = [], []
    print(f'{"":5} {"pair":28} {"ratio":>6}  {"bar":>4}')
    for name, bg, fg, bar in results:
        r = contrast_ratio(bg, fg)
        ok = r >= bar
        known = BASELINE.get(name)
        if not ok and known is not None and r >= known - BASELINE_TOLERANCE:
            baselined.append(name)
            print(f'{"KNOWN":5} {name:28} {r:6.2f}  >={bar} '
                  f'(baselined at {known:.2f})')
            continue
        if not ok and known is not None:
            print(f'{"WORSE":5} {name:28} {r:6.2f}  >={bar} '
                  f'(below its {known:.2f} baseline)')
            fails.append((name, r, bar))
            continue
        print(f'{"PASS" if ok else "FAIL":5} {name:28} {r:6.2f}  >={bar}')
        if not ok:
            fails.append((name, r, bar))

    stale = sorted(set(BASELINE) - set(baselined))
    print(f'\n{len(results)} pair(s) checked, {len(baselined)} baselined, '
          f'{len(fails)} unaccounted for.')
    if stale:
        print('BASELINE entries matching no failing pair (prune them):')
        for n in stale:
            print(f'    {n}')
        fails.extend((n, 0.0, 0.0) for n in stale)
    if fails:
        print('\nFAILING pairs (measured ratio vs required):')
        for name, r, bar in fails:
            print(f'  {r:5.2f} < {bar}  {name}')
        return 1
    print('\nEvery checked pair meets its WCAG AA bar.')
    return 0


if __name__ == '__main__':
    sys.exit(main(*sys.argv[1:2]))
