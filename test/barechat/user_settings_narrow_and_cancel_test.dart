// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Two defects seen on a 266 dp phone under the Russian locale: the settings
// logout dialog's cancel button said "Cancel", and the "Language" row title
// was squeezed into one letter per line by the language dropdown.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/ui/user_settings.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../mocks/mock_matrix_backend.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'support/glyph_finder.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late MockMatrixBackend mock;

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    mock = MockMatrixBackend();
    mock.fakeLogin('alice', 'https://example.org');
    when(() => mock.getOwnDisplayName()).thenAnswer((_) async => 'Alice');
    when(() => mock.getOwnAvatarUrl()).thenAnswer((_) async => '');
    when(
      () => mock.listCustomProfileFields(),
    ).thenAnswer((_) async => <Map<String, String>>[]);
    BareChatBackend.injectTestBackend(mock);
  });
  tearDown(BareChatBackend.resetBackend);

  Future<void> pumpSettings(WidgetTester tester, Size size) async {
    tester.view.physicalSize = size * 2.0;
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.runAsync(() => L10n.delegate.load(const Locale('ru')));
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('ru'),
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: const BCUserSettings(),
      ),
    );
    await tester.pumpAndSettle();
  }

  // Overflow paint warnings are artifacts of the wide test font; layout
  // assertions are real failures.
  void drainOverflow(WidgetTester tester) {
    Object? e;
    while ((e = tester.takeException()) != null) {
      expect(e.toString(), isNot(contains('performLayout()')));
      expect(e.toString(), isNot(contains('Failed assertion')));
    }
  }

  testWidgets('settings logout dialog cancel button is localized (ru)', (
    tester,
  ) async {
    await pumpSettings(tester, const Size(411, 6000));
    // A tall viewport builds the whole lazy list, so the bottom button exists.
    final logout = findGlyph(BCIcons.logout).last;
    await tester.tap(logout);
    await tester.pumpAndSettle();
    final dialog = find.byType(AlertDialog);
    expect(dialog, findsOneWidget);
    expect(find.descendant(of: dialog, matching: find.text('Отмена')),
        findsOneWidget);
    expect(find.descendant(of: dialog, matching: find.text('Cancel')),
        findsNothing);
    drainOverflow(tester);
  });

  testWidgets('language row title stays on one line at 266 dp', (tester) async {
    await pumpSettings(tester, const Size(266, 6000));
    final title = find.text('Язык');
    expect(title, findsOneWidget);
    final paragraph = tester.renderObject<RenderParagraph>(title);
    final oneLine = paragraph
        .getDryLayout(const BoxConstraints(maxWidth: double.infinity))
        .height;
    expect(paragraph.size.height, closeTo(oneLine, 0.5),
        reason: 'the title wrapped: ${paragraph.size}');
    expect(paragraph.size.width, greaterThan(oneLine),
        reason: 'the word must not be squeezed into a column');
    drainOverflow(tester);
  });
}
