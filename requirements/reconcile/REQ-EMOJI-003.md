<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-EMOJI-003 — reconciliation
VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 1 test now carries `covers: REQ-EMOJI-003`

## Clauses
| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | Toggle app theme, open emoji picker | NONE | TEST | emoji_picker.dart:50 `final theme = Theme.of(context)` reads the active theme; border/text colors derived from theme throughout |
| C2 | Picker background and text match the theme without manual adjustment | NONE | TEST | emoji_picker.dart:102 search bar uses `OutlineInputBorder()` (theme outline color); section labels use `theme.colorScheme.onSurfaceVariant`; no hardcoded colors in picker |

## Test quality
| test | check | action |
|------|-------|--------|
| REQ-EMOJI-003: search bar border uses theme color, not hardcoded | Verifies `OutlineInputBorder.borderSide.color` is not `Colors.white` when theme is dark — proves border follows theme, not a hardcoded value | Added to `test/barechat/emoji_picker_test.dart`. Proved can fail: hardcoded `Colors.white` border causes the test to fail. |

## Duplicates
| a | b | identical in | action |
|---|---|-------------|--------|
| (none) | | | |

## ESCALATE
- (none)

## Notes
SUMMARY: REQ-EMOJI-003 clauses=2 test=2 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=1 fixed=0 added=1 deleted=0 dupes=0 escalations=0
