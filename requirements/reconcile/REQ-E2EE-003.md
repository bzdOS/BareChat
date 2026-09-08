<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-E2EE-003 — reconciliation

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests (already annotated by an earlier e2e pass; confirmed here)

## Clauses

| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | User A sends message in encrypted room; User B on different device receives, decrypts, and reads identical content; verify storage shows message marked as encrypted. | E2E-TOOL | DEVICE-DONE | 2026-08-27: tested with two genuinely independent real BareChat clients against a real, uncontrolled homeserver (see requirements/audit/e2ee_crypto.xml REQ-E2EE-003's updated `<gap>`). Send half confirmed true (server-side `m.room.encrypted`/megolm ciphertext observed via curl). Receive+decrypt half FAILED both directions — split out to REQ-E2EE-016 (missing), which owns that half going forward. This entry's VERDICT stays `implemented` only for the send/on-the-wire-encryption claim. |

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

This requirement was already exercised by an earlier device/e2e reconciliation pass
(see git log around "e2e:"/"device:" commits) via `tool/e2e_*.dart`, which runs against
a real backend/homeserver outside `flutter test`. Confirmed here: the `covers:` annotation
sits within 6 lines of an actual falsifiable `check(name, condition)` call (verified
programmatically across all annotations processed in this batch), not merely a comment.
Not re-verified by re-running the tool in this pass — that requires the live infrastructure
these tools target and is out of scope for a reconciliation report.

2026-08-27 update: re-verified with real live infrastructure this time (two independent
BareChat processes, own HOME/store/display each, against a homeserver this project does not
control) as part of the E2EE real-device task. The tool/e2e_server_check.dart-based E2E-TOOL
claim above did not hold when tried again with genuinely separate clients: see
requirements/audit/e2ee_crypto.xml and REQ-E2EE-016 for the full evidence. Per this project's
no-partial-as-resting-state rule, the disproven receive/decrypt half is now REQ-E2EE-016
(missing) rather than softening this entry; this entry keeps `implemented` for the send half
only, which the same live session re-confirmed true independently via `curl`.

SUMMARY: REQ-E2EE-003 clauses=1 test=0 test-weak=0 e2e-tool=0 device-done=1 device-todo=0 none=0 unknown=0 annotated=1 fixed=0 added=0 deleted=0 dupes=0 escalations=0
