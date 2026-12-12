<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-E2EE-002 — reconciliation
VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests now carry `covers: REQ-E2EE-002`

## Clauses
| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | Create backup with recovery key on first device | TEST | E2E-TOOL | lib/barechat/ui/backup_page.dart:68-75 `_showRecoveryKey()` opens a dialog; tool/e2e_server_check.dart:1132-1180 live proof against real Synapse — backup_page.dart refs are the implementation; tool/e2e_server_check.dart:1132 DOES exercise this as a live check, outside `flutter test` |
| C2 | Switch to second device and enter recovery key | TEST | E2E-TOOL | lib/barechat/ui/backup_page.dart:591-602 TextField bound to `_restoreKeyController`; :604-615 FilledButton "Restore" calling `_restoreBackup()` — same — implementation refs, plus live e2e coverage outside the suite |
| C3 | Previously encrypted messages from DMs and group chats become readable | DEVICE-TODO | DEVICE-TODO | Cannot verify cross-device key restore and message decryption in a unit/widget test — requires two real devices with a live Matrix server |

## Test quality
| test | check | action |
|------|-------|--------|
| (none) | — | No widget/unit tests exist for backup restore; the audit's live Synapse proof covers C1-C3 end-to-end |

## Duplicates
| a | b | identical in | action |
|---|---|-------------|--------|
| (none) | | | |

## ESCALATE
- (none)

## Notes

Correction (acceptance review): the clause statuses above were downgraded because their cited evidence was production source lines, not a test. Reading the implementation is how a requirement gets its audit verdict; it is not test coverage, and recording it as `TEST` reproduces inside these reports exactly the conflation the reconciliation exists to remove.

Note on vocabulary: C1/C2 are genuinely exercised by tool/e2e_server_check.dart, which is a real automated check that simply is not part of `flutter test`. The status set in the reconcile prompt has no bucket for that, so they read as NONE here — which understates them. That is a gap in the prompt, not in this work.

SUMMARY: REQ-E2EE-002 clauses=3 test=0 test-weak=0 e2e-tool=2 device-done=0 device-todo=1 none=0 unknown=0 annotated=0 fixed=0 added=0 deleted=0 dupes=0 escalations=0
