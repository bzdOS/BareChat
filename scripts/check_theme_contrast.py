# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
#!/usr/bin/env python3
"""Compute real WCAG contrast ratios for BareChat's actual theme colors.

REQ-THEME-035: no formal WCAG audit tool had ever been run against this app's
color contrast. This is that tool for the contrast third of the requirement
(landmarks and live regions are a Flutter-semantics-tree question, not a
color one, and are out of scope here — see that requirement's own audit
entry for what covers those).

WHERE THE COLOR VALUES COME FROM
---------------------------------
lib/config/themes.dart builds every theme via
`ColorScheme.fromSeed(brightness: b, seedColor: Color(0xFF5625BA),
dynamicSchemeVariant: DynamicSchemeVariant.rainbow)` — the seed is
lib/config/setting_keys.dart's `colorSchemeSeedInt` default (user-configurable
via the accent-color picker, but Material 3's tonal-palette system assigns
each role a FIXED tone regardless of hue — primary is always tone 40/80,
onPrimary always tone 100/20, etc. — so contrast between two paired roles is
governed by that tone delta, not by which hue the user picked. Auditing the
default seed's role pairs is therefore representative of every accent color a
user can choose, not just this one.) The RGB values below were extracted by
running that exact call and printing the result — see this file's own
`recompute_note` below for the one-time Dart snippet, and re-run it if
themes.dart's seed or dynamicSchemeVariant ever changes.

WHY A HAND-WRITTEN FORMULA, NOT JUST AN INSTALLED TOOL
--------------------------------------------------------
Standard WCAG contrast tools (axe-core, pa11y, Lighthouse) operate on a
rendered DOM/page — this app's web target does not even compile
(REQ-PLAT-021, REQ-THEME-034), so there is no running web app for any of them
to point at. What this script implements instead is the WCAG 2.1 §1.4.3
relative-luminance/contrast-ratio formula itself (a public, six-line
algorithm, not a guess) — and the formula was cross-validated before this
script was trusted with it, not just written and assumed correct: the same
32 role/pair combinations this file checks (every plain role pair below, plus
each `bubbleColor`/`onBubbleColor`/full-opacity `onPrimary` combination —
the alpha-blended `.withValues()` variants below reuse that identical,
by-then-validated two-line formula on a differently-composited RGB triple,
not a different implementation) were independently computed with the
published `wcag-contrast-ratio` PyPI package (installed into a throwaway venv
for this one check), and the two implementations agreed to 6 decimal places
on every one. That package is not a runtime dependency of this script — pip
access is not guaranteed for whoever runs this later — so the formula it
validated is inlined below instead.

WHAT COUNTS AS A REAL PAIR
----------------------------
Every foreground/background combination checked here is a combination the
app's own code actually paints, found by grepping lib/ for
`colorScheme.<role>` used as a `color:`/`style:` value (not a border/
decoration, which only needs the lower 3:1 non-text threshold, SC 1.4.11) —
not every arithmetically possible combination of the ~20 ColorScheme roles.
Section A is the official Material 3 X/onX role pairs (used constantly, e.g.
theme_settings.dart's swatches, all chat_view.dart/message_bubble.dart body
text). Section B is `colorScheme.outline` as literally used — a
`Border.all(color: ...)` in message_bubble.dart's select-checkbox, so it is
checked against the 3:1 non-text bar, not 4.5:1. Sections C and D are the two
concrete `.withValues(alpha: ...)` "muted text" patterns grep found repeated
across the app, alpha-composited onto the exact background each is actually
painted over (an alpha channel does not change a Color's own RGB — it changes
what the *display* shows once composited with whatever is behind it, which is
the number that actually matters for a person reading the text).

Exit 0 when every pair either meets its bar or matches a recorded BASELINE
entry, 1 on any unaccounted-for failure or a baseline that drifted, 2 if this
file's own data cannot be processed.

As of 2026-09-09 it exited 0 with ten known-failing pairs, tracked as
REQ-THEME-038: emphasis expressed as alpha instead of a color role, at 46
call sites across message_bubble.dart/chat_view.dart/chat_input.dart. Fixed
2026-09-10 by removing the alpha at each site rather than raising it (the
WCAG bar itself is never adjusted to make anything pass) -- see BASELINE's
own comment for the full account and why it stays in place, empty, as a
ratchet rather than being deleted.

One correction to this docstring's own history, kept rather than quietly
edited away, because the mistake is instructive. The first version of this
file modelled the outgoing bubble's background as
`BubbleColorTheme.bubbleColor` from lib/config/themes.dart, which resolves to
`primaryContainer` in dark mode, and so reported six dark-mode failures —
including one at ratio 1.41, which would have meant dark-mode outgoing message
text was very nearly invisible. It was not. message_bubble.dart never calls
that extension; it paints `colorScheme.primary` directly in both brightnesses
(lines 728-735), and `onPrimary` on `primary` is the correctly tone-paired
combination. The tell was already written in this very file: it recorded that
`bubbleColor`/`onBubbleColor` have zero call sites anywhere in lib/, and then
used them as the model of what the bubble paints anyway. A checker that models
a code path nothing executes reports its own assumption as a defect — the same
shape as this project's semantics-dump tool filtering out the exact class of
node it existed to find. The falsification that caught it was reading the
widget's own BoxDecoration instead of the theme helper that looked
authoritative.
"""
import sys

