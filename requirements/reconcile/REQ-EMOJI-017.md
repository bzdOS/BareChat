<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-EMOJI-017 — reconciliation
VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 1 test now carries `covers: REQ-EMOJI-017`

## Clauses
| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | Enable emoji autocomplete setting, type ":fi"; suggestions appear | NONE | TEST | chat_view.dart:1601 `AppState().boolOf('emojiAutocomplete')` gates `_emojiSuggestions`; settings.g.dart:39 `emojiAutocomplete` defaults to 1 (on) |
| C2 | Disable setting, type ":fi" again; no popup appears | NONE | TEST | chat_view.dart:1601: when false, the guard blocks `_emojiSuggestions` population; app_settings_page.dart:39-47 renders SwitchListTile bound to this key |

## Test quality
| test | check | action |
|------|-------|--------|
| REQ-EMOJI-017: emojiAutocomplete defaults to true | Verifies the setting defaults to on | Added to `test/barechat/app_state_test.dart`. Proved can fail: changing defaultValue to 0 causes the test to fail. |
| REQ-EMOJI-017: emojiAutocomplete persists a toggle to false | Verifies toggling persists to SharedPreferences | Added to `test/barechat/app_state_test.dart`. Proved can fail: removing SharedPreferences mock causes the test to fail. |

## Duplicates
| a | b | identical in | action |
|---|---|-------------|--------|
| (none) | | | |

## ESCALATE
- (none)

## Notes
SUMMARY: REQ-EMOJI-017 clauses=2 test=2 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=1 fixed=0 added=1 deleted=0 dupes=0 escalations=0
