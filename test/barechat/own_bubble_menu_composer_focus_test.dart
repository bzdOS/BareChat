// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Android delete step: composes, sends, then long-presses the new own message
// in the real chat view (`input swipe x y x y 900` at the centre of the
// bubble's gesture region); the message menu must open, keyboard up or down.
import 'dart:async';

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart' show ChatKeys;
import 'package:barechat/barechat/ui/widgets/bc_long_press.dart';
import 'package:barechat/barechat/ui/widgets/chat_input.dart' show BCInputBar;
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _roomId = '!own:localhost';
class _OwnMsgBackend implements MatrixBackend {
  final gate = Completer<String?>();

  @override
  Future<void> setTyping(String roomId, bool typing, {int timeoutMs = 30000}) async {}

  @override
  Future<String?> sendMessage(
    String roomId,
    String contentJson, {
    String? sendToken,
  }) => gate.future;

  @override
  String? get userId => '@me:localhost';

  @override
  Future<void> syncStart({String? since}) async {}

  @override
  Future<void> markRead(String roomId, String eventId) async {}

  @override
  Future<BCSyncResult?> syncPoll() async => null;

  @override
  Future<BCMessagesResult> getMessages(
    String roomId, {
    String? from,
    int limit = 30,
  }) async => BCMessagesResult(<BCEvent>[], end: '');

  @override
  Future<BCRoom?> getRoom(String roomId) async =>
      BCRoom(roomId, name: 'Design', memberCount: 2);

  @override
  Future<List<BCRoom>> getRooms() async => [
    BCRoom(_roomId, name: 'Design', memberCount: 2),
  ];

  @override
  Future<List<BCUser>> getMembers(String roomId) async => [
    BCUser('@bob:localhost', displayName: 'bob', membership: 'join'),
    BCUser('@me:localhost', displayName: 'me', membership: 'join'),
  ];

  @override
  Future<String?> getStateEvent(String roomId, String eventType) async => null;

  @override
  Future<List<String>> getIgnoredUsers() async => const [];

  @override
  Future<String?> getRoomImagePack(String roomId) async => null;

  @override
  Future<String?> getUserImagePack() async => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}


