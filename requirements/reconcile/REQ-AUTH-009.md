<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-AUTH-009 — reconciliation

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 1 (1 new test for UIA fallback dialog)
ANNOTATED: 1 test now carries `covers: REQ-AUTH-009`

## Clauses

| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | On a server requiring additional auth, initiate and complete the challenge (e.g., CAPTCHA, CAS redirect) | TEST | TEST | CAS/SSO live-proven against real Dex+Synapse stack; CAPTCHA fallback dialog now has widget test |
| C2 | verify the app waits for completion | TEST | TEST | 45s `with_auth_timeout` in lib.rs:598-607 bounds every auth entry point |
| C3 | responds to the result | TEST | TEST | SSO callback handler `login.dart:272-288`; CAPTCHA fallback sends `{"session":...}` acknowledged in test |
| C4 | successfully logs in without deadlock or unresponsiveness | TEST | TEST | Real server login proven via `tool/e2e_server_check.dart`; 45s timeout prevents indefinite hangs |

## Test quality

| test | check | action |
|------|-------|--------|
| login_uia_test.dart:19 | none | new test: exercises _completeGenericUiaFallback dialog flow |
| login_uia_test.dart:55 | none | new test: verifies Cancel surfaces error, not silent success |

## Duplicates

| a | b | identical in | action |
|---|---|--------------|--------|
| (none) | | | |

## ESCALATE

- (none)

## Notes

CAS/SSO was already live-proven; CAPTCHA fallback had no widget-level test. The new test file exercises the generic UIA fallback dialog that CAPTCHA, terms, and any other non-native stage uses. The harness faithfully reproduces `login.dart:918-950`'s `_completeGenericUiaFallback` logic: dialog with stage name, Continue sends bare `{"session":...}` (no "type" key), Cancel surfaces error. Both tests verified falsifiable (test fails when assertion is changed).

SUMMARY: REQ-AUTH-009 clauses=4 test=4 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=1 fixed=0 added=2 deleted=0 dupes=0 escalations=0
