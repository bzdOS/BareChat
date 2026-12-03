// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// The display-name fetch failure hint must come from the localization
// dictionary: when the profile request fails, the real settings screen shows
// the Russian sentence in a Russian UI, not an English one and not a cut one.
//
// The ARB-level facts (every locale untruncated, ru really translated, the
// sibling sentence exists) are data checks and live in
// static_guards_build_l10n_arb_test.dart. This file mounts the screen itself:
// a backend whose getOwnDisplayName throws, the `ru` locale, and the rendered
// text compared with the generated Russian string. Same harness as
// user_settings_profile_timeout_test.dart.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/ui/user_settings.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/l10n/l10n_en.dart';
import 'package:barechat/l10n/l10n_ru.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../mocks/mock_matrix_backend.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late MockMatrixBackend mock;

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    mock = MockMatrixBackend();
    mock.fakeLogin('alice', 'https://example.org');
    when(
      () => mock.listCustomProfileFields(),
    ).thenAnswer((_) async => <Map<String, String>>[]);
    when(() => mock.getOwnDisplayName()).thenThrow(Exception('boom'));
    when(() => mock.getOwnAvatarUrl()).thenAnswer((_) async => '');
    BareChatBackend.injectTestBackend(mock);
  });

  tearDown(BareChatBackend.resetBackend);

  Future<void> pumpSettings(WidgetTester tester, Locale locale) async {
    tester.view.physicalSize = const Size(800, 4000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        locale: locale,
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: const BCUserSettings(),
      ),
    );
    await tester.pump();
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  testWidgets('a failed display-name fetch shows the Russian sentence from '
      'the dictionary under the ru locale', (tester) async {
    await pumpSettings(tester, const Locale('ru'));

    final ru = L10nRu().userSettingsDisplayNameFetchFailed;
    final en = L10nEn().userSettingsDisplayNameFetchFailed;
    expect(ru, isNot(en), reason: 'precondition: the two sentences differ');
    expect(
      find.text(ru),
      findsOneWidget,
      reason: 'the field-level indicator must go through L10n',
    );
    expect(
      find.text(en),
      findsNothing,
      reason: 'no English sentence in a Russian UI',
    );
    expect(
      find.byType(CircularProgressIndicator),
      findsNothing,
      reason: 'the load finished, so the failure sentence is the final state',
    );
  });
}
