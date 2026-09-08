<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-MEDIA-019 — reconciliation
VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 1 new test file carries `covers: REQ-MEDIA-019`

## Clauses
| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | Controls hidden initially | NONE | TEST | media_019_video_controls_toggle_test.dart: IgnorePointer.ignoring == true initially |
| C2 | Tap reveals controls, tap again hides | NONE | TEST | media_019_video_controls_toggle_test.dart: IgnorePointer toggles on tap |

## Test quality
| test | check | action |
|------|-------|--------|
| media_019_video_controls_toggle_test.dart 'controls not tappable initially' | bottom-bar IgnorePointer.ignoring == true | new test, covers: REQ-MEDIA-019 C1 |
| media_019_video_controls_toggle_test.dart 'tapping reveals controls' | IgnorePointer toggles on tap | new test, covers: REQ-MEDIA-019 C2 |

## Duplicates
None — video_preview_test.dart tests dispose/lifecycle but not controls visibility toggle.

## ESCALATE
None.

## Notes
The test drives the real BCVideoPreview against a fake VideoPlayerPlatform. It verifies the IgnorePointer widget's `ignoring` property toggles on tap, which is the mechanism that hides/shows the controls. This is a behavioral test, not a visual one — it proves the gesture wiring works.

SUMMARY: REQ-MEDIA-019 clauses=2 test=2 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=3 fixed=0 added=2 deleted=0 dupes=0 escalations=0