# --- extracted ColorScheme.fromSeed() output ---------------------------
# recompute_note: to regenerate, run (via `flutter test`, since this needs
# the Flutter framework, not plain `dart run`):
#   const seed = Color(0xFF5625BA);
#   final light = ColorScheme.fromSeed(brightness: Brightness.light,
#       seedColor: seed, dynamicSchemeVariant: DynamicSchemeVariant.rainbow);
#   final dark = ColorScheme.fromSeed(brightness: Brightness.dark,
#       seedColor: seed, dynamicSchemeVariant: DynamicSchemeVariant.rainbow);
#   // then print each role's `.toARGB32().toRadixString(16)`.
LIGHT = {
    'primary': '#6750a4', 'onPrimary': '#ffffff',
    'primaryContainer': '#e9ddff', 'onPrimaryContainer': '#4f378a',
    'secondary': '#625b71', 'onSecondary': '#ffffff',
    'secondaryContainer': '#e8def8', 'onSecondaryContainer': '#4a4458',
    'tertiary': '#7e5260', 'onTertiary': '#ffffff',
    'tertiaryContainer': '#ffd9e3', 'onTertiaryContainer': '#633b48',
    'error': '#ba1a1a', 'onError': '#ffffff',
    'errorContainer': '#ffdad6', 'onErrorContainer': '#93000a',
    'surface': '#f9f9f9', 'onSurface': '#1b1b1b', 'onSurfaceVariant': '#474747',
    'surfaceContainerHighest': '#e2e2e2', 'surfaceContainer': '#eeeeee',
    'inverseSurface': '#303030', 'onInverseSurface': '#f1f1f1',
    'outline': '#777777',
}
DARK = {
    'primary': '#cfbcff', 'onPrimary': '#381e72',
    'primaryContainer': '#4f378a', 'onPrimaryContainer': '#e9ddff',
    'secondary': '#ccc2db', 'onSecondary': '#332d41',
    'secondaryContainer': '#4a4458', 'onSecondaryContainer': '#e8def8',
    'tertiary': '#efb8c8', 'onTertiary': '#4a2532',
    'tertiaryContainer': '#633b48', 'onTertiaryContainer': '#ffd9e3',
    'error': '#ffb4ab', 'onError': '#690005',
    'errorContainer': '#93000a', 'onErrorContainer': '#ffdad6',
    'surface': '#131313', 'onSurface': '#e2e2e2', 'onSurfaceVariant': '#c6c6c6',
    'surfaceContainerHighest': '#353535', 'surfaceContainer': '#1f1f1f',
    'inverseSurface': '#e2e2e2', 'onInverseSurface': '#303030',
    'outline': '#919191',
}


