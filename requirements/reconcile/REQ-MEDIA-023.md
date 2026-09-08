<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-MEDIA-023 — reconciliation
VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 1 new test file carries `covers: REQ-MEDIA-023`

## Clauses
| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | Double quotes in filename sanitized | NONE | TEST | media_023_filename_sanitize_test.dart: saveLocalFileToDisk with 'my"file.txt' |

## Test quality
| test | check | action |
|------|-------|--------|
| media_023_filename_sanitize_test.dart 'double quotes replaced' | basename has no '"' and has '_' | new test, covers: REQ-MEDIA-023 C1 |
| media_023_filename_sanitize_test.dart 'other illegal chars sanitized' | basename matches ^[A-Za-z0-9._-]+$ | new test, covers: REQ-MEDIA-023 |
| media_023_filename_sanitize_test.dart 'trailing dots stripped' | basename doesn't end with '.' | new test, covers: REQ-MEDIA-023 |
| media_023_filename_sanitize_test.dart 'clean name passes through' | basename == 'report.pdf' | new test, covers: REQ-MEDIA-023 |

## Duplicates
None — image_download_test.dart tests uniqueFileFor (collision avoidance) but not character sanitization.

## ESCALATE
None.

## Notes
`_sanitizeFilename` is private; tested through the public `saveLocalFileToDisk` entry point with `suggestedName` parameter. The regex `[^A-Za-z0-9._-]` replaces all non-alphanumeric characters (including double quotes) with `_`, and trailing dots are stripped. Breaking the regex (e.g., removing `"` from the character class) causes the double-quote test to fail.

SUMMARY: REQ-MEDIA-023 clauses=1 test=1 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=2 fixed=0 added=4 deleted=0 dupes=0 escalations=0
