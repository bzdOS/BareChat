// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// At a 320 px window the Unread chip must show its number and no chip may
// clip its label: the natural text width (same style, same font) must fit in
// the box the chip gave the text.
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_list.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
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
    await BareChatBackend().init();
    // Deferred l10n: preload both locales so neither test races the loader.
    await L10n.delegate.load(const Locale('en'));
    await L10n.delegate.load(const Locale('ru'));
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({
      'whats_new_seen_version': 'test-version',
    });
    await AppState().setRoomListFilter(BCChatFilter.all.name);
    await AppState().setManualOrder(false);
  });

  Widget app(List<BCRoom> rooms, Locale locale) {
    final router = GoRouter(
      initialLocation: '/',
      routes: [
        GoRoute(
          path: '/',
          builder: (c, s) => BCChatList(rooms: rooms, isLoggedIn: true),
        ),
        GoRoute(path: '/bc/login', builder: (c, s) => const Scaffold()),
        GoRoute(path: '/bc/rooms/:roomid', builder: (c, s) => const Scaffold()),
        GoRoute(path: '/bc/whatsnew', builder: (c, s) => const Scaffold()),
      ],
    );
    return MaterialApp.router(
      locale: locale,
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      routerConfig: router,
    );
  }

  for (final lang in ['en', 'ru']) {
    testWidgets('320 px, $lang: unread number visible, no chip clips its text', (
      tester,
    ) async {
      final rooms = [
        for (var i = 0; i < 81; i++)
          BCRoom('!r$i:s.org', name: 'Room $i', hasNewMessages: i < 63),
      ];
      tester.view.physicalSize = const Size(320, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(app(rooms, Locale(lang)));
      await tester.pumpAndSettle();
      // Deferred l10n loading: give a non-default locale time to arrive.
      await tester.runAsync(() => Future<void>.delayed(
            const Duration(milliseconds: 300)));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      final chips = find.byType(FilterChip);
      expect(chips, findsAtLeastNWidgets(2));
      var sawUnread = false;
      for (final chip in chips.evaluate()) {
        final paras = find.descendant(
          of: find.byWidget(chip.widget),
          matching: find.byType(RichText),
        );
        for (final e in paras.evaluate()) {
          final para = e.renderObject! as RenderParagraph;
          final text = para.text.toPlainText();
          // Skip icon glyphs and the badge; the label is the long one.
          if (text.trim().length < 2) continue;
          final painter = TextPainter(
            text: para.text,
            textDirection: para.textDirection,
            textScaler: para.textScaler,
            maxLines: 1,
          )..layout();
          expect(
            para.size.width,
            greaterThanOrEqualTo(painter.width - 0.5),
            reason:
                'chip "$text" box ${para.size.width} < natural ${painter.width}',
          );
          if (text.contains('63')) sawUnread = true;
        }
      }
      expect(sawUnread, isTrue, reason: '63 not in any visible chip text');
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    });
  }
}
