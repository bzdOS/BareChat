<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-EMOJI-004 — reconciliation

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests (pre-existing `covers:` annotations confirmed here)

## Clauses

| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | (see evidence) | TEST | TEST | test/barechat/sticker_bg_removal_logic_test.dart:48 test "REQ-EMOJI-004: removeSolidBackground (solid/near-solid background)" — expect(pixel, [255, 0, 0, 255], reason: 'center red subject pixel ($x,$y) must stay opaque and unchanged');; expect(pixel[3], 0, reason: 'border white pixel ($x,$y) must become transparent'); |
| C2 | (see evidence) | TEST | TEST | test/barechat/sticker_bg_removal_logic_test.dart:104 test "REQ-EMOJI-004: removeSolidBackground (safety gates — leaves image unchanged)" — expect(after, before, reason: 'pixel ($x,$y) must be untouched when corners disagree');; expect(after, before); |
| C3 | (see evidence) | TEST | TEST | test/barechat/sticker_bg_removal_logic_test.dart:167 test "REQ-EMOJI-004: removeSolidBackground (mixed pre-existing transparency)" — expect(pixel, [255, 0, 0, 255]);; expect(pixel[3], 0, reason: 'pixel ($x,$y)'); |
| C4 | (see evidence) | TEST | TEST | test/barechat/sticker_bg_removal_logic_test.dart:194 test "REQ-EMOJI-004: removeSolidBackgroundBytes (PNG round trip)" — expect(decoded.width, 5);; expect(decoded.height, 5); |

Full verify text (for reference): Import a sticker pack with a non-Latin name; it accepts the name. Attempt to import a pack with a duplicate name; dialog offers "Replace" or "Skip All" options. Rearrange pack order in settings; changes persist. Upload a photo with a solid background as a new sticker; verify the app applies automatic background removal before saving it to the pack, and the resulting sticker displays with a transparent background rather than the original one.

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
pass. This report confirms each one programmatically: for every `covers: REQ-EMOJI-004` line found,
the nearest following test/group declaration was located and scanned for real `expect(`/`check(`
calls, quoted above rather than assumed. Where no assertion was found nearby the status is
`TEST-WEAK` or `UNKNOWN` rather than `TEST` — an existing annotation is not itself proof.

SUMMARY: REQ-EMOJI-004 clauses=4 test=4 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=4 fixed=0 added=0 deleted=0 dupes=0 escalations=0
