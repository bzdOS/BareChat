<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-CHAT-024 — reconciliation

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests (pre-existing `covers:` annotations confirmed here)

## Clauses

| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | (see evidence) | TEST | TEST | test/barechat/chat_timeline_features_test.dart:307 test "REQ-CHAT-024: canRetrySend" — expect(canRetrySend(msg('1', msgType: 'm.text')), isTrue);; expect( |

Full verify text (for reference): Turn off network, send a voice or text message, verify it appears in the local timeline. Turn network back on and confirm it sends. Copy a message from another room and paste/send; verify it appears without extra confirmations.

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
pass. This report confirms each one programmatically: for every `covers: REQ-CHAT-024` line found,
the nearest following test/group declaration was located and scanned for real `expect(`/`check(`
calls, quoted above rather than assumed. Where no assertion was found nearby the status is
`TEST-WEAK` or `UNKNOWN` rather than `TEST` — an existing annotation is not itself proof.

Data-loss/security audit (2026-08-27), scenario D2: live-verified against the mrgd project's
real Synapse at http://127.0.0.1:8449 that C1's unit-test coverage (`canRetrySend`, optimistic
local echo) is real but proves only the first third of this requirement's own verify text
("appears in the local timeline"). The other two elements — "turn network back on and confirm
it sends", and (implicitly) surviving a restart while pending — were never exercised against a
real server and are broken: three offline-queued messages never delivered after connectivity
returned (SAME running process, no kill), and vanished entirely from the local timeline after
either a mere navigate-away/back or a clean process restart. Split out to REQ-CHAT-064
(new, VERDICT=missing) rather than downgrading this ID's own verdict to partial, per this
project's "no partial as resting state" rule. REQ-CHAT-065 (new, VERDICT=missing, scenario D1)
covers the distinct case of a kill while a send is still in flight against a reachable network.
Neither new ID adds a `covers:` annotation (no test was added — verification-only pass,
live/device evidence instead), so ANNOTATED below is unchanged from this ID's own pre-existing
count.

SUMMARY: REQ-CHAT-024 clauses=1 test=1 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=0 fixed=0 added=0 deleted=0 dupes=0 escalations=0