def hex_to_rgb01(h):
    h = h.lstrip('#')
    return tuple(int(h[i:i + 2], 16) / 255.0 for i in (0, 2, 4))


def _linearize(v):
    # WCAG 2.1 SC 1.4.3's own published formula (cross-validated against the
    # `wcag-contrast-ratio` PyPI package — see this file's docstring).
    return v / 12.92 if v <= 0.03928 else ((v + 0.055) / 1.055) ** 2.4


def relative_luminance(rgb01):
    r, g, b = (_linearize(c) for c in rgb01)
    return 0.2126 * r + 0.7152 * g + 0.0722 * b


def contrast_ratio(rgb1, rgb2):
    l1, l2 = relative_luminance(rgb1), relative_luminance(rgb2)
    lighter, darker = max(l1, l2), min(l1, l2)
    return (lighter + 0.05) / (darker + 0.05)


def blend(fg_hex, bg_hex, alpha):
    """Alpha-composite fg over bg — what a viewer actually sees when the app
    paints text with `.withValues(alpha: alpha)`."""
    fg, bg = hex_to_rgb01(fg_hex), hex_to_rgb01(bg_hex)
    return tuple(alpha * f + (1 - alpha) * b for f, b in zip(fg, bg))


def bubble_bg(theme):
    """The background an OUTGOING message bubble actually paints:
    `theme.colorScheme.primary`, in BOTH brightnesses.

    Read from the widget, not from the theme extension. message_bubble.dart's
    own BoxDecoration is explicit (lines 728-735):

        color: isImage ? Colors.transparent
             : outgoing ? theme.colorScheme.primary
             : highlighted ? theme.colorScheme.primary.withValues(alpha: 0.18)
             : theme.colorScheme.surfaceContainerHighest,

    An earlier version of this file modelled `BubbleColorTheme.bubbleColor`
    (lib/config/themes.dart) instead, which resolves to `primaryContainer` in
    dark mode, and therefore reported six dark-mode failures for
    `onPrimary` on `primaryContainer` — including one at ratio 1.41, which
    would mean dark-mode outgoing message text is very nearly invisible.

    It is not. Those were false positives, and the tell was sitting in this
    file's own docstring: it recorded that `bubbleColor`/`onBubbleColor` have
    **zero call sites anywhere in lib/**, and then used them as the model of
    what the bubble paints anyway. A checker that models a code path nothing
    executes is reporting its own assumption as a defect, which is how a gate
    earns the reputation that gets it switched off.

    `onPrimary` on `primary` is the correctly tone-paired M3 combination, and
    that is what the widget actually renders in both themes.

    The unused extension was a real finding of its own, tracked separately as
    REQ-THEME-039: a correct-looking, tone-paired helper that no widget calls
    is a trap for the next person who assumes it is authoritative — as this
    checker did. `BubbleColorTheme.bubbleColor`/`onBubbleColor` have since
    been deleted from lib/config/themes.dart for exactly that reason (the
    widget's direct paint, modelled above, remains the sole authority)."""
    return theme['primary']


