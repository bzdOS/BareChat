<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-EMOJI-006 — reconciliation

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests (pre-existing `covers:` annotations confirmed here)

## Clauses

| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | (see evidence) | TEST | TEST | test/barechat/webp_alpha_decode_test.dart:55 test "REQ-EMOJI-006: real WebP-with-alpha fixture sanity" — expect(String.fromCharCodes(_realWebpWithAlpha.sublist(0, 4)), 'RIFF');; expect(String.fromCharCodes(_realWebpWithAlpha.sublist(8, 12)), 'WEBP'); |
| C2 | (see evidence) | TEST | TEST | test/barechat/webp_alpha_decode_test.dart:67 test "REQ-EMOJI-006: dart:ui.instantiateImageCodec preserves WebP alpha" — expect(image.width, _size);; expect(image.height, _size); |

Full verify text (for reference): Join a room with custom emoji, send a message; custom emoji appear instantly without a loading spinner. Custom emoji in .webp format display with transparent backgrounds (not black). Emoji packs load within 2 seconds.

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
pass. This report confirms each one programmatically: for every `covers: REQ-EMOJI-006` line found,
the nearest following test/group declaration was located and scanned for real `expect(`/`check(`
calls, quoted above rather than assumed. Where no assertion was found nearby the status is
`TEST-WEAK` or `UNKNOWN` rather than `TEST` — an existing annotation is not itself proof.

SUMMARY: REQ-EMOJI-006 clauses=2 test=2 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=2 fixed=0 added=0 deleted=0 dupes=0 escalations=0
