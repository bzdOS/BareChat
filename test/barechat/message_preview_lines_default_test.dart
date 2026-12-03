// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// The "Message preview lines" setting: default threshold 8, and the ability
// to collapse short when it is explicitly set to 2.
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/generated/settings.g.dart';
import 'package:barechat/barechat/ui/widgets/message_bubble.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await BareChatBackend().init();
  });

  Future<void> pumpBody(WidgetTester t, int lines) async {
    t.view.physicalSize = const Size(800, 30000);
    t.view.devicePixelRatio = 1.0;
    addTearDown(t.view.reset);
    final body = List.generate(lines, (i) => 'line ${i + 1}').join('\n');
    await t.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: Scaffold(
          body: SingleChildScrollView(
            child: BCMessageBubble(
              event: BCEvent(
                'm1',
                senderId: '@bob:example.org',
                messageType: 'm.text',
                eventType: 'm.room.message',
                body: body,
                originServerTs: 1700000000000,
              ),
              roomId: '!r:example.org',
              outgoing: false,
              reactions: const [],
              resolveMxc: (s) => s,
              onReact: (_) {},
              onDelete: () {},
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
  }

  test('previewLines default is 8 (range 1..15)', () {
    final row = kSettings.firstWhere((s) => s.key == 'previewLines');
    expect(row.defaultValue, 8);
    expect(row.max, 15);
    expect(AppState().doubleOf(SettingKeys.previewLines), 8);
  });

  testWidgets('default threshold 8: a message of exactly 8 lines is not '
      'collapsed', (t) async {
    await pumpBody(t, 8);
    expect(find.text('Show more'), findsNothing);
  });

  testWidgets('default threshold 8: a message of 3 lines is not collapsed', (
    t,
  ) async {
    await pumpBody(t, 3);
    expect(find.text('Show more'), findsNothing);
  });

  testWidgets('default threshold 8: a message of 9 lines collapses', (t) async {
    await pumpBody(t, 9);
    expect(find.text('Show more'), findsOneWidget);
  });

  testWidgets('explicit previewLines 2: a message of 3 lines collapses', (
    t,
  ) async {
    await AppState().setDouble(SettingKeys.previewLines, 2);
    addTearDown(() => AppState().setDouble(SettingKeys.previewLines, 8));
    await pumpBody(t, 3);
    expect(find.text('Show more'), findsOneWidget);
  });

  testWidgets('explicit previewLines 2: a message of 2 lines is not '
      'collapsed', (t) async {
    await AppState().setDouble(SettingKeys.previewLines, 2);
    addTearDown(() => AppState().setDouble(SettingKeys.previewLines, 8));
    await pumpBody(t, 2);
    expect(find.text('Show more'), findsNothing);
  });
}
