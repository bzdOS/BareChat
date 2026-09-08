<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-CHAT-018 — reconciliation

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 1 test now carries `covers: REQ-CHAT-018`

## Clauses

| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | Partial input text survives device rotation | NONE | TEST | chat_input_test.dart: REQ-CHAT-018 group — types text via enterText, resizes view from 800x800 to 1200x500, asserts controller.text and find.text both still show 'hello world' |
## Test quality

| test | check | action |
|------|-------|--------|
| chat_input_test.dart REQ-CHAT-018 | enterText → resize → assert text persists | verified can fail: temporarily added widget.controller.clear() in BCInputBar.build, test failed on line 824, then reverted |

## Duplicates

| a | b | identical in | action |
|---|---|--------------|--------|
| (none) | | | |

## ESCALATE

- (none)

## Notes
Proved the test can fail by injecting controller.clear() into BCInputBar.build — test correctly failed, then the break was reverted.

SUMMARY: REQ-CHAT-018 clauses=1 test=1 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=1 fixed=0 added=1 deleted=0 dupes=0 escalations=0
