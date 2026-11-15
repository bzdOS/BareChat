// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// The snackbar's close action must be findable by its semantics LABEL, not
// only by its tooltip. On a wide (column-mode) window the built-in
// `SnackBarThemeData.showCloseIcon` icon is an IconButton whose only name is
// MaterialLocalizations.closeButtonTooltip; the ui snapshot ledger recorded it
// as tooltipOnly on chat_view-android and timeline-android. This mounts the
// real BCChatView, dismisses the "not end-to-end encrypted" notice, and
// asserts the property on the snackbar that follows: its close node carries a
// non-empty label, a tap action and bounds of its own.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _roomId = '!close-action:localhost';

/// A room that loads one message and never yields a sync result. The room
/// lookup reports is_encrypted:false, so the room is confirmed unencrypted
/// and the notice stays up (an unreported state is unknown, not unencrypted).
class _RoomBackend implements MatrixBackend {
  @override
  String? get userId => '@me:localhost';

  @override
  Future<void> syncStart({String? since}) async {}

  @override
  Future<BCSyncResult?> syncPoll() async => null;

  @override
  Future<BCRoom?> getRoom(String roomId) async =>
      BCRoom.fromJson({'id': roomId, 'is_encrypted': false});

  @override
  Future<BCMessagesResult> getMessages(
    String roomId, {
    String? from,
    int limit = 30,
  }) async => BCMessagesResult([
    BCEvent(
      r'$m1',
      senderId: '@bob:localhost',
      body: 'a probe message',
      messageType: 'm.text',
      eventType: 'm.room.message',
      originServerTs: 1700000000000,
    ),
  ], end: '');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await initializeDateFormatting();
  });

  setUp(() {
    BareChatBackend.injectTestBackend(_RoomBackend());
  });

  tearDown(BareChatBackend.resetBackend);

  testWidgets(
    'the snackbar close action is named by a label, not only by a tooltip',
    (tester) async {
      final semantics = tester.ensureSemantics();

      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          // Reproduce the ledger condition: on a wide window the app theme
          // turns on SnackBarThemeData.showCloseIcon, which draws a close
          // button named only by its tooltip.
          home: Theme(
            data: ThemeData(
              snackBarTheme: const SnackBarThemeData(
                showCloseIcon: true,
                behavior: SnackBarBehavior.floating,
              ),
            ),
            child: const BCChatView(roomId: _roomId),
          ),
        ),
      );
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 120));
      }

      // Without the notice on screen the snackbar below would never be
      // reached, and the assertion would pass on an empty tree.
      final gotIt = find.text('Got it');
      expect(
        gotIt,
        findsOneWidget,
        reason:
            'the unencrypted notice must be up for its dismissal snackbar '
            'to exist',
      );
      await tester.tap(gotIt);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      final close = find.semantics.byLabel('Close');
      expect(
        close,
        findsOne,
        reason:
            'the snackbar close action must be reachable by its semantics '
            'label, not only by its tooltip',
      );

      final node = close.evaluate().first;
      final data = node.getSemanticsData();
      expect(data.label, 'Close');
      expect(
        data.hasAction(SemanticsAction.tap),
        isTrue,
        reason: 'a label without an action is named but inert',
      );
      expect(
        node.rect.width,
        greaterThanOrEqualTo(48),
        reason:
            'the action must have bounds of its own, got '
            '${node.rect.width}x${node.rect.height}',
      );
      expect(node.rect.height, greaterThanOrEqualTo(48));

      semantics.dispose();
    },
  );
}
