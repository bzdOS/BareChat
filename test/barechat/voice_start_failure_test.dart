// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// START_VOICE_START_FAILURE_TEST
// purpose: When the recorder cannot start (no microphone, a recorder backend
//   failure, a denied permission), pressing the mic shows a visible error and
//   the chat does not enter the recording state.
// END_VOICE_START_FAILURE_TEST
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/voice_usecase.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:record_platform_interface/record_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'b3_chat_view_harness.dart';

class _FailingVoice extends VoiceUseCase {
  _FailingVoice(super.backend);
  int starts = 0;

  @override
  bool get isSupported => true;

  @override
  Future<String> startRecording() async {
    starts++;
    throw StateError('no audio source');
  }
}

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await BareChatBackend().init();
    await initializeDateFormatting();
  });

  testWidgets('a failing recorder start shows an error and no recording UI', (
    tester,
  ) async {
    RecordPlatform.instance = B3NoopRecordPlatform();
    BareChatBackend.injectTestBackend(B3ChatBackend());
    addTearDown(BareChatBackend.resetBackend);
    tester.view.physicalSize = const Size(1280, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    late _FailingVoice voice;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: BCChatView(
          roomId: '!r:localhost',
          voiceFactory: (b) => voice = _FailingVoice(b),
        ),
      ),
    );
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }
    final overflow = tester.takeException();
    if (overflow != null) {
      expect(overflow.toString(), contains('RenderFlex overflowed'));
    }

    expect(find.byTooltip('Record voice message'), findsOneWidget);
    await tester.tap(find.byTooltip('Record voice message'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(voice.starts, 1);
    expect(find.text('Could not start voice recording'), findsOneWidget);
    expect(find.byTooltip('Stop recording'), findsNothing);
    expect(find.byTooltip('Record voice message'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
