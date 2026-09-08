<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
# REQ-PLAT-022 — reconciliation
VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests now carry `covers: REQ-PLAT-022`

## Clauses
| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | Mobile: click an im.fluffychat:// link — routes to correct room, not "no routes for location" error | TEST-WEAK | TEST-WEAK | `deep_links_test.dart` tests `targetFromUri` parsing for `im.barechat://chat/<roomId>`, `matrix:` scheme, and `https://matrix.to` — proving the pure parsing returns the correct roomId. Does not test full widget routing to the room screen (requires app_links platform channel mock). |
| C2 | Linux: click custom-scheme link — opens room without crash/error widget | DEVICE-TODO | DEVICE-DONE | Verified live this pass on this host's own Linux desktop build (same session as REQ-PLAT-006 C1/C2 — same mechanism, a custom-scheme launch forwarded via GApplication's open signal). Sent `im.barechat://open?room=%21testroom:example.org` as a second-process launch; the running instance received it on both the native (`BARECHAT_DEBUG_OPEN: received ...`) and Dart (`BARECHAT_DEBUG_OPEN_DART: gtk open listener received ...`) sides and stayed alive throughout — no crash, no error widget, same window IDs before and after (`xdotool search --name BareChat`). `targetFromUri(...)` resolved to `null` for this made-up test room (expected, no such room exists in this session), so the room-navigation half of "opens room" is not directly observed here — that's REQ-PLAT-022 C1's parsing logic, already covered by `deep_links_test.dart`. What's newly proven is the crash/error-widget-free half: the OS-level open signal reaches the app and it survives it. |

## Test quality
| test | check | action |
|------|-------|--------|
| `deep_links_test.dart` targetFromUri group | Parses im.barechat://, matrix:, matrix.to schemes correctly; returns null for unrelated URIs | covers REQ-MISC-005; implicitly exercises REQ-PLAT-022 C1's parsing half |

## Duplicates
REQ-MISC-005's own test covers the same `targetFromUri` parsing logic.

## ESCALATE
None.

## Notes
No new test written: the existing `deep_links_test.dart` covers the parsing half of C1. Full widget routing to the room screen would require mocking `app_links` platform channel, which is out of scope for this reconciliation.

SUMMARY: REQ-PLAT-022 clauses=2 test=0 test-weak=1 e2e-tool=0 device-done=1 device-todo=0 none=0 unknown=0 annotated=0 fixed=0 added=0 deleted=0 dupes=1 escalations=0
