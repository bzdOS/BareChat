// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Long words must not be answered by shrinking them: in the languages whose
// words run longest the chat list, the phone tabs and the reply quote draw
// their text at its own size, never under 11.
import 'dart:io';

import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_list.dart';
import 'package:barechat/barechat/ui/widgets/message_bubble.dart';
import 'package:barechat/barechat/ui/widgets/shell_nav.dart';
import 'package:barechat/config/themes.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _locales = ['ru', 'de', 'fr', 'fi', 'en'];

Widget _themed(BuildContext context, Widget? child) => Theme(
  data: FluffyThemes.buildTheme(context, Brightness.light),
  child: child!,
);

Widget _app(String lang, Widget home, {double scale = 1}) => MaterialApp(
  locale: Locale(lang),
  localizationsDelegates: L10n.localizationsDelegates,
  supportedLocales: L10n.supportedLocales,
  builder: (context, child) => MediaQuery(
    data: MediaQuery.of(context).copyWith(
      textScaler: TextScaler.linear(scale),
    ),
    child: Builder(builder: (context) => _themed(context, child)),
  ),
  home: home,
);

Widget _list(String lang) => MaterialApp.router(
  locale: Locale(lang),
  localizationsDelegates: L10n.localizationsDelegates,
  supportedLocales: L10n.supportedLocales,
  builder: _themed,
  routerConfig: GoRouter(
    routes: [
      GoRoute(
        path: '/',
        builder: (c, s) => BCChatList(
          rooms: [
            for (var i = 0; i < 12; i++)
              BCRoom('!r$i:s.org', name: 'Room $i', hasNewMessages: true),
          ],
          isLoggedIn: true,
        ),
      ),
    ],
  ),
);

/// Every run of words under [within]: nothing squeezes it, and none of
/// [atLeast11] is drawn smaller than 11.
void _expectOwnSize(Finder within, {Finder? atLeast11}) {
  void walk(Finder root, void Function(RenderParagraph, String, double) check) {
    for (final e in find
        .descendant(of: root, matching: find.byType(RichText))
        .evaluate()) {
      final p = e.renderObject! as RenderParagraph;
      final text = p.text.toPlainText();
      // icon glyphs are one private-use character
      if (text.trim().length < 2) continue;
      // the horizontal axis: the largest of all three is 1 for any shrink
      check(p, text, p.getTransformTo(null).entry(0, 0));
    }
  }

  walk(within, (p, text, squeeze) {
    expect(squeeze, moreOrLessEquals(1), reason: '"$text" is scaled');
  });
  walk(atLeast11 ?? within, (p, text, squeeze) {
    final size = p.textScaler.scale(p.text.style!.fontSize!) * squeeze;
    expect(size, greaterThanOrEqualTo(11), reason: '"$text" at $size');
  });
}

void _expectWhole(Finder within) {
  for (final e in find
      .descendant(of: within, matching: find.byType(RichText))
      .evaluate()) {
    final p = e.renderObject! as RenderParagraph;
    expect(p.didExceedMaxLines, isFalse, reason: p.text.toPlainText());
    expect(
      p.size.width,
      greaterThanOrEqualTo(p.getMaxIntrinsicWidth(double.infinity) - 0.5),
      reason: '"${p.text.toPlainText()}" is cut',
    );
  }
}