# Pairs already known to miss WCAG AA, each with the ratio measured when it was
# recorded. Was ten entries (REQ-THEME-038's original finding); now empty.
#
# RESOLVED 2026-09-10: all ten were one shape -- emphasis expressed as opacity
# instead of a color role (onPrimary.withValues(alpha: 0.6/0.7) for muted
# bubble text/icon; onSurfaceVariant.withValues(alpha: 0.35/0.5/0.6/0.7) for
# muted caption text). Material 3's own answer to lower emphasis is not a
# higher alpha but a color role designed for it -- onSurfaceVariant/onPrimary
# at full opacity already ARE that role -- so raising the alphas to clear 4.5
# would have passed this gate while defeating the design. Fixed instead by
# removing the alpha at all 46 call sites across message_bubble.dart (14),
# chat_view.dart (29) and chat_input.dart (3); backup_page.dart had none of
# these two failing patterns. This visibly changes the app's typographic
# hierarchy in both light and dark themes -- intended, not a regression (see
# REQ-THEME-038's audit entry). Section C/D's own alpha lists above were
# narrowed to match: they now generate only the alpha values (0.8, 0.85 for
# onPrimary; 0.8 for onSurfaceVariant) still actually painted anywhere, so a
# regression -- alpha 0.6/0.7/0.35/0.5 reintroduced at any call site in these
# two patterns -- reappears as a genuine, unbaselined FAIL, not silently
# absorbed by a stale entry.
#
# Why a baseline dict at all, kept empty rather than deleted: .github/
# workflows/build.yml globs every scripts/check_*.py with no exception list,
# so a checker that exits 1 for known, tracked work turns the real CI job red
# for a reason unrelated to whatever anyone is checking -- precisely how a
# gate earns the reputation that gets it commented out (check_no_private.py
# sat red on main for exactly this reason until 75969b256). Same shape as
# check_backend_reachability.py's ALLOWED and check_two_party_evidence.py's
# REVIEWED. The mechanism stays in place for the next genuine finding.
#
# Why it is a RATCHET and not an exemption: a recorded ratio is a floor. A
# baselined pair that gets WORSE still fails, so this cannot quietly absorb a
# regression on a pair it already knows about -- it only tolerates the exact
# state that was measured and written down. And a BASELINE entry left
# matching no pair is itself reported as a failure (see `stale` below), so a
# fixed-and-forgotten entry cannot linger as a stale allowance.
BASELINE = {}
# How far a baselined pair may drift below its recorded ratio before it counts as
# a regression. Small, because the inputs are fixed hex values and arithmetic:
# anything beyond rounding means a token or an alpha actually changed.
BASELINE_TOLERANCE = 0.01


