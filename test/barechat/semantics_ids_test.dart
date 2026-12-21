// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// The generated semantics ids the scenario runner reads must be present in the
// real semantics tree of the widgets they name.
import 'dart:ui' show SemanticsAction;

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_list.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/barechat/ui/login.dart';
import 'package:go_router/go_router.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart';
import 'package:barechat/barechat/ui/widgets/chat_input.dart' show BCInputBar;
import 'package:barechat/barechat/ui/widgets/chat_list_item.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await BareChatBackend().init();
  });

  testWidgets('chatlist.room-preview is the preview text node', (tester) async {
    final handle = tester.ensureSemantics();
    final room = BCRoom('!e:s.org', name: 'Empty', isDirectChat: true);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: Scaffold(
          body: BCChatListItem(room: room, onTap: () {}),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final finder = find.bySemanticsIdentifier(ChatlistIds.roomPreview);
    expect(finder, findsOneWidget);
    // The preview text is exposed by the identified semantics node's subtree;
    // assert by id (schema contract) and by the visible preview content.
    final node = tester.getSemantics(finder);
    final label = node.label;
    final hasPreview = label.contains('No messages yet') ||
        find.descendant(of: finder, matching: find.textContaining('No messages yet')).evaluate().isNotEmpty;
    expect(hasPreview, isTrue, reason: 'room-preview node should expose preview text, label=$label');
    handle.dispose();
  });

  testWidgets('chat.message-list and chat.message-bubble are in the tree', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    tester.view.physicalSize = const Size(800, 600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: const BCChatView(roomId: '!room:localhost'),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    await tester.enterText(
      find.descendant(
        of: find.byType(BCInputBar),
        matching: find.byType(TextField),
      ),
      'Hello',
    );
    await tester.pump();
    await tester.tap(find.byKey(ChatKeys.chatSendButton));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    while (tester.takeException() != null) {}

    final list = find.bySemanticsIdentifier(ChatIds.messageList);
    final bubble = find.bySemanticsIdentifier(ChatIds.messageBubble);
    expect(list, findsOneWidget);
    expect(bubble, findsOneWidget);
    final listRect = tester.getRect(list);
    final bubbleRect = tester.getRect(bubble);
    expect(listRect.size.isEmpty, isFalse);
    expect(listRect.contains(bubbleRect.center), isTrue);
    handle.dispose();
  });

  testWidgets('login.username is a text field and login.sign-in a button', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      const MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: BCLogin(),
      ),
    );
    await tester.pumpAndSettle();
    final user = find.bySemanticsIdentifier(LoginIds.username);
    expect(user, findsOneWidget);
    expect(
      tester.getSemantics(user).getSemanticsData().flagsCollection.isTextField,
      isTrue,
    );
    final signIn = find.bySemanticsIdentifier(LoginIds.signIn);
    expect(signIn, findsOneWidget);
    expect(
      tester.getSemantics(signIn).getSemanticsData().flagsCollection.isButton,
      isTrue,
    );
    handle.dispose();
  });

  testWidgets('chatlist.room-row is the tappable row', (tester) async {
    final handle = tester.ensureSemantics();
    final room = BCRoom('!e:s.org', name: 'Empty', isDirectChat: true);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: Scaffold(
          body: BCChatListItem(room: room, onTap: () {}),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final row = find.bySemanticsIdentifier(ChatlistIds.roomRow);
    expect(row, findsOneWidget);
    final node = tester.getSemantics(row);
    expect(node.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
    expect(node.getSemanticsData().flagsCollection.isButton, isTrue);
    handle.dispose();
  });

  testWidgets('chatlist.popup-room-options is the tappable new-room menu', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    tester.view.physicalSize = const Size(800, 600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final router = GoRouter(
      routes: [
        GoRoute(
          path: '/',
          builder: (c, s) => BCChatList(rooms: const [], isLoggedIn: true),
        ),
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
    final menu = find.bySemanticsIdentifier(ChatlistIds.popupRoomOptions);
    expect(menu, findsOneWidget);
    final node = tester.getSemantics(menu);
    expect(node.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
    expect(node.getSemanticsData().flagsCollection.isButton, isTrue);
    handle.dispose();
  });
}
