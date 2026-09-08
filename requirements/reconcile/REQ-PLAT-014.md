<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-PLAT-014 — reconciliation

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests (pre-existing `covers:` annotations confirmed here)

## Clauses

| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | (see evidence) | TEST | TEST | test/barechat/contact_export_test.dart:9 test "REQ-PLAT-014: buildVCard" — expect(vcard, startsWith('BEGIN:VCARD\r\nVERSION:3.0\r\n'));; expect(vcard, contains('FN:Alice\r\n')); |
| C2 | (see evidence) | TEST | TEST | test/barechat/contact_export_test.dart:51 test "REQ-PLAT-014: contactFileBaseName" — expect(; expect(contactFileBaseName(userId: '@bob:example.org'), '_bob_example.org'); |

Full verify text (for reference): Open the app on desktop (Linux/macOS); navigate to contacts; attempt to add a new contact; verify contact is created and saved. Open a user's profile; use a "Save to Contacts" or equivalent action; verify the contact appears in the OS address book application (e.g. GNOME Contacts, macOS Contacts) with the expected name and Matrix ID.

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
pass. This report confirms each one programmatically: for every `covers: REQ-PLAT-014` line found,
the nearest following test/group declaration was located and scanned for real `expect(`/`check(`
calls, quoted above rather than assumed. Where no assertion was found nearby the status is
`TEST-WEAK` or `UNKNOWN` rather than `TEST` — an existing annotation is not itself proof.

SUMMARY: REQ-PLAT-014 clauses=2 test=2 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=2 fixed=0 added=0 deleted=0 dupes=0 escalations=0
