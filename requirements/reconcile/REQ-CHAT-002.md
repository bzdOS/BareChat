<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-CHAT-002 — reconciliation

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests

## Clauses

| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | Select 3 files and send in one action; all appear in message and are deliverable | NONE | NONE | UI/FFI flow — no pure-logic unit test can cover the multi-file send loop (chat_view.dart:301-333). The send path calls `_uploadAndSendAll` which iterates `_uploadOneMedia`, all coupled to the native FFI backend. |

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
Multi-file send is implemented (chat_view.dart:301-313, :497-513) but the verify path requires selecting files through ImagePicker/FilePicker and uploading via the FFI backend — no testable pure logic exists to unit-test. The chat_input_test.dart multi-file batch UI tests (captionable flag) test the input bar, not the send loop.

Re-investigated this pass: `test/barechat/chat_view_pending_files_test.dart` (REQ-MEDIA-042's own test, group `BCChatView multi-image attach`) already stages a batch of 2+ files via a fake `FilePicker` and verifies they're all listed as one staged unit, plus REQ-MEDIA-030's own "tapping Send clears the staged file" test confirms one Send tap clears the whole batch in one action — genuinely the closest thing to C1's "select N files ... send in one action; all appear in the message" that exists. It stops short of C1, though: those tests never assert delivery (staged files are cleared optimistically before `_sendStaged` even resolves; with the test's uninitialized backend, the actual upload call inside `_sendStaged` would throw on the very first file, so a loop-completion/"all N delivered" assertion cannot honestly be made without a live backend session — the same FFI-coupling reason the original report gave). Left `NONE`; `grep -rn "REQ-CHAT-002" test/` -> no hits.

SUMMARY: REQ-CHAT-002 clauses=1 test=0 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=1 unknown=0 annotated=0 fixed=0 added=0 deleted=0 dupes=0 escalations=0
