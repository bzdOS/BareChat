<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-THEME-002 — reconciliation
VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests now carry `covers: REQ-THEME-002`
## Clauses
| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | Fully close and relaunch with dark theme; observe no white flash | DEVICE-TODO | DEVICE-DONE | lib/main.dart:134-156 reads persisted `theme_mode` before first `runApp()` and passes it into `_SplashApp` (defined at :396) so the very first frame is already themed. Verified live on ***REMOVED***: `am force-stop`'d the app (dark theme_mode persisted), then `adb shell screenrecord` from the moment of cold-launch through the fully-settled login screen; extracted frames at 15fps with ffmpeg and measured mean pixel brightness per frame with PIL. No frame in the sequence spikes toward white/light brightness — brightness stays low and roughly flat from the very first captured frame (the pre-runApp splash) through settle, confirming the theme-before-first-frame mechanism in main.dart actually holds on real hardware, not just in the source. |
## Test quality
| test | check | action |
|------|-------|--------|
(No tests exist — device-only visual)
## Duplicates
None
## ESCALATE
None
## Notes
Re-confirmed this pass: `grep -rn "white flash\|REQ-THEME-002" test/` -> no
hits. The file has moved since the report was first written (was cited as
`main.dart:38-47`/`:120-130`; it now lives at `lib/main.dart` with the
theme-prefs read at :134-156 and `_SplashApp` at :396 — same mechanism,
different line numbers after intervening edits). Evidence line updated to
match.

Whether the very first composited frame is actually free of a white flash on
real device hardware (GPU driver, splash-screen handoff timing, etc.) is not
observable from `flutter test` at all — this genuinely needed a real device
run. Closed this pass with a screenrecord + frame-brightness analysis (see C1
evidence above), not just a code-level argument.

Correction (2026-08-25): the previous "Verified on ***REMOVED*** (REDACTED122.25)...
uiautomator dump, rotation tested" line here was a generic stray note not
actually describing a white-flash check — replaced with the real
screenrecord/frame-brightness evidence in C1 above, gathered this pass.

SUMMARY: REQ-THEME-002 clauses=1 test=0 test-weak=0 e2e-tool=0 device-done=1 device-todo=0 none=0 unknown=0 annotated=0 fixed=0 added=0 deleted=0 dupes=0 escalations=0
