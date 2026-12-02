// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// docs/adr-local-history.md D6: settings shows the permanent media archive's
// size, "Clear cache" never touches it, and only the explicit delete action
// (after a confirmation) removes it.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/ui/media_settings.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../mocks/mock_matrix_backend.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart' show MediaSettingsKeys;

void main() {
  late MockMatrixBackend mock;
  setUpAll(() => SharedPreferences.setMockInitialValues({}));
  tearDown(BareChatBackend.resetBackend);

  setUp(() {
    mock = MockMatrixBackend()..fakeLogin('alice', 'https://example.org');
    when(() => mock.mediaCacheSize()).thenAnswer((_) async => 4096);
    when(() => mock.mediaArchiveSize()).thenAnswer((_) async => 3 * 1024 * 1024);
    when(() => mock.clearMediaCache()).thenAnswer((_) async => 4096);
    when(() => mock.deleteMediaArchive()).thenAnswer((_) async => 3 * 1024 * 1024);
    BareChatBackend.injectTestBackend(mock);
  });

  Future<void> pump(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1200, 3200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: const BCMediaSettings(),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('shows the archive size', (tester) async {
    await pump(tester);
    expect(
      find.text('3.0 MB of sent and received media kept permanently on this device'),
      findsOneWidget,
    );
  });

  testWidgets('Clear cache never deletes the archive', (tester) async {
    await pump(tester);
    await tester.tap(find.text('Clear media cache now'));
    await tester.pumpAndSettle();
    verify(() => mock.clearMediaCache()).called(1);
    verifyNever(() => mock.deleteMediaArchive());
  });

  testWidgets('delete archive needs a confirmation, then deletes', (tester) async {
    await pump(tester);
    final btn = find.byKey(MediaSettingsKeys.mediaArchiveDelete);
    await tester.ensureVisible(btn);
    await tester.tap(btn);
    await tester.pumpAndSettle();
    verifyNever(() => mock.deleteMediaArchive());
    await tester.tap(find.descendant(
      of: find.byType(AlertDialog),
      matching: find.byType(FilledButton),
    ));
    await tester.pumpAndSettle();
    verify(() => mock.deleteMediaArchive()).called(1);
  });
}