void _window(WidgetTester tester, double width) {
  tester.view.physicalSize = Size(width, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

Future<void> _settle(WidgetTester tester) async {
  await tester.pumpAndSettle();
  // a locale other than the first is loaded on demand
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 300)),
  );
  await tester.pumpAndSettle();
}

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
    final inter = FontLoader('Inter');
    for (final f in Directory('assets/fonts/Inter').listSync()) {
      if (f.path.endsWith('.ttf')) {
        inter.addFont(
          Future.value(ByteData.sublistView(File(f.path).readAsBytesSync())),
        );
      }
    }
    await inter.load();
    for (final lang in _locales) {
      await L10n.delegate.load(Locale(lang));
    }
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({
      'whats_new_seen_version': 'test-version',
    });
    await AppState().setRoomListFilter(BCChatFilter.all.name);
    await AppState().setManualOrder(false);
  });

  for (final lang in _locales) {
    testWidgets('chat list 290 wide, $lang: chips and header at full size', (
      tester,
    ) async {
      _window(tester, 290);
      await tester.pumpWidget(_list(lang));
      await _settle(tester);
      expect(tester.takeException(), isNull);
      final chips = find.byType(FilterChip);
      expect(chips, findsNWidgets(2));
      _expectOwnSize(find.byType(BCChatList), atLeast11: chips.first);
      _expectOwnSize(chips.last);
      _expectOwnSize(find.byType(AppBar));
      final l10n = L10n.of(tester.element(chips.first));
      expect(find.text(l10n.all), findsOneWidget);
      expect(find.text('${l10n.unread} (12)'), findsOneWidget);
      _expectWhole(chips.first);
      _expectWhole(chips.last);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    for (final scale in [1.0, 1.3, 2.0]) {
      testWidgets('phone tabs 320 wide, $lang, text x$scale', (tester) async {
        _window(tester, 320);
        await tester.pumpWidget(
          _app(
            lang,
            Scaffold(
              bottomNavigationBar: ShellTabBar(
                current: ShellTab.settings,
                onSelect: (_) {},
              ),
            ),
            scale: scale,
          ),
        );
        await _settle(tester);
        expect(tester.takeException(), isNull);
        _expectOwnSize(find.byType(ShellTabBar));
        _expectWhole(find.byType(ShellTabBar));
        final bar = tester.getRect(find.byType(ShellTabBar));
        for (final e in find
            .descendant(
              of: find.byType(ShellTabBar),
              matching: find.byType(RichText),
            )
            .evaluate()) {
          expect(
            tester.getRect(find.byWidget(e.widget)).bottom,
            lessThanOrEqualTo(bar.bottom),
          );
        }
      });
    }

    testWidgets('narrow reply quote, $lang: header at full size', (
      tester,
    ) async {
      _window(tester, 260);
      final events = {
        'orig': BCEvent(
          'orig',
          senderId: '@anna:example.org',
          messageType: 'm.text',
          eventType: 'm.room.message',
          body: 'quoted text',
          originServerTs: 1700000000000,
        ),
      };
      await tester.pumpWidget(
        _app(
          lang,
          Scaffold(
            body: BCMessageBubble(
              event: BCEvent(
                'rep',
                senderId: '@ilya:example.org',
                messageType: 'm.text',
                eventType: 'm.room.message',
                body: 'my reply',
                originServerTs: 1700000100000,
                content: {
                  'body': 'my reply',
                  'm.relates_to': {
                    'm.in_reply_to': {'event_id': 'orig'},
                  },
                },
              ),
              roomId: '!r:example.org',
              outgoing: false,
              reactions: const [],
              resolveMxc: (s) => s,
              onReact: (_) {},
              onDelete: () {},
              lookupEvent: (id) => events[id],
              memberNames: const {
                '@anna:example.org': 'Анна Соколова-Никольская-Ростовцева',
              },
            ),
          ),
          scale: 1.3,
        ),
      );
      await _settle(tester);
      expect(tester.takeException(), isNull);
      _expectOwnSize(
        find.byType(BCMessageBubble),
        atLeast11: find.text('quoted text'),
      );
    });
  }

  testWidgets('no room for the word: the chip keeps its number and name', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    _window(tester, 230);
    await tester.pumpWidget(_list('ru'));
    await _settle(tester);
    expect(tester.takeException(), isNull);
    final unread = find.byType(FilterChip).last;
    _expectWhole(unread);
    _expectOwnSize(unread);
    expect(
      find.descendant(of: unread, matching: find.text('12')),
      findsOneWidget,
    );
    expect(
      find.bySemanticsLabel(RegExp('Непрочитанные \\(12\\)')),
      findsOneWidget,
    );
    expect(
      find.byWidgetPredicate(
        (w) =>
            w is Tooltip &&
            (w.message ?? '').startsWith('Непрочитанные (12). '),
      ),
      findsOneWidget,
    );
    await tester.pumpWidget(const SizedBox.shrink());
    semantics.dispose();
  });
}
