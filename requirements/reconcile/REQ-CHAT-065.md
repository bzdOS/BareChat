<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-CHAT-065 — reconciliation

VERDICT IN AUDIT: missing
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests

## Clauses

| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | Compose a message, press Enter/send, and immediately SIGKILL the app process before the send could plausibly have reached the server; confirm server-side it did not arrive; relaunch and verify the message reappears (pending bubble or restored draft) rather than vanishing with no trace. | (new) | DEVICE-DONE | Live-verified 2026-08-27 against the mrgd project's real Synapse at http://127.0.0.1:8449 (data-loss/security audit, scenario D1). Timed `kill -9` at ~20ms after the Enter keypress (`date +%s.%N` bracketing). `GET /_matrix/client/v3/rooms/{roomId}/messages` confirmed the message never reached the server (empty chunk). On relaunch: room timeline shows 0 msgs, no pending/failed bubble, and the composer field is empty (no restored draft) — total silent loss. This clause is DISPROVEN, not untested. |

## Test quality

| test | check | action |
|------|-------|--------|
| (none) | | this pass is verification-only; no automated regression test added |

## Duplicates

| a | b | identical in | action |
|---|---|--------------|--------|
| (none) | | | |

## ESCALATE

- Real, reproducible, silent data-loss defect — the more severe of the two failure modes this
  requirement's goal text calls out explicitly. See requirements/audit/chat_timeline.xml's
  `preserve_message_on_kill_mid_send_req_audit` entry for the full evidence. Not fixed this pass
  (task was verification-only against a real, not-project-controlled homeserver).

## Notes

Split from REQ-CHAT-024 — see that ID's own reconciliation report. Distinct from REQ-CHAT-064:
this is a kill while the send is still in flight against a REACHABLE network (the HTTP request
itself never completed), not a message queued because the network was already known to be down.

SUMMARY: REQ-CHAT-065 clauses=1 test=0 test-weak=0 e2e-tool=0 device-done=1 device-todo=0 none=0 unknown=0 annotated=0 fixed=0 added=0 deleted=0 dupes=0 escalations=1
