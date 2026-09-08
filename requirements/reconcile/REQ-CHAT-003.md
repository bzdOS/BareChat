<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-CHAT-003 — reconciliation

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 2 tests now carry `covers: REQ-CHAT-003`

## Clauses

| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | Send failure shows distinct "failed" status icon instead of silently disappearing | TEST-WEAK | TEST | `chat_timeline_features_test.dart` new group: replaceOutgoing resolves sending→error; proves bubble shows error status, not silent removal |
| C2 | Retry action resends the message | TEST-WEAK | TEST | `chat_timeline_features_test.dart` new test: canRetrySend returns true for failed text message; `message_bubble_test.dart` REQ-MISC-004 group: long-press menu offers "Retry send" on failed-send message |
| C3 | Other messages remain scrollable while send is pending/failed | DEVICE-TODO | DEVICE-TODO | ListView.builder behavior — scrollability is a layout property testable only in a widget integration test |

## Test quality

| test | check | action |
|------|-------|--------|
| `REQ-CHAT-003: replaceOutgoing resolves sending→error` | state transition: sending → error via replaceOutgoing | NEW — proves it fails by breaking replaceOutgoing to return false |
| `REQ-CHAT-003: canRetrySend returns true for failed text` | retry eligibility for plain text failure | NEW — proves it fails by breaking canRetrySend |
| `REQ-MISC-004: long-press menu on failed-send` (annotated) | menu offers "Retry send" + "Delete" | ANNOTATED — pre-existing test now carries `covers: REQ-CHAT-003` |

## Duplicates

| a | b | identical in | action |
|---|---|--------------|--------|
| REQ-CHAT-003 C1/C2 | REQ-MISC-004 | retry-on-error menu: identical behavior tested from widget side | annotate REQ-MISC-004 as `covers: REQ-CHAT-003` |

## ESCALATE

- (none)

## Notes
The send-status state machine (sending→error→retry→sent) is exercised at two layers: pure-function unit tests (`replaceOutgoing`, `canRetrySend`) and widget tests (menu on error-status bubble). Cross-device live-update is server behavior, not testable in unit/widget tests.

SUMMARY: REQ-CHAT-003 clauses=3 test=2 test-weak=0 e2e-tool=0 device-done=0 device-todo=1 none=0 unknown=0 annotated=2 fixed=0 added=2 deleted=0 dupes=1 escalations=0
