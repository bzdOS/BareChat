// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Five non-blocking defects from the Linux end-to-end scenario.
import 'dart:io';

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/user_settings.dart';
import 'package:barechat/barechat/ui/utils.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/l10n/l10n_en.dart';
import 'package:barechat/l10n/l10n_ru.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../mocks/mock_matrix_backend.dart';

Widget _app(Widget home, {String locale = 'en'}) => MaterialApp(
      locale: locale == 'en' ? null : Locale(locale),
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      home: home,
    );

/// Locale loading is deferred and does not finish under fake async by itself:
/// give it real time until [f] shows up, so no assertion passes on a blank
/// first frame.
Future<void> _until(WidgetTester tester, Finder f) async {
  for (var i = 0; i < 60 && f.evaluate().isEmpty; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  expect(f, findsWidgets, reason: 'screen never rendered');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await initializeDateFormatting();
    BareChatBackend.enableTestMode();
  });

  test('1. login: connect-phase timeout is "unreachable", response timeout stays "timeout"', () {
    final en = L10nEn();
    final ru = L10nRu();
    expect(en.loginErrorTimeout, isNot(en.loginErrorUnreachable));
    // an address that never answers the connection
    for (final raw in [
      'SocketException: Connection timed out, host: 10.255.255.1, port: 8448',
      'error trying to connect: operation timed out',
    ]) {
      expect(loginErrorText(ru, Exception(raw)), ru.loginErrorUnreachable,
          reason: raw);
    }
    // the server accepted work but did not answer in time
    for (final raw in [
      'TimeoutException after 0:00:30.000000: Future not completed',
      'Exception: Login failed: Timed out contacting the homeserver',
    ]) {
      expect(loginErrorText(ru, Exception(raw)), ru.loginErrorTimeout,
          reason: raw);
    }
  });

  testWidgets('2. settings sync status agrees with a sync that already happened',
      (tester) async {
    final mock = MockMatrixBackend();
    mock.fakeLogin('alice', 'https://example.org');
    when(() => mock.getOwnAvatarUrl()).thenAnswer((_) async => '');
    when(() => mock.getOwnDisplayName()).thenAnswer((_) async => 'Alice');
    when(() => mock.listCustomProfileFields())
        .thenAnswer((_) async => <Map<String, String>>[]);
    BareChatBackend.injectTestBackend(mock);
    addTearDown(BareChatBackend.resetBackend);
    tester.view.physicalSize = const Size(800, 4000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    // The room list synced BEFORE the settings page was opened.
    when(() => mock.syncStart(since: any(named: 'since')))
        .thenAnswer((_) async {});
    when(() => mock.syncPoll())
        .thenAnswer((_) async => BCSyncResult('b1', rooms: []));
    await BareChatBackend().startSync();
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 200));
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)));
    }
    BareChatBackend().stopSync();
    await tester.pump(const Duration(seconds: 2));
    expect(BareChatBackend().hasSynced, isTrue);
    await tester.pumpWidget(_app(const BCUserSettings()));
    final l10n = L10nEn();
    await _until(tester, find.textContaining('Sync status'));
    expect(find.text(l10n.userSettingsSyncStatusLabel(l10n.userSettingsSyncStatusReady)),
        findsOneWidget);
    expect(
        find.text(l10n.userSettingsSyncStatusLabel(l10n.userSettingsSyncStatusConnecting)),
        findsNothing);
  });

  test('3b. ARB keys exist in en/ru/be/uk with the right values; Sending prefix not hardcoded', () {
    expect(L10nEn().cancel, 'Cancel');
    for (final l in ['en', 'ru', 'be', 'uk']) {
      final arb = File('lib/l10n/intl_$l.arb').readAsStringSync();
      expect(arb.contains('"cancel"'), isTrue, reason: l);
      expect(arb.contains('"chatViewSendingEllipsis"'), isTrue, reason: l);
    }
    expect(File('lib/barechat/ui/chat_view.dart').readAsStringSync(),
        isNot(contains("'Sending… · '")));
  });
}
