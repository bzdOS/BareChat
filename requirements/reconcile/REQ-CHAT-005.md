<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-CHAT-005 — reconciliation

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests (new test added)

## Clauses

| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | Deleted message immediately disappears from the timeline | NONE | TEST | `chat_timeline_features_test.dart` new group: replaceOutgoing swaps live message for redacted marker; proves original is replaced, not silently left |
| C2 | Attribution ("deleted by") is correct and remains stable with many deletions | NONE | UNKNOWN | _redactedBody renders "Message removed" with optional reason (message_bubble.dart:1643-1671); no test asserts correctness of attribution text or stability under rapid successive deletions |

## Test quality

| test | check | action |
|------|-------|--------|
| `REQ-CHAT-005: replaceOutgoing swaps live message for redacted marker` | list entry replaced: original gone, redacted marker present with correct body | NEW — proves it fails by breaking replaceOutgoing to return false |

## Duplicates

| a | b | identical in | action |
|---|---|--------------|--------|
| REQ-CHAT-005 C1 | redact_permissions_test.dart REQ-MOD-003 | redact permissions: tests who can redact, not that the timeline list updates | no overlap — distinct layers |

## ESCALATE

- (none)

## Notes
Message deletion is a two-step flow: ChatController.deleteMessage calls _backend.redact (native FFI) then removes the event from the local events list. The new unit test covers the list-removal step (replaceOutgoing) which is the core "disappears from timeline" behavior. The native redact call is exercised by the e2e tests.

SUMMARY: REQ-CHAT-005 clauses=2 test=1 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=1 annotated=1 fixed=0 added=1 deleted=0 dupes=0 escalations=0
