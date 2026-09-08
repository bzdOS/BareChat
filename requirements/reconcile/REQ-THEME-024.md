<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-THEME-024 — reconciliation
VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 1 test now carries `covers: REQ-THEME-024`
## Clauses
| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | Open select menus in light/dark themes; verify legible text and matching backgrounds | DEVICE-TODO | DEVICE-DONE | Opened the chat list's "Room options" popup menu on a real screen in **both** themes (***REMOVED***, Android 16, build `ed1f9b2bb`, provenance confirmed; theme switched through the app's own settings UI, not by editing files). Legibility measured, not eyeballed: dominant menu text `(198,198,198)` on surface `(19,19,19)` = **10.88:1** in dark, `(71,71,71)` on `(249,249,249)` = **8.82:1** in light — both well past WCAG AA 4.5:1. Backgrounds match the rest of the app (see C3). The rendered menu was also inspected visually in light theme: all eleven entries (Join Room … Logout) legible, no unstyled or inverted region. |
| C2 | Check theme-aware text interaction prompts display with correct colors | DEVICE-TODO | TEST | test/barechat/text_selection_theme_test.dart (new) `the text-selection highlight and handle colors derive from the active ColorScheme in both brightnesses...` — asserts `selectionColor == colorScheme.onSurface.withAlpha(128)`, `selectionHandleColor == colorScheme.secondary` for both brightnesses, and that light/dark handle colors differ |
| C3 | Verify menu and chat list backgrounds use same palette | DEVICE-TODO | DEVICE-DONE | The residual this report called out as needing "a real screen" was measured on one. Dominant content pixel, chat list vs. open popup menu, same device and session: dark `(19,19,19)` vs `(19,19,19)`; light `(249,249,249)` vs `(249,249,249)` — identical in both themes, and identical to the `ColorScheme.surface` the app itself reported for that moment (`devctl.py state -s app` -> `effectiveSurface ff131313` / `fff9f9f9`). So the two surfaces don't merely both lack an override, they demonstrably paint the same value. |
## Test quality
| test | check | action |
|------|-------|--------|
| text_selection_theme_test.dart (new) | reads `ThemeData.textSelectionTheme` for both brightnesses | added; falsifiability checked |
## Duplicates
None
## ESCALATE
None
## Notes
C2 is the "text interaction prompts" clause — `TextSelectionThemeData`
(themes.dart:136-139) is, like the scrollbar (REQ-THEME-003) and avatar
transparency (REQ-THEME-013), painted entirely by Flutter's own compositor,
not handed to platform chrome, so its derivation from `ColorScheme` is
directly testable via the same `FluffyThemes.buildTheme` harness technique
already established by `transparent_navbar_theme_test.dart` and
`scrollbar_theme_test.dart`.

The following two paragraphs record why C1 and C3 were left `DEVICE-TODO` at
the time of the original pass. **Both were closed on 2026-08-26** — see the
device-pass section below; the reasoning is kept because it is still the
correct reason not to have converted them into widget tests.

C1 and C3 stayed `DEVICE-TODO`, deliberately not converted: C1's dropdown/menu
component theming (themes.dart:57-61) is Material 3's own default styling
driven by `useMaterial3: true` + `colorScheme` — there is no app-specific
branch or computed value to assert beyond "the app didn't override it",
which is exactly the "config flag is set" pattern the methodology warns off.
C3 ("menu and chat list backgrounds use the same palette") is similarly just
an absence of override on both sides — asserting "no backgroundColor was
passed" on two different widgets doesn't demonstrate they'd actually paint
the same pixel color when rendered; that residual genuinely needed a real
screen, and got one. Re-grepped: `grep -rn "REQ-THEME-024" test/` -> no hits
before that pass on any clause.

### Device pass 2026-08-26 (closes C1 and C3)

Both clauses were left DEVICE-TODO above with the explicit reasoning that
"absence of an override" is not evidence and that confirming the rendered
colors genuinely match "needs a real screen". That screen was run: logged in
as `@test:localhost` on ***REMOVED***, theme switched via the app's own Theme
settings, chat list and popup menu captured in each theme, and the pixels
measured rather than described. Numbers in the C1/C3 evidence cells.

Method note: the theme was changed **through the UI**, never by editing
`shared_prefs` from outside — that shortcut is what fabricated a non-existent
theme bug the day before (HANDOFF.md has the full account). Build provenance
was checked first with `devctl.py build-id` so the screen being measured was
known to be the current source.

Falsifiability: temporarily changed themes.dart:138's
`selectionHandleColor: colorScheme.secondary` to `Colors.pink` — the new test
failed. Reverted (confirmed via `git diff --stat lib/config/themes.dart`
showing no diff) and reran the file to confirm it passes again.

SUMMARY: REQ-THEME-024 clauses=3 test=1 test-weak=0 e2e-tool=0 device-done=2 device-todo=0 none=0 unknown=0 annotated=1 fixed=0 added=1 deleted=0 dupes=0 escalations=0
