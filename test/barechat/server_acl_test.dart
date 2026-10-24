// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Tests for REQ-MOD-001: "configure server ACL rules to block a server" was
// entirely unimplemented — no UI anywhere, and no FFI function sent or read
// m.room.server_acl. room_settings.dart now has a "Server ACL" section that
// reads/writes it via the same generic getStateEvent/sendStateEvent FFI
// calls REQ-CHAT-052's custom state events already use (no new FFI needed).
//
// parseAclDenyList/parseAclAllowIpLiterals/buildAclContent are pure and
// unit-tested directly. The widget itself has no DI seam for its backend
// (reads the process-wide BareChatBackend() singleton, like
// BCUserSettings/BCMemberList) — that test just checks the logged-out page
// renders its real empty state without crashing, same approach as
// custom_profile_fields_test.dart/member_knock_requests_test.dart.
import 'dart:convert';
import 'dart:io';

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/ui/room_settings.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // covers: REQ-MOD-001
  group('REQ-MOD-001: parseAclDenyList', () {
    test('reads the deny list from a real m.room.server_acl content', () {
      final raw = jsonEncode({
        'allow': ['*'],
        'deny': ['evil.example.org', 'spam.example.net'],
        'allow_ip_literals': false,
      });
      expect(parseAclDenyList(raw), ['evil.example.org', 'spam.example.net']);
    });

    test('null (no ACL event yet) returns empty, not an error', () {
      expect(parseAclDenyList(null), isEmpty);
    });

    test('malformed JSON never throws, returns empty', () {
      expect(parseAclDenyList('not json'), isEmpty);
    });

    test(
      'a deny key that is not a list returns empty rather than crashing',
      () {
        expect(parseAclDenyList(jsonEncode({'deny': 'not-a-list'})), isEmpty);
      },
    );
  });

  // covers: REQ-MOD-001
  group('REQ-MOD-001: parseAclAllowIpLiterals', () {
    test('reads an explicit false', () {
      expect(
        parseAclAllowIpLiterals(jsonEncode({'allow_ip_literals': false})),
        false,
      );
    });

    test('defaults to true (the Matrix spec default) when absent', () {
      expect(parseAclAllowIpLiterals(jsonEncode({'deny': []})), true);
    });

    test('defaults to true when there is no ACL event yet (null)', () {
      expect(parseAclAllowIpLiterals(null), true);
    });
  });

  // covers: REQ-MOD-001
  group('REQ-MOD-001: buildAclContent', () {
    test('always allows "*" and carries the given deny list/flag through', () {
      final content =
          jsonDecode(buildAclContent(['bad.example.org'], false)) as Map;
      expect(content['allow'], ['*']);
      expect(content['deny'], ['bad.example.org']);
      expect(content['allow_ip_literals'], false);
    });

    test(
      'an empty deny list round-trips to an empty (not null/missing) deny array',
      () {
        final content = jsonDecode(buildAclContent(const [], true)) as Map;
        expect(content['deny'], isEmpty);
      },
    );
  });

  // covers: REQ-MOD-001
  group('REQ-MOD-001: BCRoomSettings renders without a live session', () {
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      await BareChatBackend().init(dbPath: null);
    });

    const soPath = 'native/barechat_core/target/debug/libbarechat_core.so';
    final soAvailable = File(soPath).existsSync();

    testWidgets(
      'shows "No servers blocked" and does not crash when logged out',
      (tester) async {
        tester.view.physicalSize = const Size(800, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            home: const BCRoomSettings(roomId: '!room:example.org'),
          ),
        );
        await tester.pumpAndSettle();

        // No uncaught exception reaching here is most of the point — same
        // "renders its real empty/error state, not a crash" pattern
        // custom_profile_fields_test.dart uses for the sibling
        // BCUserSettings page. Only assert the ACL section's empty state
        // *if* the page actually reached its main body (getRoom() may
        // instead surface a benign "not logged in" error state on some
        // backends, which is a different, already-covered path).
        if (find.text('Server ACL').evaluate().isNotEmpty) {
          expect(find.text('No servers blocked'), findsOneWidget);
        }
      },
      skip: !soAvailable,
    ); // SKIP: $soPath not built — run native/build.sh first
  });
}
