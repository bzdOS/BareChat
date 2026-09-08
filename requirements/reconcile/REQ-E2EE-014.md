<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-E2EE-014 — reconciliation

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests (pre-existing `covers:` annotations confirmed here)

## Clauses

| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | (see evidence) | TEST | TEST | test/barechat/store_key_service_test.dart:31 test "StoreKeyService" — expect(base64.decode(key), hasLength(kStoreKeyBytes));; expect(second, first); |
| C1 | (see evidence) | TEST | TEST | native/barechat_core/src/lib.rs:5996 test "session_at_rest_hides_the_access_token_on_disk" — assert!(!text.contains("tok_needle_12345"), "token leaked into the encrypted file");; assert!(!text.contains("@alice:example.org"), "user id leaked into the encrypted file"); |
| C3 | (see evidence) | TEST | TEST | native/barechat_core/src/lib.rs:6008 test "session_at_rest_fails_closed_on_the_wrong_key" — assert!(decrypt_session_at_rest(&text, &test_key(4)).is_none()); |
| C4 | (see evidence) | TEST | TEST | native/barechat_core/src/lib.rs:6054 test "a_plaintext_session_from_an_older_build_still_loads_with_a_key" — assert_eq!(loaded.session.tokens.access_token, "tok_legacy"); |

Full verify text (for reference): Log in, then read the `session.json` file in the app's storage directory directly: verify it contains no access token, no refresh token and no user ID in readable form, only a format tag and base64 ciphertext. Restart the app and verify the session is restored without asking for credentials again. Replace the key in the platform secure storage with a different one, restart, and verify the session is refused rather than restored from garbage. Take a `session.json` written by a build that predates at-rest encryption and verify it still loads, and that the next save rewrites it encrypted.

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
pass. This report confirms each one programmatically: for every `covers: REQ-E2EE-014` line found,
the nearest following test/group declaration was located and scanned for real `expect(`/`check(`
calls, quoted above rather than assumed. Where no assertion was found nearby the status is
`TEST-WEAK` or `UNKNOWN` rather than `TEST` — an existing annotation is not itself proof.

SUMMARY: REQ-E2EE-014 clauses=4 test=4 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=4 fixed=0 added=0 deleted=0 dupes=0 escalations=0
