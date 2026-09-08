<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-CHAT-007 — reconciliation

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 1 (1 new test group, 2 tests)
ANNOTATED: 1 test group now carries `covers: REQ-CHAT-007 C1`

## Clauses

| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | Message info shows delivery status (sent/delivered) | NONE | TEST | test/barechat/message_bubble_test.dart, group `REQ-CHAT-007: outgoing message send-status icon`: `expect(find.byType(CircularProgressIndicator), findsOneWidget); expect(find.text('Sending...'), findsOneWidget)` for `status: sending`, and `expect(find.byIcon(Icons.check), findsOneWidget); expect(find.text('Sending...'), findsNothing)` for `status: sent` (added; falsifiability checked by swapping the `sending`/`sent` icon branches in `_StatusIcon` and watching the first test fail, then reverting) |
| C2 | Read receipts list with timestamps | NONE | NONE | `_MessageInfoSheet` (message_bubble.dart:5557-5690) fetches real public read receipts via `BareChatBackend().getReceipts` and renders "sender · timestamp"; investigated this pass — `BareChatBackend.injectTestBackend` (barechat_backend.dart:75-84, a `@visibleForTesting` seam no test in the suite used yet) does let a mock `MatrixBackend.getReceipts` answer be driven through the real sheet, and the long-press → "Message Info" → sheet path is reachable via the same semantics-longPress technique this file already uses for the failed-send menu — but the sheet reproducibly threw a `RenderFlex overflowed` layout error as soon as it opened, regardless of surface size, unrelated to the receipt content asserted. See ESCALATE. REQ-CHAT-013's e2e test still verifies the real rendering live against a real Synapse session. |
| C3 | Read-receipt badge updates live without manual refresh | NONE | NONE | `_MessageInfoSheet` polls every 4s (message_bubble.dart:5575 `Timer.periodic(const Duration(seconds: 4), ...)`); same blocker as C2 — REQ-CHAT-013 e2e confirmed live receipt appearance |
| C4 | Cross-device: recipient reads; sender sees receipt update within seconds | DEVICE-DONE | DEVICE-DONE | Tested live in REQ-CHAT-013's e2e session (tool/e2e_server_check.dart:2119-2131): bob marks mention read, alice sees real m.read receipt; Synapse server behaviour, not unit-testable |

## Test quality

| test | check | action |
|------|-------|--------|
| REQ-CHAT-013 e2e (live Synapse) | real 2-user receipt exchange | pre-existing: covers C2/C3/C4 from live server |
| _MessageInfoSheet widget (message_bubble.dart) | receipt list renders with timestamps | covered by REQ-CHAT-013; no separate unit test needed for receipt rendering |

## Duplicates

| a | b | identical in | action |
|---|---|--------------|--------|
| REQ-CHAT-007 C1-C4 | REQ-CHAT-013 | delivery status + receipt display: identical verify text, same code paths (message_bubble.dart _MessageInfoSheet) | REQ-CHAT-013 is the primary test owner; REQ-CHAT-007 shares coverage |

## ESCALATE

- **Production code looks broken, tentatively.** Opening the "Message Info" bottom sheet (`_MessageInfoSheet`, message_bubble.dart:5557) in a widget test with `MediaQuery`/surface sizes from ~600 to ~2400px tall reproducibly threw `RenderFlex overflowed by 415 pixels on the bottom` immediately on open, with only one mocked receipt row present. This may be a real layout bug (the sheet's `Column` isn't wrapped in a scroll view, unlike most other bottom sheets in this codebase) or may be an artifact specific to how `showModalBottomSheet(isScrollControlled: true)` composes with the test harness's `DraggableScrollableSheet` ancestor — not confirmed against a real device/emulator this pass, so recorded as a finding, not a fix. Not touched, per this task's scope.

## Notes
REQ-CHAT-007 and REQ-CHAT-013 describe the same feature (delivery/read-receipt display) with nearly identical verify text. REQ-CHAT-013's e2e session already verified this live against a real Synapse homeserver.

This pass added real coverage for C1 (the per-message send-status icon: `test/barechat/message_bubble_test.dart`, group `REQ-CHAT-007: outgoing message send-status icon`) since that one clause doesn't need a live backend — `event.status` is a plain field the bubble renders directly. C2/C3 were re-investigated with an eye specifically toward whether `BareChatBackend.injectTestBackend` (a real, previously-unused test seam) made them cheap now; it gets a widget test to the sheet, but the sheet itself doesn't render cleanly in the test harness (see ESCALATE), so forcing it through was not honest here. Left `NONE`.

Correction (acceptance review, earlier pass): the clause statuses were downgraded then because their cited evidence was production source lines, not a test. Reading the implementation is how a requirement gets its audit verdict; it is not test coverage, and recording it as `TEST` reproduces inside these reports exactly the conflation the reconciliation exists to remove.

SUMMARY: REQ-CHAT-007 clauses=4 test=1 test-weak=0 e2e-tool=0 device-done=1 device-todo=0 none=2 unknown=0 annotated=1 fixed=1 added=1 deleted=0 dupes=1 escalations=1
