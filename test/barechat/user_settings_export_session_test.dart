// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Session export from the settings screen: a passphrase the core refuses keeps
// the dialog open with the reason, and the dialog says what the file holds.
import 'dart:io';

import 'package:barechat/barechat/app/app_dirs.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/core_error_kind.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/ui/user_settings.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../mocks/mock_matrix_backend.dart';
import 'support/finders.g.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.home);
  final String home;
  @override
  Future<String?> getDownloadsPath() async => home;
  @override
  Future<String?> getApplicationDocumentsPath() async => home;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late MockMatrixBackend mock;
  late Directory home;

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    home = Directory.systemTemp.createTempSync('bc_export_ui');
    AppDirs.forget();
    PathProviderPlatform.instance = _Paths(home.path);
    mock = MockMatrixBackend();
    mock.fakeLogin('alice', 'https://example.org');
    when(() => mock.getOwnDisplayName()).thenAnswer((_) async => 'Alice');
    when(() => mock.getOwnAvatarUrl()).thenAnswer((_) async => '');
    when(
      () => mock.listCustomProfileFields(),
    ).thenAnswer((_) async => <Map<String, String>>[]);
    BareChatBackend.injectTestBackend(mock);
  });
  tearDown(() {
    BareChatBackend.resetBackend();
    AppDirs.forget();
    home.deleteSync(recursive: true);
  });

  testWidgets('a refused passphrase stays in the dialog, a taken one saves', (
    tester,
  ) async {
    final asked = <String>[];
    when(() => mock.exportSession(any(), any())).thenAnswer((call) async {
      final passphrase = call.positionalArguments[0] as String;
      asked.add(call.positionalArguments[1] as String);
      if (passphrase == 'short') {
        throw const CoreError(
          'The passphrase is too weak',
          kind: CoreErrorKind.weakPassphrase,
        );
      }
      return '{"ok":true}';
    });
    tester.view.physicalSize = const Size(900, 6000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      const MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: BCUserSettings(),
      ),
    );
    await tester.pumpAndSettle();
    while (tester.takeException() != null) {}

    await tester.tap(UserSettingsFinders.exportSessionByKey);
    await tester.pumpAndSettle();
    final dialog = find.byType(AlertDialog);
    final l10n = L10n.of(tester.element(dialog));
    String? shown(Finder finder) => tester.widget<Text>(finder).data;
    expect(
      shown(UserSettingsFinders.exportExplanationByKey),
      contains('holds the access to your account'),
    );

    Future<void> submit(String passphrase) async {
      final fields = find.descendant(
        of: dialog,
        matching: find.byType(TextField),
      );
      await tester.enterText(fields.first, passphrase);
      await tester.enterText(fields.last, passphrase);
      await tester.tap(UserSettingsFinders.exportSubmitByKey);
      await tester.pumpAndSettle();
    }

    await submit('short');
    expect(dialog, findsOneWidget);
    expect(
      shown(UserSettingsFinders.exportErrorByKey),
      l10n.userSettingsWeakPassphrase,
    );

    await submit('seven green lamps');
    expect(dialog, findsNothing);
    expect(asked, hasLength(2));
    expect(asked.last, startsWith(home.path));
    expect(
      shown(
        find.descendant(of: find.byType(SnackBar), matching: find.byType(Text)),
      ),
      l10n.userSettingsSessionExported(asked.last),
    );
  });
}
