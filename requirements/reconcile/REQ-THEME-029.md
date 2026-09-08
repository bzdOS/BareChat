<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-THEME-029 — reconciliation
VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 1 test now carries `covers: REQ-THEME-029`
## Clauses
| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | Navigate to story/carousel with text; scroll; verify scroll position indicator visible | NONE | TEST | test/barechat/story_viewer_test.dart:107-152 `segment fill tracks scroll position: passed items fill fully, future items stay empty` — asserts `widthFactors()[0] > 0.0`, `[1] == 0.0`, `[2] == 0.0` at item 0, then after a tap-advance `[0] == 1.0`, `[1] > 0.0`, `[2] == 0.0` |
## Test quality
| test | check | action |
|------|-------|--------|
| story_viewer_test.dart:107 (new) | reads `FractionallySizedBox.widthFactor` on each progress segment before and after advancing | added; falsifiability checked — forcing `value = 0.0` in `_progressSegments()` made the test fail with `Expected: a value greater than <0.0>`, reverted after confirming |
## Duplicates
None
## ESCALATE
None
## Notes
Previous pass correctly downgraded this from TEST to NONE because the cited
"evidence" was production source lines (story_viewer.dart:435-441, 484-510),
not a test. This pass added a real widget test that reads the segments'
`FractionallySizedBox.widthFactor` values — which is exactly the fill state
the requirement's "scroll position indicator/visualization is visible"
promises — both before and after a tap-driven advance, so it observes the
indicator actually moving with position, not just existing.

grep confirming the old NONE before this pass: `grep -n "widthFactor" test/barechat/story_viewer_test.dart` -> no hits.

SUMMARY: REQ-THEME-029 clauses=1 test=1 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=1 fixed=0 added=1 deleted=0 dupes=0 escalations=0
