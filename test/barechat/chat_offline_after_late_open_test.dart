// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// A chat opened AFTER the first sync must still show "Sending disabled ·
// offline" when the connection is then lost. The view used to learn "we have
// synced" only from an onSync emission that arrived after it was mounted.
// onSync is a broadcast stream, so the emission that preceded the mount was
// lost, and the core does not publish a round that changed nothing for up to
// 25 s (REQ-CHAT-089 echo pacing). Until then the error gate dropped every
// sync error, and the line never came (Windows scenario step net_cut, "app A
// did not go offline within 50s", autobuild runs 02754122c and 165128c41).
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:record_platform_interface/record_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'b3_chat_view_harness.dart';

const _room = '!r:localhost';

/// The core as the stand shows it: the first poll answers with a batch, every
/// later poll finds nothing new (the paced echo rounds are not published), and
/// once [failing] is set each poll throws like a cut connection does.
class _PacedCoreBackend extends B3ChatBackend {
  int polls = 0;
  bool failing = false;

  @override
  Future<BCSyncResult?> syncPoll() async {
    polls++;
    if (failing) throw Exception('network error: connection closed');
    if (polls == 1) {
      return BCSyncResult('b1', rooms: [BCRoom(_room, name: 'Room')]);
    }
    return null;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _PacedCoreBackend backend;

  setUp(() async {
    PackageInfo.setMockInitialValues(
      appName: 'BareChat',
      packageName: 'chat.barechat.barechat',
      version: 'test-version',
      buildNumber: '1',
      buildSignature: '',
    );
    SharedPreferences.setMockInitialValues({
      'whats_new_seen_version': 'test-version',
    });
    RecordPlatform.instance = B3NoopRecordPlatform();
    backend = _PacedCoreBackend();
    BareChatBackend.injectTestBackend(backend);
    addTearDown(BareChatBackend.resetBackend);
  });

  Future<void> mountChat(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: const BCChatView(roomId: _room),
      ),
    );
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }
  }

  Future<void> pumpSeconds(WidgetTester tester, int seconds) async {
    for (var i = 0; i < seconds; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
  }

  String offlineText(WidgetTester tester) =>
      L10n.of(tester.element(find.byType(BCChatView))).chatViewSendingDisabledOffline;

  testWidgets(
    'chat opened after the first sync shows offline when polls start failing',
    (tester) async {
      // The first batch lands and is emitted before any chat exists.
      await BareChatBackend().startSync();
      await pumpSeconds(tester, 2);
      expect(BareChatBackend().hasSynced, isTrue);
      expect(backend.polls, greaterThanOrEqualTo(2));

      // Open the chat. From now on the core publishes nothing (null polls):
      // the view gets no onSync.
      await mountChat(tester);
      await pumpSeconds(tester, 2);
      expect(find.text(offlineText(tester)), findsNothing);

      // The connection is cut: every poll now throws.
      backend.failing = true;
      await pumpSeconds(tester, 5);

      expect(find.text(offlineText(tester)), findsOneWidget);
      BareChatBackend().stopSync();
      await tester.pump(const Duration(seconds: 2));
    },
  );

  testWidgets('losing the connection does not move the bubbles', (tester) async {
    // The offline line used to appear between the list and the composer and
    // pushed every bubble up, so a press aimed at a bubble's button at that
    // moment missed it (Windows scenario step media_cancel_upload).
    await BareChatBackend().startSync();
    await pumpSeconds(tester, 2);
    await mountChat(tester);
    await pumpSeconds(tester, 2);
    final bubble = find.text('hello');
    expect(bubble, findsOneWidget);
    expect(find.text(offlineText(tester)), findsNothing);
    final before = tester.getRect(bubble);

    backend.failing = true;
    await pumpSeconds(tester, 5);

    final line = find.text(offlineText(tester));
    expect(line, findsOneWidget);
    expect(tester.getRect(bubble), before);
    expect(tester.getRect(line).bottom, lessThanOrEqualTo(before.top));
    BareChatBackend().stopSync();
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('chat opened after the first sync on a healthy network is not offline',
      (tester) async {
    await BareChatBackend().startSync();
    await pumpSeconds(tester, 2);
    expect(BareChatBackend().hasSynced, isTrue);

    await mountChat(tester);
    await pumpSeconds(tester, 10);

    expect(find.text(offlineText(tester)), findsNothing);
    BareChatBackend().stopSync();
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('chat opened while polls are already failing shows offline at once',
      (tester) async {
    await BareChatBackend().startSync();
    await pumpSeconds(tester, 2);
    expect(BareChatBackend().hasSynced, isTrue);
    backend.failing = true;
    await pumpSeconds(tester, 2);

    await mountChat(tester);

    expect(find.text(offlineText(tester)), findsOneWidget);
    BareChatBackend().stopSync();
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('no sync has ever succeeded: failing polls do not show offline',
      (tester) async {
    // The initial-sync gate stays: a failure before the first successful sync
    // is not a lost connection. (The local room seed at start() is emitted
    // before the chat is mounted, so it does not count as a sync either.)
    backend.failing = true;
    await BareChatBackend().startSync();
    await pumpSeconds(tester, 2);
    await mountChat(tester);
    await pumpSeconds(tester, 12);

    expect(BareChatBackend().hasSynced, isFalse);
    expect(find.text(offlineText(tester)), findsNothing);
    BareChatBackend().stopSync();
    await tester.pump(const Duration(seconds: 2));
  });
}
