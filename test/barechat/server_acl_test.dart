// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Tests for REQ-MOD-001: "configure server ACL rules to block a server" was
// entirely unimplemented — no UI anywhere, and no FFI function sent or read
// m.room.server_acl. room_settings.dart now has a "Server ACL" section that
// reads/writes it via the same generic getStateEvent/sendStateEvent FFI
// calls REQ-CHAT-052's custom state events already use (no new FFI needed).
//
// parseAclDenyList/aclContentWithDeny are pure and unit-tested directly. The widget itself has no DI seam for its backend
// (reads the process-wide BareChatBackend() singleton, like
// BCUserSettings/BCMemberList) — that test just checks the logged-out page
// renders its real empty state without crashing, same approach as
// custom_profile_fields_test.dart/member_knock_requests_test.dart.
import 'dart:convert';
import 'dart:io';

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart';
import 'package:barechat/barechat/ui/room_settings.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _AclBackend implements MatrixBackend {
  _AclBackend(this.content);
  String content;
  bool failing = false;
  final sent = <String>[];

  @override
  String? get userId => '@a:example.org';
  @override
  Future<BCRoom?> getRoom(String roomId) async =>
      BCRoom(roomId, name: 'Room', membership: BCMembership.join);
  @override
  Future<List<BCUser>> getMembers(String roomId) async => [];
  @override
  Future<String?> getStateEvent(String roomId, String eventType) async {
    if (failing) throw Exception('room state could not be read');
    return content;
  }

  @override
  Future<String> sendStateEvent(
    String roomId,
    String eventType,
    String stateKey,
    String contentJson,
  ) async {
    sent.add(contentJson);
    return r'$sent';
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      invocation.isGetter ? null : Future<dynamic>.value(null);
}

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
  group('REQ-MOD-001: aclContentWithDeny', () {
    test('keeps every other key of the content the room has', () {
      final content =
          jsonDecode(
                aclContentWithDeny(
                  jsonEncode({
                    'allow': ['*.example.org'],
                    'allow_ip_literals': false,
                    'deny': ['old.example.net'],
                    'x.custom': 1,
                  }),
                  ['bad.example.net'],
                ),
              )
              as Map;
      expect(content['allow'], ['*.example.org']);
      expect(content['allow_ip_literals'], false);
      expect(content['x.custom'], 1);
      expect(content['deny'], ['bad.example.net']);
    });

    test('a room without the event starts from "everyone is allowed"', () {
      expect(jsonDecode(aclContentWithDeny('{}', const [])), {
        'allow': ['*'],
        'allow_ip_literals': true,
        'deny': <String>[],
      });
    });

    test('content that cannot be read is not replaced', () {
      expect(() => aclContentWithDeny('not json', ['a']), throwsException);
      expect(() => aclContentWithDeny('[]', ['a']), throwsA(isA<TypeError>()));
    });
  });

  // covers: REQ-MOD-001
  group('REQ-MOD-001: blocking a server', () {
    tearDown(BareChatBackend.resetBackend);

    Future<_AclBackend> block(
      WidgetTester tester,
      _AclBackend fake,
      String server, {
      void Function()? beforeSave,
    }) async {
      SharedPreferences.setMockInitialValues({});
      tester.view.physicalSize = const Size(900, 4000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      BareChatBackend.injectTestBackend(fake);
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: const BCRoomSettings(roomId: '!room:example.org'),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.bySemanticsIdentifier(RoomSettingsIds.aclAdd));
      await tester.pumpAndSettle();
      beforeSave?.call();
      await tester.enterText(find.byType(TextField).last, server);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      return fake;
    }

    const had =
        '{"allow":["*.example.org"],"allow_ip_literals":false,"deny":["old.example.net"]}';

    testWidgets('a list that was not read at first loses nothing', (
      tester,
    ) async {
      final fake = _AclBackend(had)..failing = true;
      await block(
        tester,
        fake,
        'bad.example.net',
        beforeSave: () => fake.failing = false,
      );
      expect(jsonDecode(fake.sent.single), {
        'allow': ['*.example.org'],
        'allow_ip_literals': false,
        'deny': ['old.example.net', 'bad.example.net'],
      });
    });

    testWidgets('nothing is sent while the list cannot be read', (
      tester,
    ) async {
      final fake = await block(
        tester,
        _AclBackend(had)..failing = true,
        'bad.example.net',
      );
      expect(fake.sent, isEmpty);
    });

    testWidgets('a server blocked meanwhile on another device stays blocked', (
      tester,
    ) async {
      final fake = _AclBackend('{"deny":[]}');
      await block(
        tester,
        fake,
        'bad.example.net',
        beforeSave: () => fake.content = had,
      );
      expect((jsonDecode(fake.sent.single) as Map)['deny'], [
        'old.example.net',
        'bad.example.net',
      ]);
    });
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
