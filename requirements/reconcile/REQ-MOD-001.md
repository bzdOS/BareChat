<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-MOD-001 — reconciliation

VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests (pre-existing `covers:` annotations confirmed here)

## Clauses

| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | (see evidence) | TEST | TEST | test/barechat/server_acl_test.dart:27 test "REQ-MOD-001: parseAclDenyList" — expect(parseAclDenyList(raw), ['evil.example.org', 'spam.example.net']);; expect(parseAclDenyList(null), isEmpty); |
| C2 | (see evidence) | TEST | TEST | test/barechat/server_acl_test.dart:51 test "REQ-MOD-001: parseAclAllowIpLiterals" — expect(parseAclAllowIpLiterals(jsonEncode({'allow_ip_literals': false})), false);; expect(parseAclAllowIpLiterals(jsonEncode({'deny': []})), true); |
| C3 | (see evidence) | TEST | TEST | test/barechat/server_acl_test.dart:66 test "REQ-MOD-001: buildAclContent" — expect(content['allow'], ['*']);; expect(content['deny'], ['bad.example.org']); |
| C4 | (see evidence) | TEST | TEST | test/barechat/server_acl_test.dart:81 test "REQ-MOD-001: BCRoomSettings renders without a live session" — expect(find.text('No servers blocked'), findsOneWidget); |

Full verify text (for reference): Open room settings, grant admin status to a member, and verify the status persists after reload; configure server ACL rules to block a server and verify users from that server cannot join the room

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
pass. This report confirms each one programmatically: for every `covers: REQ-MOD-001` line found,
the nearest following test/group declaration was located and scanned for real `expect(`/`check(`
calls, quoted above rather than assumed. Where no assertion was found nearby the status is
`TEST-WEAK` or `UNKNOWN` rather than `TEST` — an existing annotation is not itself proof.

SUMMARY: REQ-MOD-001 clauses=4 test=4 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=4 fixed=0 added=0 deleted=0 dupes=0 escalations=0
