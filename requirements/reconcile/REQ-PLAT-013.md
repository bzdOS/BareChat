<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-PLAT-013 — reconciliation

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests (pre-existing `covers:` annotations confirmed here)

## Clauses

| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | (see evidence) | TEST | TEST | test/barechat/main_test.dart:26 test "no arguments: returns null (continue into the normal GUI launch)" — expect(await cliArgsResult(const []), isNull); |
| C2 | (see evidence) | TEST | TEST | test/barechat/main_test.dart:31 test "--version: exit code 0, prints the real (non-hardcoded) app version" — expect(result, isNotNull);; expect(result!.$1, 0); |
| C3 | (see evidence) | TEST | TEST | test/barechat/main_test.dart:39 test "an unrecognized flag: exit code 64 (EX_USAGE), prints usage, does not " — expect(result, isNotNull);; expect(result!.$1, 64); |
| C4 | (see evidence) | TEST | TEST | test/barechat/main_test.dart:48 test "a positional (non-flag) argument is treated the same as an " — expect(result, isNotNull);; expect(result!.$1, 64); |

Full verify text (for reference): From a terminal, run the desktop executable with --version; verify it prints the app's version number to stdout and exits, without opening a window. Run the executable with an unrecognized flag; verify it prints a usage message rather than launching the GUI unchanged.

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
pass. This report confirms each one programmatically: for every `covers: REQ-PLAT-013` line found,
the nearest following test/group declaration was located and scanned for real `expect(`/`check(`
calls, quoted above rather than assumed. Where no assertion was found nearby the status is
`TEST-WEAK` or `UNKNOWN` rather than `TEST` — an existing annotation is not itself proof.

SUMMARY: REQ-PLAT-013 clauses=4 test=4 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=4 fixed=0 added=0 deleted=0 dupes=0 escalations=0
