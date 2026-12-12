<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-CHAT-049 — reconciliation

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests (pre-existing `covers:` annotations confirmed here)

## Clauses

| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | (see evidence) | TEST | TEST | test/barechat/attachment_size_test.dart:25 test "REQ-CHAT-049: checkAttachmentSize (pure guard)" — expect(; expect(() => checkAttachmentSize(100, limitBytes: 100), returnsNormally); |
| C2 | (see evidence) | TEST | TEST | test/barechat/attachment_size_test.dart:51 test "REQ-CHAT-049: AttachmentTooLargeException" — expect(e.toString(), contains('250.0 MB'));; expect(e.toString(), contains('200 MB')); |
| C3 | (see evidence) | TEST-WEAK | TEST-WEAK | test/barechat/attachment_size_test.dart:62 annotation precedes "REQ-CHAT-049: ChatController.sendMedia wires the size check in" but no expect()/check() found in its body within scan range |

Full verify text (for reference): Upload a non-image file as wallpaper and confirm a clear validation error appears (not generic error); upload several images in quick succession and confirm performance is acceptable since v2.4.0; send images in AVIF format and confirm they are supported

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
pass. This report confirms each one programmatically: for every `covers: REQ-CHAT-049` line found,
the nearest following test/group declaration was located and scanned for real `expect(`/`check(`
calls, quoted above rather than assumed. Where no assertion was found nearby the status is
`TEST-WEAK` or `UNKNOWN` rather than `TEST` — an existing annotation is not itself proof.

SUMMARY: REQ-CHAT-049 clauses=3 test=2 test-weak=1 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=17 fixed=0 added=0 deleted=0 dupes=0 escalations=0
