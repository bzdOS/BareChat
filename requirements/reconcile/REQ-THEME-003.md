<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-THEME-003 — reconciliation
VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 2 tests now carry `covers: REQ-THEME-003`
## Clauses
| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | Scroll through list in light and dark themes; confirm scrollbar color/style appropriate | DEVICE-TODO | TEST | test/barechat/scrollbar_theme_test.dart (new) — `the scrollbar thumb/track colors derive from the active ColorScheme, not a hardcoded default` asserts `resolveThumb(theme) == theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.6)`; `light and dark themes produce genuinely different scrollbar colors...` asserts `resolveThumb(light)` is not `resolveThumb(dark)`, and each still matches its own colorScheme |
## Test quality
| test | check | action |
|------|-------|--------|
| scrollbar_theme_test.dart (new) | reads `ThemeData.scrollbarTheme` for both brightnesses | added; falsifiability checked |
## Duplicates
None
## ESCALATE
None
## Notes
Re-grepped before this pass: `grep -rn "scrollbarTheme\|ScrollbarThemeData" test/` -> no hits, confirming the prior DEVICE-TODO was accurate at the time.

On reflection this clause is not device-only the way REQ-THEME-004/012 (Android
system nav/status bar color) genuinely are: a `Scrollbar`'s thumb/track are
painted entirely by Flutter's own compositor via `ScrollbarThemeData`
(themes.dart:113-129), never handed off to platform/OS chrome, so whether it
actually derives from the active `ColorScheme` — as opposed to falling back
to Flutter's hardcoded default styling, which is exactly what themes.dart's
own comment at :107-112 says this code exists to prevent — is directly
observable via `FluffyThemes.buildTheme`, the same pure-function harness
`transparent_navbar_theme_test.dart` and `theme_font_test.dart` already use
for other `themes.dart` clauses. New file, one requirement, matching that
established one-file-per-theme-topic convention.

What stays unproven, correctly: whether the color is subjectively "appropriate"
to a human eye and whether Radius/thickness look right when actually painted —
that residual is real but is now a much smaller gap than "no test at all".

Falsifiability: temporarily changed themes.dart:121's resting thumb color
from `colorScheme.onSurfaceVariant.withValues(alpha: 0.6)` to `Colors.grey` —
both new tests failed (wrong resolved color; light/dark thumb equal since
Colors.grey isn't theme-derived). Reverted (confirmed via `git diff --stat
lib/config/themes.dart` showing no diff) and reran the file to confirm both
tests pass again.

SUMMARY: REQ-THEME-003 clauses=1 test=1 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=2 fixed=0 added=2 deleted=0 dupes=0 escalations=0
