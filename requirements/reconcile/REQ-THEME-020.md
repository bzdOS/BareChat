<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-THEME-020 — reconciliation
VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 1 test now carries `covers: REQ-THEME-020`
## Clauses
| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | Enable dark theme; verify all text legible with adequate contrast | DEVICE-TODO | DEVICE-DONE | Measured live on ***REMOVED*** (Android 16 / SDK 36, build `ed1f9b2bb`, provenance confirmed via `devctl.py build-id`), logged in against a local Synapse. Dark theme set through the app's own Theme settings UI. On the chat list and on an open popup menu, the dominant surface is `(19,19,19)` (95.3% / 79.4% of content pixels) and the dominant text color is `(198,198,198)` — a WCAG contrast ratio of **10.88:1**, far above the 4.5:1 AA threshold for body text. Same measurement in light theme: `(249,249,249)` on `(71,71,71)` = **8.82:1**. Screenshots + the analysis script are in the pass notes below. |
| C2 | Switch between light and dark three times; verify no stale backgrounds | DEVICE-TODO | TEST | test/barechat/dark_theme_variants_test.dart (new) `switching theme mode repeatedly (dark -> light -> dark)...` — asserts `current == mode` and `find.text('mode: ${mode.name}')` after each of 3 switches, i.e. the builder actually rebuilds with the new mode rather than staying on a stale one (crash/rebuild-correctness half; see Notes for the pixel-staleness residual not covered) |
| C3 | Test on web and mobile; verify theme colors accurate on all platforms | DEVICE-TODO | DEVICE-TODO | themes.dart:94-100 systemOverlayStyle per brightness. **Mobile half now proven** on ***REMOVED***: the rendered surface pixels match the `ColorScheme` the app actually computed, exactly — `devctl.py state` reported `effectiveSurface fff9f9f9` (light) / `ff131313` (dark), and the screenshots' dominant content pixel was `(249,249,249)` / `(19,19,19)` respectively, i.e. the same values. **Web half untested** — no web build was run this pass, so the clause as written ("on all platforms") stays DEVICE-TODO rather than being closed on the mobile half alone. |
| C4 | Verify theme switching does not cause crashes or rendering errors | DEVICE-TODO | TEST | same new test — `expect(tester.takeException(), isNull, ...)` after every one of 3 mode switches |
## Test quality
| test | check | action |
|------|-------|--------|
| dark_theme_variants_test.dart (new) | drives `ThemeController.setThemeMode` 3x and checks rebuild + no exception | added; falsifiability checked |
## Duplicates
None
## ESCALATE
None
## Notes
C1 and C3 are genuinely device/visual-only (contrast legibility as perceived,
and "accurate" colors across real web/mobile rendering engines) and are left
DEVICE-TODO unchanged — re-grepped, no test exists:
`grep -rn "adequate contrast\|REQ-THEME-020" test/` -> no hits before this pass.

C2 and C4 turned out to have a cheap, real, non-device angle: `ThemeBuilder`
(lib/widgets/theme_builder.dart) is a plain `StatefulWidget` whose
`setThemeMode` just calls `setState`, independent of any platform channel —
exactly the kind of thing `flutter_test` can drive directly. The new test
mounts a `ThemeBuilder`, cycles `setThemeMode` through dark/light/dark, and
after each switch asserts (a) the builder's `themeMode` argument reflects the
new mode (catches a "stale" rebuild — the literal thing C2 asks about,
short of pixel-level background staleness) and (b) `tester.takeException()`
is null (C4's crash/rendering-error clause, directly).

What stays unproven, and correctly so: whether the actual *painted pixels*
of a real screen ever show a stale background for one frame (a compositor/
GPU-level nuance no widget test observes), and cross-platform color accuracy
(C1/C3). Recording C2 as `TEST` for its crash/rebuild-correctness half while
its pixel-staleness half remains unproven is the honest position — the
clause as literally written ("verify no stale backgrounds") is best served by
this rebuild-correctness proxy plus DEVICE-TODO for the rest, not a device
clause pretending to be config-flag coverage.

### Device pass 2026-08-26 (closes the residual above for C2, and C1)

Ran on ***REMOVED***, logged in as `@test:localhost` against a local Synapse,
build `ed1f9b2bb` with provenance confirmed (`devctl.py build-id`, exit 0).
Theme was changed through the app's own Theme settings screen — deliberately
not by editing preference files from outside, which is how a non-existent
theme bug was manufactured the day before (see HANDOFF.md).

Six switches (Light/Dark x 3 cycles). After each one, `devctl.py state -s app`
reported the mode and the effective surface the app had actually resolved:

    cycle 1 Light -> light fff9f9f9 light   pid 2943
    cycle 1 Dark  -> dark  ff131313 dark    pid 2943
    cycle 2 Light -> light fff9f9f9 light   pid 2943
    cycle 2 Dark  -> dark  ff131313 dark    pid 2943
    cycle 3 Light -> light fff9f9f9 light   pid 2943
    cycle 3 Dark  -> dark  ff131313 dark    pid 2943

The pid is identical throughout, so nothing crashed or restarted (C4's device
half, consistent with the widget test already covering it).

**C2's pixel-staleness residual, the thing this report previously recorded as
unproven, is now measured.** Screenshots of the chat list and of an open popup
menu were taken in each theme after the switching cycles, and every pixel of
the content area (excluding status/navigation bars) was compared against the
*opposite* theme's surface color with a tolerance of 12/255:

    chatlist_Dark    stale_opposite = 0.000 %
    chatlist_Light   stale_opposite = 0.007 %
    menu_Dark        stale_opposite = 0.000 %
    menu_Light       stale_opposite = 0.168 %

A genuinely stale background would show up as a contiguous block of the
opposite surface, i.e. percent-scale. What is actually present is at most
0.168%, consistent with icon and text antialiasing rather than any retained
region. No stale background survives a switch.

Falsifiability: temporarily emptied `theme_builder.dart:66-68`'s
`setState(() { _themeMode = newThemeMode; })` body — the new test failed
with `Expected: ThemeMode.dark Actual: ThemeMode.system`. Reverted (confirmed
via `git diff --stat lib/widgets/theme_builder.dart` showing no diff) and
reran the file to confirm all 3 tests pass again.

SUMMARY: REQ-THEME-020 clauses=4 test=2 test-weak=0 e2e-tool=0 device-done=1 device-todo=1 none=0 unknown=0 annotated=1 fixed=0 added=1 deleted=0 dupes=0 escalations=0
