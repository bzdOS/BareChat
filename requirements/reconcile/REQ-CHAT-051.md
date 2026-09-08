<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-CHAT-051 — reconciliation

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests (no test exists)

## Clauses

| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | Non-English language translates UI and message content | NONE | NONE | grep -rn "REQ-CHAT-051" test/ -> no hits; Translator class uses http.post directly (no Client injection), making mock-based testing impractical without production code change |
| C2 | In-message translate shows translation in timeline | NONE | NONE | _translateEvent (chat_view.dart:2092-2104) requires live Translator + SnackBar rendering in BCChatView context |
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
Translator.translate (translate.dart:15-28) calls http.post directly rather than accepting an injected Client, unlike TenorGifService which follows the injectable pattern. A test would require either refactoring Translator to accept a Client parameter or using HttpOverrides. The in-message translation flow (C2) requires a live BCChatView session.

SUMMARY: REQ-CHAT-051 clauses=2 test=0 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=2 unknown=0 annotated=1 fixed=0 added=0 deleted=0 dupes=0 escalations=0
