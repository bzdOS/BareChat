// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Four defects found on the Linux release bundle:
//  1. a wrong password (403 M_FORBIDDEN "invalid password") read "Something
//     went wrong. Check the address";
//  2. after a failed sign-in the keyboard focus was gone until Tab;
//  3. opening a room on desktop left the focus outside the message field;
//  4. the invite badge in the chat list said "INVITE" (a verb), not "INVITATION".
import 'dart:convert';
import 'dart:io';

import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/barechat/ui/login.dart';
import 'package:barechat/barechat/ui/utils.dart';
import 'package:barechat/barechat/ui/widgets/chat_list_item.dart';
import 'package:barechat/config/setting_keys.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/l10n/l10n_en.dart';
import 'package:barechat/l10n/l10n_ru.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:record_platform_interface/record_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart' show LoginKeys;

class _NoopRecordPlatform extends RecordPlatform {
  @override
  Future<void> create(String recorderId) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await BareChatBackend().init();
  });

  group('1. bad credentials get a credentials sentence', () {
    test('the server refusals map to the credentials text, in en and ru', () {
      final en = L10nEn();
      final ru = L10nRu();
      for (final raw in [
        'Exception: Login failed: 403 Forbidden: M_FORBIDDEN invalid password',
        'M_FORBIDDEN Invalid username or password',
      ]) {
        expect(loginErrorText(en, Exception(raw)), en.loginErrorBadCredentials);
        expect(loginErrorText(ru, Exception(raw)), ru.loginErrorBadCredentials);
      }
      expect(en.loginErrorBadCredentials.toLowerCase(), contains('password'));
      expect(ru.loginErrorBadCredentials, contains('пароль'));
      expect(
        loginErrorText(en, Exception('M_FORBIDDEN cannot join room')),
        en.loginErrorUnknown,
      );
    });
  });

  group('2. focus returns to the password after a failed sign-in', () {
    testWidgets('password field holds focus once the error shows', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      await AppSettings.init(loadWebConfigFile: false);
      tester.view.physicalSize = const Size(400, 1400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        const MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: BCLogin(),
        ),
      );
      await tester.pumpAndSettle();

      // loopback port 1 has no listener: discovery fails fast, the sign-in
      // ends in the error banner with the fields re-enabled.
      Future<void> fill(String key, String text) async {
        final f = find.byKey(ValueKey(key));
        await tester.scrollUntilVisible(
          f,
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.enterText(f, text);
      }

      await fill('login_homeserver_field', 'http://127.0.0.1:1');
      await fill('login_username_field', 'alice');
      await fill('login_password_field', 'wrong');
      await tester.pump();
      final signIn = find.byIcon(Icons.login);
      await tester.scrollUntilVisible(
        signIn,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(signIn);
      // Real sockets: give the refused connection real time.
      for (var i = 0; i < 40; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 100)),
        );
        await tester.pump(const Duration(milliseconds: 100));
      }
      await tester.pump();

      final pass = tester.widget<TextField>(
        find.byKey(LoginKeys.password),
      );
      expect(pass.enabled, isTrue, reason: 'sign-in finished');
      expect(
        pass.focusNode!.hasFocus,
        isTrue,
        reason: 'the failed sign-in must leave the password field focused',
      );
    });
  });

  group('3. desktop opens a room with the composer focused', () {
    setUp(() => RecordPlatform.instance = _NoopRecordPlatform());

    Future<FocusNode> open(WidgetTester tester) async {
      tester.view.physicalSize = const Size(1200, 3200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: const BCChatView(roomId: '!doesnotexist:localhost'),
        ),
      );
      for (var i = 0; i < 3; i++) {
        await tester.pump(const Duration(milliseconds: 300));
        tester.takeException(); // known pre-existing overflow in this harness
      }
      final composer = find.byWidgetPredicate(
        (w) =>
            w is TextField && w.focusNode?.debugLabel == 'chat_composer_field',
      );
      return tester.widget<TextField>(composer).focusNode!;
    }

    testWidgets('linux: focused', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      try {
        expect((await open(tester)).hasFocus, isTrue);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });

    testWidgets('android: not focused (no keyboard raised unasked)', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      try {
        expect((await open(tester)).hasFocus, isFalse);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });
  });

  group('4. the invite badge is a noun', () {
    Future<void> pump(WidgetTester tester, Locale locale) async {
      await tester.pumpWidget(
        MaterialApp(
          locale: locale,
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: Scaffold(
            body: BCChatListItem(
              room: BCRoom(
                '!i:server.org',
                name: 'Room',
                membership: BCMembership.invite,
              ),
              onTap: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    test('the badge key is the noun, not the verb, in the arb files', () {
      // Read the arb as JSON: the deferred l10n bundles do not load under the
      // test harness. The rendered en case below proves the badge reads this
      // key.
      Map<String, dynamic> arb(String code) =>
          jsonDecode(File('lib/l10n/intl_$code.arb').readAsStringSync())
              as Map<String, dynamic>;
      final ru = arb('ru');
      final en = arb('en');
      expect(ru['chatListInviteBadge'], 'Приглашение');
      expect(ru['chatListInviteBadge'], isNot(ru['invite']));
      expect(en['chatListInviteBadge'], 'Invitation');
      expect(en['chatListInviteBadge'], isNot(en['invite']));
    });

    testWidgets('en', (tester) async {
      await pump(tester, const Locale('en'));
      expect(find.text('INVITE'), findsNothing);
      expect(find.text('INVITATION'), findsOneWidget);
    });
  });
}
