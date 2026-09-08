<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-PLAT-035 — reconciliation
VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests now carry `covers: REQ-PLAT-035`

## Clauses
| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | Open a chat; attempt to send photo/video; verify camera opens, user can take photo/video, media is added to message | DEVICE-TODO | DEVICE-TODO | Requires real camera hardware. `chat_view_camera_test.dart` tests the camera capture flow with a fake `ImagePickerPlatform` (covers REQ-MEDIA-025), proving the wiring from attachment sheet → `ImagePicker().pickImage(source: ImageSource.camera)` → `_uploadAndSend`. But the actual camera-open/take-photo step is platform-channel-only. |

## Test quality
| test | check | action |
|------|-------|--------|
| `chat_view_camera_test.dart` REQ-MEDIA-025 group | Camera capture stages file in composer | covers REQ-MEDIA-025; exercises the camera wiring but not the real camera hardware |

## Duplicates
REQ-MEDIA-025's own test covers the same camera wiring.

## ESCALATE
None.

## Notes
No new test written: the camera wiring is already covered by REQ-MEDIA-025. The actual camera-open/take-photo step requires real hardware.

SUMMARY: REQ-PLAT-035 clauses=1 test=0 test-weak=0 e2e-tool=0 device-done=0 device-todo=1 none=0 unknown=0 annotated=0 fixed=0 added=0 deleted=0 dupes=1 escalations=0
