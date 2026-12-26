// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Where a matrix.to link pressed in a message goes: a user and a room we have
// open inside, another room goes to the browser; the same from the text, the
// formatted body and the link card.
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/generated/settings.g.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/widgets/message_bubble.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher_platform_interface/link.dart';
import 'package:url_launcher_platform_interface/url_launcher_platform_interface.dart';

import 'support/finders.g.dart';

class _Backend implements MatrixBackend {
  @override
  String? get userId => '@me:s';
  @override
  String? getAccessTokenSync() => null;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Launcher extends UrlLauncherPlatform {
  final List<String> opened = [];
  @override
  LinkDelegate? get linkDelegate => null;
  @override
  Future<bool> canLaunch(String url) async => true;
  @override
  Future<bool> launchUrl(String url, LaunchOptions options) async {
    opened.add(url);
    return true;
  }
}

/// What is written on the screen with [words] in it, or as [words] exactly.
Finder _written(String words, {bool exactly = false}) => find.byWidgetPredicate(
  (w) =>
      w is RichText &&
      (exactly
          ? w.text.toPlainText() == words
          : w.text.toPlainText().contains(words)),
);

/// How a message carries its link.
enum _As { text, formatted, card }

void main() {
  late _Launcher launcher;
  late GoRouter router;
  final jumped = <String>[];

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    launcher = _Launcher();
    UrlLauncherPlatform.instance = launcher;
    jumped.clear();
    BareChatBackend.injectTestBackend(_Backend());
    BareChatBackend().syncStoreForTest.merge([
      BCRoom('!here:s', name: 'here', canonicalAlias: '#here:s'),
      BCRoom('!a:s', name: 'a', canonicalAlias: '#a:s'),
    ]);
    addTearDown(BareChatBackend.resetBackend);
  });

  Future<void> press(WidgetTester tester, String link, _As as) async {
    if (as == _As.card) {
      await AppState().setBool(SettingKeys.linkPreviews, false);
      addTearDown(() => AppState().setBool(SettingKeys.linkPreviews, true));
    }
    final bubble = BCMessageBubble(
      event: BCEvent(
        r'$m',
        senderId: '@alice:s',
        senderName: 'Alice',
        body: as == _As.formatted ? 'there' : link,
        messageType: 'm.text',
        eventType: 'm.room.message',
        formattedBody: as == _As.formatted ? '<a href="$link">there</a>' : null,
        originServerTs: DateTime.now().millisecondsSinceEpoch,
      ),
      roomId: '!here:s',
      outgoing: false,
      canRedactOthers: false,
      reactions: const [],
      resolveMxc: (s) => s,
      onReact: (_) {},
      onDelete: () {},
      onJumpToEvent: jumped.add,
    );
    router = GoRouter(
      routes: [
        GoRoute(
          path: '/',
          builder: (_, _) => Scaffold(body: ListView(children: [bubble])),
        ),
        GoRoute(path: '/bc/rooms/:roomid', builder: (_, _) => const Scaffold()),
      ],
    );
    await tester.pumpWidget(
      MaterialApp.router(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        routerConfig: router,
      ),
    );
    await tester.pumpAndSettle();
    final Finder target;
    if (as == _As.card) {
      // "Show preview" first, then the card it reveals
      await tester.tap(_written('matrix.to').last);
      await tester.pumpAndSettle();
      target = _written('matrix.to', exactly: true).last;
    } else if (as == _As.formatted) {
      target = _written('there').last;
    } else {
      target = _written(link).last;
    }
    if (as == _As.formatted) {
      await tester.tapAt(tester.getTopLeft(target) + const Offset(4, 4));
    } else {
      await tester.tap(target);
    }
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
  }

  String at() => router.routerDelegate.currentConfiguration.uri.toString();
  Finder profile() => DialogFinders.linkUserMessage;

  for (final as in _As.values) {
    testWidgets('${as.name}: a user opens their profile', (tester) async {
      final handle = tester.ensureSemantics();
      await press(tester, 'https://matrix.to/#/@bob:s', as);
      expect(profile(), findsOneWidget);
      expect(launcher.opened, isEmpty);
      handle.dispose();
    });

    testWidgets('${as.name}: an alias of a room we have opens the chat', (
      tester,
    ) async {
      await press(tester, 'https://matrix.to/#/#a:s', as);
      expect(at(), '/bc/rooms/!a%3As');
      expect(launcher.opened, isEmpty);
    });

    testWidgets('${as.name}: a room we do not have goes to the browser', (
      tester,
    ) async {
      await press(tester, 'https://matrix.to/#/#far:s', as);
      expect(launcher.opened, ['https://matrix.to/#/%23far:s']);
      expect(at(), '/');
    });
  }

  testWidgets('an alias with an event opens the chat at it', (tester) async {
    await press(tester, r'https://matrix.to/#/#a:s/$e', _As.text);
    expect(at(), '/bc/rooms/!a%3As?event=%24e');
  });

  testWidgets('an alias of this room with an event jumps in place', (
    tester,
  ) async {
    await press(tester, r'https://matrix.to/#/#here:s/$e', _As.text);
    expect(jumped, [r'$e']);
    expect(at(), '/');
  });

  testWidgets('a room id we do not have goes to the browser', (tester) async {
    await press(tester, 'https://matrix.to/#/!far:s', _As.formatted);
    expect(launcher.opened, ['https://matrix.to/#/!far:s']);
  });

  testWidgets(
    'a matrix: link to a user in a formatted body opens the profile',
    (tester) async {
      final handle = tester.ensureSemantics();
      await press(tester, 'matrix:u/bob:s', _As.formatted);
      expect(profile(), findsOneWidget);
      handle.dispose();
    },
  );
}
