// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// The logout confirmation dialog opened from the chat list's "more" menu used
// to carry hardcoded English strings. Under a Russian locale it must render
// the localized title, message and confirm label.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_list.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart' show ChatlistKeys;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await initializeDateFormatting();
    SharedPreferences.setMockInitialValues({});
    await BareChatBackend().init();
  });

  Widget app(Locale locale) {
    final router = GoRouter(
      routes: [
        GoRoute(
          path: '/',
          builder: (context, state) => BCChatList(
            rooms: [
              BCRoom('!r:localhost', name: 'Room', membership: BCMembership.join),
            ],
            isLoggedIn: true,
          ),
        ),
      ],
    );
    return MaterialApp.router(
      locale: locale,
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      routerConfig: router,
    );
  }

  Future<void> openLogoutDialog(WidgetTester tester, Locale locale) async {
    // l10n loads each locale through a deferred library; that load needs
    // real async, which the fake-async test zone never provides.
    await tester.runAsync(() => L10n.delegate.load(locale));
    // The "more" menu has grown past the default 800x600 surface, which
    // pushed the Logout entry off-screen; use a tall viewport.
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(app(locale));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(ChatlistKeys.popupRoomOptions));
    await tester.pumpAndSettle();
    final entry = find.descendant(
      of: find.byType(PopupMenuItem<String>),
      matching: find.text(
          locale.languageCode == 'ru' ? 'Выйти' : 'Logout'),
    );
    await tester.tap(entry);
    await tester.pumpAndSettle();
  }

  testWidgets('logout confirmation is localized (ru)', (tester) async {
    await openLogoutDialog(tester, const Locale('ru'));
    final dialog = find.byType(AlertDialog);
    expect(dialog, findsOneWidget);
    expect(
      find.descendant(
          of: dialog, matching: find.text('Вы действительно хотите выйти?')),
      findsOneWidget,
    );
    expect(find.descendant(of: dialog, matching: find.text('Выйти')),
        findsNWidgets(2)); // title + confirm button
    expect(find.text('Are you sure?'), findsNothing);
    expect(find.text('Logout'), findsNothing);
  });

  testWidgets('logout confirmation keeps English under en', (tester) async {
    await openLogoutDialog(tester, const Locale('en'));
    final dialog = find.byType(AlertDialog);
    expect(
      find.descendant(
          of: dialog,
          matching: find.text('Are you sure you want to log out?')),
      findsOneWidget,
    );
  });
}
