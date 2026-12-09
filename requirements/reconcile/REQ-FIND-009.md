<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-FIND-009 — reconciliation

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests (pre-existing `covers:` annotations confirmed here)

## Clauses

| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | (see evidence) | TEST | TEST | native/barechat_core/src/tests_chat_list_feed.rs tests archived_filter_shows_exactly_the_effectively_archived_rooms, other_filters_exclude_effectively_archived_rooms, auto_archive_off_archives_only_the_tagged_room, unknown_activity_time_is_never_auto_archived, a_new_event_brings_an_auto_archived_room_back — assert_eq!(listed(&s), ["!edge1:hs", "!stale:hs", "!tagged:hs"]); |

Full verify text (for reference): In chat list settings, options are available to automatically archive/unread chats or show/hide archived conversations, reducing manual curation.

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
pass. This report confirms each one programmatically: for every `covers: REQ-FIND-009` line found,
the nearest following test/group declaration was located and scanned for real `expect(`/`check(`
calls, quoted above rather than assumed. Where no assertion was found nearby the status is
`TEST-WEAK` or `UNKNOWN` rather than `TEST` — an existing annotation is not itself proof.

SUMMARY: REQ-FIND-009 clauses=1 test=1 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=1 fixed=0 added=0 deleted=0 dupes=0 escalations=0
