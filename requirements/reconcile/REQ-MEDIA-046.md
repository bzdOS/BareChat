<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-MEDIA-046 — reconciliation
VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0

## Clauses
| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | Attach/send files on web platform | NONE | NONE | No kIsWeb gating in chat_view.dart attachment code; web-specific behavior not testable in widget tests |

## Test quality
| test | check | action |
|------|-------|--------|
| (none) | (none) | Web platform attachment depends on browser file picker API; not testable in flutter_test |

## Duplicates
None.

## ESCALATE
None.

## Notes
Second-look revisit, re-confirmed with a fresh grep:
`grep -n "kIsWeb" lib/barechat/ui/chat_view.dart lib/barechat/domain/voice_usecase.dart`
still finds `kIsWeb` gating only on video/file post-send actions
(chat_view.dart:861, 882 — opening the sent file locally, unrelated to
attaching) and voice recording (voice_usecase.dart:81, 284), none of it on
the actual image/video/file *attach* code path. That confirms the earlier
finding is unchanged. Genuinely not testable under plain `flutter test`: on
this repo's target `flutter test` always compiles for the Dart VM, and
`kIsWeb` is a compile-time `bool.fromEnvironment` constant that is always
`false` there — there is no way to flip it at runtime inside a test to
actually exercise a web-only branch, and this code path in fact has no
web-specific branch to exercise anyway (that's the point cited in the
requirement's own evidence: the *absence* of a `kIsWeb` gate is what makes
it work on web, which is a negative claim about the running platform, not
something a widget test running on the VM can observe either way).
Left NONE — the attachment code in chat_view.dart has no kIsWeb gating, and
both image_picker and file_picker ship web implementations, so the same code
path runs on web, but testing that requires a real browser test environment
(e.g. integration_test with Chrome, out of scope here), not flutter_test.

SUMMARY: REQ-MEDIA-046 clauses=1 test=0 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=1 unknown=0 annotated=0 fixed=0 added=0 deleted=0 dupes=0 escalations=0
