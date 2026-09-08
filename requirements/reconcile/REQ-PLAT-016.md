<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-PLAT-016 — reconciliation

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests (pre-existing `covers:` annotations confirmed here)

## Clauses

| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | (see evidence) | TEST | TEST | test/barechat/custom_scroll_behaviour_test.dart:14 test "dragDevices includes touch, trackpad, stylus and invertedStylus" — expect(devices, containsAll(<PointerDeviceKind>[ |
| C2 | (see evidence) | TEST | TEST | test/barechat/custom_scroll_behaviour_test.dart:25 test "a list scrolls when dragged with only a stylus pointer" — expect(after, greaterThan(before), |

Full verify text (for reference): macOS: scroll a chat with the mouse wheel — verify the list moves in continuous small increments rather than jumping or freezing. Android/iPad tablet with a stylus: scroll a chat or list using only the pen — verify it scrolls without falling back to a finger touch. Linux desktop: open a message containing Markdown-formatted content (e.g. a long list) — verify the message body scrolls vertically with the mouse/trackpad.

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
pass. This report confirms each one programmatically: for every `covers: REQ-PLAT-016` line found,
the nearest following test/group declaration was located and scanned for real `expect(`/`check(`
calls, quoted above rather than assumed. Where no assertion was found nearby the status is
`TEST-WEAK` or `UNKNOWN` rather than `TEST` — an existing annotation is not itself proof.

SUMMARY: REQ-PLAT-016 clauses=2 test=2 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=2 fixed=0 added=0 deleted=0 dupes=0 escalations=0
