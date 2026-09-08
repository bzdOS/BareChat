// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Tests for REQ-SMALL-002: a room moderator/creator previously had no way
// to see or act on other users' knock ("Request to join") requests — the
// requirement's own verify step ("the knock appears in the room's join
// requests list visible to the room creator") had no such list anywhere.
// member_list.dart now surfaces a "Join requests" section with
// Approve/Reject actions (Approve = invite, Reject = kick — the Matrix
// spec's own async-knocking proposal for both, no new FFI needed).
//
// pendingKnocks() is pure and unit-tested directly (no live backend
// needed). The widget itself has no DI seam for its backend (reads the
// process-wide BareChatBackend() singleton directly, like
// custom_profile_fields_test.dart's BCUserSettings) — that test just checks
// the logged-out page renders without crashing, the same approach as
// custom_profile_fields_test.dart.
import 'dart:io';

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/member_list.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // covers: REQ-SMALL-002
  group('REQ-SMALL-002: pendingKnocks', () {
    test('returns only members whose membership is "knock"', () {
      final members = [
        BCUser('@alice:example.org', membership: 'join'),
        BCUser('@knocker:example.org', membership: 'knock'),
        BCUser('@invited:example.org', membership: 'invite'),
        BCUser('@banned:example.org', membership: 'ban'),
      ];
      expect(
        pendingKnocks(members).map((m) => m.userId),
        ['@knocker:example.org'],
      );
    });

    test('empty member list returns empty', () {
      expect(pendingKnocks(const []), isEmpty);
    });

    test('no knockers among members returns empty (the common case)', () {
      final members = [
        BCUser('@alice:example.org', membership: 'join'),
        BCUser('@bob:example.org', membership: 'join'),
      ];
      expect(pendingKnocks(members), isEmpty);
    });

    test('multiple simultaneous knockers are all included', () {
      final members = [
        BCUser('@a:example.org', membership: 'knock'),
        BCUser('@b:example.org', membership: 'join'),
        BCUser('@c:example.org', membership: 'knock'),
      ];
      expect(
        pendingKnocks(members).map((m) => m.userId),
        ['@a:example.org', '@c:example.org'],
      );
    });
  });

  // covers: REQ-SMALL-002
  group('REQ-SMALL-002: BCMemberList renders without a live session', () {
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      await BareChatBackend().init(dbPath: null);
    });

    const soPath = 'native/barechat_core/target/debug/libbarechat_core.so';
    final soAvailable = File(soPath).existsSync();

    testWidgets(
      'no join-requests section, and no crash, when logged out (no members)',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            home: const BCMemberList(roomId: '!room:example.org'),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.textContaining('Join requests'), findsNothing);
        // No uncaught exception reaching here is itself most of the point —
        // this is the same "renders its real empty/error state, not a
        // crash" pattern custom_profile_fields_test.dart uses for the
        // sibling BCUserSettings page.
      },
      skip: !soAvailable,
    ); // SKIP: $soPath not built — run native/build.sh first
  });
}
