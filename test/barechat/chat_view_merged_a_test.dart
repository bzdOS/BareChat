// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Small chat-view tests (swipe, input bar, snackbar, controller, golden).
// Each group is one former test file; the group name is the old file name.
import 'dart:async';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart' show ChatKeys;
import 'package:barechat/barechat/ui/widgets/chat_input.dart';
import 'package:barechat/barechat/ui/widgets/message_bubble.dart';
import 'package:barechat/config/setting_keys.dart';
import 'package:barechat/config/themes.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:record_platform_interface/record_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

// --- chat_sent_snackbar_composer_test.dart ---
class _NoopRecordPlatform extends RecordPlatform {
  @override
  Future<void> create(String recorderId) async {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

// --- chat_controller_dispose_during_load_test.dart ---
const _roomId = '!dispose:localhost';

class _FakeBackend implements MatrixBackend {
  final Completer<BCMessagesResult> page = Completer<BCMessagesResult>();

  @override
  String? get userId => '@me:localhost';

  @override
  Future<BCMessagesResult> getMessages(
    String roomId, {
    String? from,
    int limit = 30,
  }) => page.future;

  @override
  Future<void> markRead(String roomId, String eventId) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

BCEvent _event() => BCEvent(
  'm1',
  senderId: '@bob:localhost',
  body: 'hi',
  messageType: 'm.text',
  eventType: 'm.room.message',
  originServerTs: 1700000000000,
);

void main() {
  // Deferred locale libraries: load them once on real time so a group that
  // runs after another locale's group does not race the first frame.
  setUpAll(() async {
    await L10n.delegate.load(const Locale('ru'));
    await L10n.delegate.load(const Locale('en'));
  });

  group('chat_view_swipe_room_switch_test.dart', () {
    test('mouse-click jitter is not a room switch', () {
      expect(isDeliberateRoomSwipe(velocity: 0, distance: 2), isFalse);
      expect(isDeliberateRoomSwipe(velocity: 0, distance: -1), isFalse);
      expect(isDeliberateRoomSwipe(velocity: 50, distance: 3), isFalse);
    });

    test('a real fling still switches rooms', () {
      expect(isDeliberateRoomSwipe(velocity: -900, distance: -160), isTrue);
      expect(isDeliberateRoomSwipe(velocity: 900, distance: 160), isTrue);
    });
  });

  group('chat_input_primary_button_size_test.dart', () {
    TestWidgetsFlutterBinding.ensureInitialized();

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      await AppSettings.init(loadWebConfigFile: false);
    });

    Future<void> pumpBar(
      WidgetTester tester, {
      required TextEditingController controller,
      bool withVoice = true,
    }) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Theme(
              data: FluffyThemes.buildTheme(context, Brightness.light),
              child: Scaffold(
                body: Align(
                  alignment: Alignment.bottomCenter,
                  child: BCInputBar(
                    controller: controller,
                    focusNode: FocusNode(),
                    onSend: () {},
                    onPickMedia: () {},
                    onEmoji: () {},
                    onVoice: withVoice ? () {} : null,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
    }

    for (final withText in [false, true]) {
      testWidgets(
        'primary button is 48x48 (${withText ? 'send' : 'record voice'}) '
        'on Linux with the app theme',
        (tester) async {
          tester.view.physicalSize = const Size(1280, 800);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
          final handle = tester.ensureSemantics();
          final controller = TextEditingController(text: withText ? 'hi' : '');
          debugDefaultTargetPlatformOverride = TargetPlatform.linux;
          try {
            await pumpBar(tester, controller: controller);

            final size = tester.getSize(find.byKey(ChatKeys.chatSendButton));
            expect(size.width, greaterThanOrEqualTo(48));
            expect(size.height, greaterThanOrEqualTo(48));
            final node = tester.getSemantics(
              find.byKey(ChatKeys.chatSendButton),
            );
            expect(node.rect.width, greaterThanOrEqualTo(48));
            expect(node.rect.height, greaterThanOrEqualTo(48));
          } finally {
            debugDefaultTargetPlatformOverride = null;
            handle.dispose();
          }
        },
      );
    }
  });

  group('chat_sent_snackbar_composer_test.dart', () {
    setUpAll(() async {
      SharedPreferences.setMockInitialValues({});
      await BareChatBackend().init();
    });
    setUp(() => RecordPlatform.instance = _NoopRecordPlatform());

    testWidgets('a sent-confirmation snackbar never covers the composer', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(632, 1022);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      await tester.pumpWidget(
        MaterialApp(
          // The app theme floats every snackbar.
          theme: ThemeData(
            snackBarTheme: const SnackBarThemeData(
              behavior: SnackBarBehavior.floating,
              width: 400,
            ),
          ),
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: const BCChatView(roomId: '!doesnotexist:localhost'),
        ),
      );
      for (var i = 0; i < 3; i++) {
        await tester.pump(const Duration(milliseconds: 300));
        tester.takeException();
      }
      final ctx = tester.element(find.byType(BCChatView));
      final sent = L10n.of(ctx).chatViewMessageSent;
      ChatViewSentToast.show(ctx);
      await tester.pump(const Duration(milliseconds: 500));
      final snack = tester.getRect(find.text(sent));
      final field = find.byWidgetPredicate(
        (w) =>
            w is TextField && w.focusNode?.debugLabel == 'chat_composer_field',
      );
      final composer = tester.getRect(field);
      expect(
        snack.overlaps(composer),
        isFalse,
        reason: 'snack $snack covers composer $composer',
      );
      final g = await tester.startGesture(
        composer.center,
        kind: PointerDeviceKind.mouse,
      );
      await g.up();
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.widget<TextField>(field).focusNode!.hasFocus, isTrue);
      await tester.pump(const Duration(seconds: 2));
      tester.takeException();
    });
  });

  group('chat_controller_dispose_during_load_test.dart', () {
    TestWidgetsFlutterBinding.ensureInitialized();
    setUp(() => SharedPreferences.setMockInitialValues({}));
    tearDown(BareChatBackend.resetBackend);

    // covers: REQ-CHAT-074
    for (final fail in [false, true]) {
      test('room closed while history loads: no use-after-dispose '
          '(${fail ? 'error' : 'success'} path) (REQ-CHAT-074)', () async {
        final backend = _FakeBackend();
        BareChatBackend.injectTestBackend(backend);
        final ctrl = ChatController(_roomId, BareChatBackend());
        var calls = 0;
        ctrl.addListener(() => calls++);

        final load = ctrl.loadMessages();
        await Future<void>.delayed(const Duration(milliseconds: 20));
        final before = calls; // constructor-time loads may notify
        ctrl.dispose();
        if (fail) {
          backend.page.completeError(StateError('boom'));
        } else {
          backend.page.complete(BCMessagesResult([_event()], end: ''));
        }
        await load; // must not throw FlutterError
        expect(calls, before);
      });
    }
  });

  group('chat_open_ux242_item9_golden_test.dart', () {
    TestWidgetsFlutterBinding.ensureInitialized();
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      await BareChatBackend().init(dbPath: null);
    });
    tearDown(BareChatBackend.resetBackend);

    testWidgets('ux242 item 9: encrypted delivered bubble, ru frame', (
      tester,
    ) async {
      // The golden was recorded at the default 3.0 ratio; pin it so a ratio
      // left behind by an earlier group cannot change the frame size.
      tester.view.devicePixelRatio = 3.0;
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('ru'),
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: Scaffold(
            body: Align(
              alignment: Alignment.topRight,
              child: RepaintBoundary(
                key: const ValueKey('ux242-item9-frame'),
                child: Container(
                  color: Colors.white,
                  width: 360,
                  padding: const EdgeInsets.all(8),
                  child: BCMessageBubble(
                    event: BCEvent(
                      r'$o1',
                      senderId: '@me:localhost',
                      senderName: '@me:localhost',
                      body: 'привет',
                      messageType: 'm.text',
                      eventType: 'm.room.message',
                      originServerTs: 1700000000000,
                      status: BCEventStatus.sent,
                    ),
                    roomId: '!r:localhost',
                    outgoing: true,
                    encrypted: true,
                    reactions: const [],
                    onReact: (_) {},
                    onDelete: () {},
                    resolveMxc: (s) => s,
                    isImage: false,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 300)),
      );
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 100));
      await expectLater(
        find.byKey(const ValueKey('ux242-item9-frame')),
        matchesGoldenFile('goldens/ux242_item9_bubble.png'),
      );
    });
  });
}