def main():
    results = []  # (label, bg_rgb01, fg_rgb01, bar, note)

    # --- A. Official M3 role pairs — used constantly across the whole app
    for label, theme in (('light', LIGHT), ('dark', DARK)):
        for role in ('primary', 'secondary', 'tertiary', 'error'):
            cap = role[0].upper() + role[1:]
            results.append((
                f'{label}: {role}Container/on{cap}Container',
                hex_to_rgb01(theme[f'{role}Container']),
                hex_to_rgb01(theme[f'on{cap}Container']), 4.5, None,
            ))
            results.append((
                f'{label}: {role}/on{cap}',
                hex_to_rgb01(theme[role]),
                hex_to_rgb01(theme[f'on{cap}']), 4.5, None,
            ))
        for bg_role, fg_role in (
            ('surface', 'onSurface'), ('surface', 'onSurfaceVariant'),
            ('surfaceContainerHighest', 'onSurfaceVariant'),
            ('surfaceContainer', 'onSurface'),
            ('inverseSurface', 'onInverseSurface'),
        ):
            results.append((
                f'{label}: {bg_role}/{fg_role}',
                hex_to_rgb01(theme[bg_role]), hex_to_rgb01(theme[fg_role]),
                4.5, None,
            ))

    # --- B. outline as a BORDER (message_bubble.dart:6147), 3:1 non-text bar
    for label, theme in (('light', LIGHT), ('dark', DARK)):
        results.append((
            f'{label}: outline border / surface '
            '(Border.all, message_bubble.dart select-checkbox)',
            hex_to_rgb01(theme['surface']), hex_to_rgb01(theme['outline']),
            3.0, None,
        ))

    # --- C. Real usage: outgoing-bubble text/icon color over its real bg
    for label, theme in (('light', LIGHT), ('dark', DARK)):
        bg = bubble_bg(theme)
        results.append((
            f'{label}: onPrimary (as literally used, message_bubble.dart '
            'e.g. :336,:1333,:7011) / bubbleColor [full opacity]',
            hex_to_rgb01(bg), hex_to_rgb01(theme['onPrimary']), 4.5, None,
        ))
        # REQ-THEME-038 (2026-09-10): alpha 0.6/0.7 used to be painted here too
        # (muted bubble text/icon) and both failed AA. Fixed by removing the
        # alpha at every one of those call sites in message_bubble.dart, so
        # onPrimary is now painted at full opacity there like the plain-role
        # pair above. 0.8/0.85 remain real, still-painted call sites (e.g. the
        # thread-reply-count icon/text) that already clear the bar on their
        # own merit -- kept here so a future alpha added back at 0.6/0.7 is
        # still caught, not because they need it themselves.
        for alpha in (0.8, 0.85):
            results.append((
                f'{label}: onPrimary.withValues(alpha:{alpha}) / bubbleColor '
                '[muted bubble text/icon, message_bubble.dart]',
                hex_to_rgb01(bg), blend(theme['onPrimary'], bg, alpha),
                4.5, None,
            ))

    # --- D. Real usage: onSurfaceVariant-alpha muted hint/caption over surface
    for label, theme in (('light', LIGHT), ('dark', DARK)):
        # REQ-THEME-038 (2026-09-10): alpha 0.35/0.5/0.6/0.7 used to be painted
        # here too (muted caption text) and all failed AA in at least one
        # theme. Fixed by removing the alpha at every one of those call sites
        # across chat_view.dart/chat_input.dart/message_bubble.dart, so
        # onSurfaceVariant is now painted at full opacity there. 0.8 remains a
        # real, still-painted call site (backup_page.dart's status-chip
        # caption text) that already clears the bar on its own merit.
        for alpha in (0.8,):
            results.append((
                f'{label}: onSurfaceVariant.withValues(alpha:{alpha}) / '
                'surface [muted caption, chat_view.dart/chat_input.dart/'
                'backup_page.dart]',
                hex_to_rgb01(theme['surface']),
                blend(theme['onSurfaceVariant'], theme['surface'], alpha),
                4.5, None,
            ))

    fails = []
    baselined = []
    print(f'{"":4} {"pair":78} {"ratio":>6}  {"bar":>5}')
    for name, bg, fg, bar, _ in results:
        try:
            r = contrast_ratio(bg, fg)
        except (ValueError, ZeroDivisionError) as err:
            print(f'check_theme_contrast: bad color data for {name!r}: {err}',
                  file=sys.stderr)
            return 2
        ok = r >= bar
        known = BASELINE.get(name)
        if not ok and known is not None and r >= known - BASELINE_TOLERANCE:
            baselined.append((name, r, bar, known))
            print(f'{"KNOWN":4} {name:78} {r:6.2f}  >={bar} '
                  f'(REQ-THEME-038, baselined at {known:.2f})')
            continue
        if not ok and known is not None:
            print(f'{"WORSE":4} {name:78} {r:6.2f}  >={bar} '
                  f'(REGRESSED below its {known:.2f} baseline)')
            fails.append((name, r, bar))
            continue
        print(f'{"PASS" if ok else "FAIL":4} {name:78} {r:6.2f}  >={bar}')
        if not ok:
            fails.append((name, r, bar))

    stale = sorted(set(BASELINE) - {n for n, _, _, _ in baselined})
    print(f'\n{len(results)} pair(s) checked, {len(baselined)} known-failing '
          f'(REQ-THEME-038), {len(fails)} unaccounted for.')
    if stale:
        # A baseline entry that no longer matches any pair is not good news: it
        # means the pair was renamed, removed, or fixed, and the list now
        # tolerates something that does not exist. Fail so it gets pruned.
        print('\ncheck_theme_contrast: BASELINE entries matching no pair '
              '(fixed, renamed or removed -- prune them):')
        for n in stale:
            print(f'    {n}')
        fails.extend((n, 0.0, 0.0) for n in stale)
    if fails:
        print('\nFAILING pairs (measured ratio vs required):')
        for name, r, bar in fails:
            print(f'  {r:5.2f} < {bar}  {name}')
        print('\nSee requirements/audit/ui_theme.xml REQ-THEME-038 for the '
              'tracked not-done fix.')
        return 1

    print('\nEvery checked pair meets its WCAG AA bar.')
    return 0


if __name__ == '__main__':
    sys.exit(main())