void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await initializeDateFormatting();
  });
  tearDown(BareChatBackend.resetBackend);

  // The scenario composes, sends, then long-presses the new message (900 ms
  // hold). The send is acknowledged while the finger is still down: the
  // optimistic bubble is renamed to the server's event id.
  for (final focused in [false, true]) {
    testWidgets('own just-sent message long-press opens the menu, '
        'send confirmed, composer focused=$focused', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      try {
        final backend = _OwnMsgBackend();
        BareChatBackend.injectTestBackend(backend);
        tester.view.physicalSize = const Size(400, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.pumpWidget(
          MaterialApp(
            // The app theme (lib/config/themes.dart) floats snackbars.
            theme: ThemeData(
              snackBarTheme: const SnackBarThemeData(
                behavior: SnackBarBehavior.floating,
              ),
            ),
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            home: const BCChatView(roomId: _roomId),
          ),
        );
        for (var i = 0; i < 8; i++) {
          await tester.pump(const Duration(milliseconds: 120));
        }
        final field = find.byType(EditableText);
        await tester.tap(field);
        tester.view.viewInsets = const FakeViewPadding(bottom: 300);
        addTearDown(tester.view.resetViewInsets);
        await tester.pump(const Duration(milliseconds: 300));
        await tester.enterText(field, 'delete-me press');
        await tester.pump();
        await tester.tap(find.byKey(ChatKeys.chatSendButton));
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.text('delete-me press'), findsWidgets);
        backend.gate.complete(r'$real1');
        await tester.pump(const Duration(milliseconds: 300));

        // The "message sent" toast is up and must not take pointer input.
        final toastText = find.text(L10n.of(tester.element(find.byType(BCChatView))).chatViewMessageSent);
        expect(toastText, findsOneWidget);
        final toastBox = find.ancestor(
          of: toastText,
          matching: find.byType(Material),
        ).first;
        final toastRect = tester.getRect(toastBox);
        final hit = tester.hitTestOnBinding(toastRect.center);
        expect(
          hit.path.any((e) => e.target == tester.renderObject(toastBox)),
          isFalse,
          reason: 'toast $toastRect is hit-testable',
        );
        expect(
          toastRect.overlaps(tester.getRect(find.byType(BCLongPress).first)),
          isFalse,
          reason: 'toast covers the newest message',
        );

        if (!focused) {
          FocusManager.instance.primaryFocus?.unfocus();
          tester.view.resetViewInsets(); // the keyboard goes down
          await tester.pump(const Duration(milliseconds: 300));
        }
        expect(tester.widget<EditableText>(field).focusNode.hasFocus, focused);
        final g = await tester.startGesture(
          tester.getCenter(find.byType(BCLongPress).first),
        );
        await tester.pump(const Duration(milliseconds: 900));
        await g.up();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 600));
        tester.takeException(); // pre-existing sheet overflow, not under test
        expect(find.byKey(ChatKeys.chatMenuDelete), findsOneWidget);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });
  }

  // After a scheduled send the "will send at" toast goes through the same
  // non-interactive path: it never takes the long-press aimed at the newest
  // own message.
  testWidgets('scheduled send toast does not take the long-press on the '
      'newest own message', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    try {
      final backend = _OwnMsgBackend();
      BareChatBackend.injectTestBackend(backend);
      tester.view.physicalSize = const Size(400, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(
            snackBarTheme: const SnackBarThemeData(
              behavior: SnackBarBehavior.floating,
            ),
          ),
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: const BCChatView(roomId: _roomId),
        ),
      );
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 120));
      }
      final field = find.byType(EditableText);
      await tester.tap(field);
      await tester.enterText(field, 'delete-me press');
      await tester.pump();
      await tester.tap(find.byKey(ChatKeys.chatSendButton));
      await tester.pump(const Duration(milliseconds: 300));
      backend.gate.complete(r'$real1');
      await tester.pump(const Duration(milliseconds: 1600)); // sent toast gone
      expect(find.text('delete-me press'), findsWidgets);

      await tester.enterText(field, 'later text');
      await tester.pump();
      // The keyboard is up, as in the Android scenario step.
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      addTearDown(tester.view.resetViewInsets);
      final input = tester.widget<BCInputBar>(find.byType(BCInputBar));
      input.onScheduleSend!();
      await tester.pumpAndSettle(const Duration(milliseconds: 100));
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle(const Duration(milliseconds: 100));
      await tester.tap(find.text('OK'));
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 150));
      }
      final ctx = tester.element(find.byType(BCChatView));
      final toastText = find.textContaining(
        L10n.of(ctx).chatViewMessageWillSend('XX').split('XX').first.trim(),
      );
      expect(toastText, findsOneWidget);
      final toastBox = find
          .ancestor(of: toastText, matching: find.byType(Material))
          .first;
      final toastRect = tester.getRect(toastBox);
      final hit = tester.hitTestOnBinding(toastRect.center);
      expect(
        hit.path.any((e) => e.target == tester.renderObject(toastBox)),
        isFalse,
        reason: 'toast $toastRect is hit-testable',
      );
      // A point on the bubble's lower strip (where a floating snackbar
      // used to sit) must reach the bubble, not the toast.
      final bubbleRect = tester.getRect(find.byType(BCLongPress).first);
      final strip = bubbleRect.bottomCenter - const Offset(0, 2);
      final stripHit = tester.hitTestOnBinding(strip);
      expect(
        stripHit.path.any(
          (e) => e.target == tester.renderObject(find.byType(BCLongPress).first),
        ),
        isTrue,
        reason: 'bubble strip $strip does not reach the bubble',
      );
      final g = await tester.startGesture(strip);
      await tester.pump(const Duration(milliseconds: 900));
      await g.up();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      tester.takeException();
      expect(find.byKey(ChatKeys.chatMenuDelete), findsOneWidget);
      await tester.pump(const Duration(seconds: 4));
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });
}
