<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-MEDIA-043 — reconciliation

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests (pre-existing `covers:` annotations confirmed here)

## Clauses

| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | (see evidence) | TEST | TEST | test/barechat/exif_stripper_test.dart:43 test "ExifStripper.readOrientation (REQ-MEDIA-043)" — expect(ExifStripper.readOrientation(_jpegWithoutExif()), 1);; expect(ExifStripper.readOrientation(Uint8List.fromList([0x89, 0x50, 0x4E, 0x47])), 1); |
| C2 | (see evidence) | TEST | TEST | test/barechat/image_orientation_test.dart:32 test "ImageOrientation.bake (REQ-MEDIA-043)" — expect(ExifStripper.readOrientation(source), 6);; expect(sourceFrame.image.width, 2); |

Full verify text (for reference): Upload a photo taken in portrait or with auto-rotation, send it, and verify it displays in the correct orientation in the chat and when opened.

## Test quality

| test | check | action |
|------|-------|--------|
| (none) | | |

## Duplicates

| a | b | identical in | action |
|---|---|--------------|--------|
| (none) | | | |

## ESCALATE

- (none)

## Notes

This requirement already carried `covers:` annotation(s) from an earlier reconciliation
pass. This report confirms each one programmatically: for every `covers: REQ-MEDIA-043` line found,
the nearest following test/group declaration was located and scanned for real `expect(`/`check(`
calls, quoted above rather than assumed. Where no assertion was found nearby the status is
`TEST-WEAK` or `UNKNOWN` rather than `TEST` — an existing annotation is not itself proof.

SUMMARY: REQ-MEDIA-043 clauses=2 test=2 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=2 fixed=0 added=0 deleted=0 dupes=0 escalations=0
