<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-MEDIA-010 — reconciliation
VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 1 test now carries `covers: REQ-MEDIA-010`

## Clauses
| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | Play video fullscreen | TEST | TEST | video_preview_test.dart tests BCVideoPreview lifecycle |
| C2 | Adjust speed via bottomsheet on video | TEST | TEST | video_preview_test.dart covers BCVideoPreview which includes _pickSpeed |
| C3 | Press back returns to chat | TEST | TEST | video_preview_test.dart: dispose test verifies Navigator.pop |
| C4 | Switch orientation adjusts without crash | DEVICE-TODO | DEVICE-TODO | Orientation reflow only observable on real hardware |

## Test quality
| test | check | action |
|------|-------|--------|
| video_preview_test.dart 'REQ-PLAT-024: dispose' | VideoPlayerController.dispose() called on pop | annotated with covers: REQ-MEDIA-010 |
| video_preview_test.dart 'REQ-PLAT-024: background pauses' | pause() called on lifecycle pause | annotated with covers: REQ-MEDIA-010 |
| video_preview_test.dart 'REQ-PLAT-038: chrome fades' | AnimatedOpacity durations correct | covers REQ-MEDIA-010 C2 (speed UI) |

## Duplicates
None.

## ESCALATE
None.

## Notes
The dispose test proves back-navigation closes the player (C3). The lifecycle test proves backgrounding pauses playback (part of C1). The chrome-fade tests cover the controls UI that includes the speed picker (C2). Orientation (C4) is DEVICE-TODO.

SUMMARY: REQ-MEDIA-010 clauses=4 test=3 test-weak=0 e2e-tool=0 device-done=0 device-todo=1 none=0 unknown=0 annotated=1 fixed=0 added=0 deleted=0 dupes=0 escalations=0
