<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-PLAT-007 — reconciliation

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests (pre-existing `covers:` annotations confirmed here)

## Clauses

| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | (see evidence) | TEST | TEST | test/barechat/app_lock_screen_test.dart:130 test "REQ-PLAT-007: keyring-corruption fault handling" — expect(tester.takeException(), isNull);; expect(unlocked, isFalse); |
| C2 | (see evidence) | TEST | TEST | test/barechat/app_lock_screen_test.dart:264 test "ForgotPinScreen._reauthenticate error-branching (REQ-PLAT-007)" — expect(error, 'Incorrect password. Try again.');; expect(error, isNot('Incorrect password. Try again.')); |

Full verify text (for reference): On Wayland without GNOME Shell (e.g. Sway): verify libhandy-dependent UI loads without an assertion-failure crash. On an OpenRC-based distro (no systemd): verify the app launches to the login screen. On a system without NetworkManager: verify the app still detects network state and can sync. After a session: verify the GNOME keyring database is not corrupted (other apps can still read/write their own keyring entries).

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
pass. This report confirms each one programmatically: for every `covers: REQ-PLAT-007` line found,
the nearest following test/group declaration was located and scanned for real `expect(`/`check(`
calls, quoted above rather than assumed. Where no assertion was found nearby the status is
`TEST-WEAK` or `UNKNOWN` rather than `TEST` — an existing annotation is not itself proof.

SUMMARY: REQ-PLAT-007 clauses=2 test=2 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=2 fixed=0 added=0 deleted=0 dupes=0 escalations=0
