// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Phone-width room screen: the controls a person needs stay under the pointer,
// and a call that cannot start says so. Controls are found by schema keys.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/call_usecase.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/call_screen.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _roomId = '!rough:localhost';

class _Backend implements MatrixBackend {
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
  }) async => BCMessagesResult(const <BCEvent>[], end: '');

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
    CallUseCase.resetForTesting();
    BareChatBackend.injectTestBackend(_Backend());
  });

  tearDown(BareChatBackend.resetBackend);

  Future<void> pump(WidgetTester tester, Widget home, Size size) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: home,
      ),
    );
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }
  }

  for (final width in <double>[360, 400]) {
    testWidgets('room options stay reachable at width $width', (tester) async {
      await pump(
        tester,
        const BCChatView(roomId: _roomId),
        Size(width, 800),
      );
      expect(find.byKey(ChatKeys.roomOptions).hitTestable(), findsOneWidget);
    });

    testWidgets('attach button is not covered at width $width', (tester) async {
      await pump(
        tester,
        const BCChatView(roomId: _roomId),
        Size(width, 800),
      );
      final attach = find.byKey(ChatKeys.chatComposerAttachFile);
      expect(attach.hitTestable(), findsOneWidget);
      final field = find.byType(TextField).last;
      expect(
        tester.getRect(attach).right,
        lessThanOrEqualTo(tester.getRect(field).left),
      );
    });
  }

  testWidgets('a call that cannot start says so', (tester) async {
    // The media plugin answers the renderers and refuses everything else, the
    // shape of a machine with no microphone.
    final messenger = tester.binding.defaultBinaryMessenger;
    const channel = MethodChannel('FlutterWebRTC.Method');
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'createVideoRenderer') {
        return <String, dynamic>{'textureId': 1};
      }
      if (call.method == 'initialize' || call.method == 'videoRendererDispose') {
        return null;
      }
      throw PlatformException(code: 'no-audio-input');
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    await pump(
      tester,
      Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => BCCallScreen(
                  roomId: _roomId,
                  callId: '',
                  incoming: false,
                  video: false,
                  callUseCase: CallUseCase(_Backend()),
                ),
              ),
            ),
            child: const Text('call'),
          ),
        ),
      ),
      const Size(400, 800),
    );
    await tester.tap(find.byType(TextButton));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }
    expect(find.byType(SnackBar), findsOneWidget);
  });
}
