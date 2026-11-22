// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Regression: an own encrypted bubble's footer must not overflow
// on narrow screens when crowded (edited, pinned, search badge, status label).
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/widgets/message_bubble.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await BareChatBackend().init(dbPath: null);
  });
  tearDown(BareChatBackend.resetBackend);

  Future<void> pump(
    WidgetTester tester, {
    required double width,
    required BCEventStatus status,
  }) async {
    tester.view.physicalSize = Size(width, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('ru'),
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: Scaffold(
          body: BCMessageBubble(
            event: BCEvent(
              r'$e1',
              senderId: '@me:localhost',
              body: 'secret 064353',
              messageType: 'm.text',
              eventType: 'm.room.message',
              originServerTs: 1700000000000,
              status: status,
              content: const {
                'm.new_content': {'body': 'x', 'msgtype': 'm.text'},
              },
            ),
            roomId: '!r:localhost',
            outgoing: true,
            encrypted: true,
            isPinned: true,
            searchHighlight: 'sec',
            reactions: const [],
            onReact: (_) {},
            onDelete: () {},
            onRetry: status == BCEventStatus.error ? () {} : null,
            resolveMxc: (s) => s,
            isImage: false,
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
  }

  for (final w in [280.0, 320.0]) {
    for (final st in [
      BCEventStatus.sending,
      BCEventStatus.queued,
      BCEventStatus.sent,
      BCEventStatus.error,
    ]) {
      testWidgets(
        'crowded own encrypted footer does not overflow at $w ru ($st)',
        (tester) async {
          await pump(tester, width: w, status: st);
          expect(tester.takeException(), isNull);
        },
      );
    }
  }
}
