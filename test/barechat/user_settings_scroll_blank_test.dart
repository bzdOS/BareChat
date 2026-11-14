// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Regression: on a small phone (266x598 dp, Russian locale) the settings
// screen went completely blank after any scroll. Drives real drags to the
// bottom and asserts no framework exception and a still-visible AppBar.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/ui/user_settings.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../mocks/mock_matrix_backend.dart';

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

  // The test font (Ahem) is far wider than Roboto, so RenderFlex overflow
  // paint warnings are test artifacts; only other exceptions (layout
  // assertions, build errors) blank the whole screen in release.
  void expectNoBlankingException(WidgetTester tester, String why) {
    Object? e;
    while ((e = tester.takeException()) != null) {
      final text = e.toString();
      expect(text, isNot(contains('performLayout()')), reason: why);
      expect(text, isNot(contains('Failed assertion')), reason: why);
    }
  }

  for (final (size, scale) in const [
    (Size(266, 598), 1.0),
    (Size(411, 914), 1.0),
    (Size(360, 800), 1.3),
  ]) {
    testWidgets(
      'settings stays rendered while scrolling at $size x$scale (ru)',
      (tester) async {
        tester.view.physicalSize = size * 2.0;
        tester.view.devicePixelRatio = 2.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.pumpWidget(
          MaterialApp(
            locale: const Locale('ru'),
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: TextScaler.linear(scale)),
              child: child!,
            ),
            home: const BCUserSettings(),
          ),
        );
        await tester.pumpAndSettle();
        expectNoBlankingException(tester, 'initial');

        final pos = tester
            .state<ScrollableState>(find.byType(Scrollable).first)
            .position;
        expect(pos.maxScrollExtent, greaterThan(0));
        for (var i = 0; i < 40 && pos.pixels < pos.maxScrollExtent; i++) {
          await tester.drag(
            find.byType(Scrollable).first,
            const Offset(0, -150),
          );
          await tester.pump(const Duration(milliseconds: 400));
          expectNoBlankingException(tester, 'step $i');
          expect(find.byType(AppBar), findsOneWidget);
        }
        expect(pos.pixels, pos.maxScrollExtent);
        expect(
          find.byType(ListTile).evaluate().length +
              find.byType(Text).evaluate().length,
          greaterThan(0),
        );
      },
    );
  }
}
