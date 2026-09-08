<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-AUTH-010 — reconciliation

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests (no test exists; both clauses are DEVICE)

## Clauses

| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | On iOS, enter homeserver address and verify the Next button is not hidden by the keyboard | DEVICE-TODO | DEVICE-TODO | Implementation: `login.dart:1089-1091` wraps form in SafeArea + SingleChildScrollView; cannot verify keyboard behavior in widget test |
| C2 | verify password autofill works | DEVICE-TODO | DEVICE-TODO | Implementation: `login.dart:1510` sets `autofillHints: [AutofillHints.username]`, `login.dart:1550` sets `autofillHints: [AutofillHints.password]`; autofill is a system-level feature requiring real device |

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

Both clauses are `[DEVICE]` — they require observing iOS keyboard behavior and password autofill on real hardware. The implementation is present: SafeArea + SingleChildScrollView prevents keyboard from hiding the Next button (FC #1478), and autofillHints are set on username/password fields (FC #128). A real device test on iOS would need to:
1. Open the login screen, tap the username field, verify the keyboard appears and the Next button remains visible/tappable
2. Enter credentials, tap the password field, verify iOS offers to autofill from Keychain

SUMMARY: REQ-AUTH-010 clauses=2 test=0 test-weak=0 e2e-tool=0 device-done=0 device-todo=2 none=0 unknown=0 annotated=0 fixed=0 added=0 deleted=0 dupes=0 escalations=0
