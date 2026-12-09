// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// The agent chat types in the room chat's own composer (BCInputBar), reduced
// to the field and Send: an agent takes text, not files, voice, stickers or
// timers. The agent's test keys and automation ids stay on the field and Send.
import 'dart:async';
import 'dart:convert';

import 'package:barechat/barechat/agent/domain/agent_client.dart';
import 'package:barechat/barechat/agent/domain/agent_store.dart';
import 'package:barechat/barechat/agent/ui/agent_chat_view.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart'
    show AgentChatIds, AgentChatKeys, ChatIds, ChatKeys;
import 'package:barechat/barechat/ui/widgets/chat_input.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'agent_fake_core.dart';

class _MemSecure extends FlutterSecureStorage {
  _MemSecure();
  final m = <String, String>{};
  @override
  Future<String?> read({required String key, dynamic iOptions, dynamic aOptions, dynamic lOptions, dynamic webOptions, dynamic mOptions, dynamic wOptions}) async => m[key];
  @override
  Future<void> write({required String key, required String? value, dynamic iOptions, dynamic aOptions, dynamic lOptions, dynamic webOptions, dynamic mOptions, dynamic wOptions}) async {
    m[key] = value!;
  }
  @override
  Future<void> delete({required String key, dynamic iOptions, dynamic aOptions, dynamic lOptions, dynamic webOptions, dynamic mOptions, dynamic wOptions}) async {
    m.remove(key);
  }
}

http.Response _reply(String text) => http.Response(
  jsonEncode({
    'content': [
      {'type': 'text', 'text': text},
    ],
  }),
  200,
);

Widget _app(Widget home) => MaterialApp(
  localizationsDelegates: L10n.localizationsDelegates,
  supportedLocales: L10n.supportedLocales,
  home: home,
);

Future<void> _open(WidgetTester t, Future<http.Response> Function(http.Request) h) async {
  final store = AgentStore(secure: _MemSecure()..m['agent_api_key_v1'] = 'sk-test-fake');
  await t.pumpWidget(_app(AgentChatView(client: AgentClient(fakeCore(MockClient(h))), store: store)));
  await t.pumpAndSettle();
}

bool _sendIsDisabled(WidgetTester t) =>
    t.widget<IconButton>(find.byKey(AgentChatKeys.agentSend)).onPressed == null;

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('the agent chat uses the room composer with the field and Send only', (t) async {
    await _open(t, (_) async => _reply('ok'));
    expect(find.byType(BCInputBar), findsOneWidget);
    expect(find.byType(TextField), findsOneWidget);
    expect(find.byKey(AgentChatKeys.agentSend), findsOneWidget);
    // Nothing an agent cannot take: attach, emoji/stickers, formatting, voice
    // (the last test shows the room composer does carry each of these).
    expect(find.byKey(ChatKeys.chatComposerAttachFile), findsNothing);
    expect(find.bySemanticsIdentifier(ChatIds.chatComposerEmojiStickers), findsNothing);
    expect(find.byTooltip('Formatting'), findsNothing);
    expect(find.byTooltip('Record voice message'), findsNothing);
    expect(find.byKey(ChatKeys.chatSendButton), findsNothing, reason: 'Send carries the agent key, not the room one');
    // One field, one Send: no other button in the composer.
    expect(find.descendant(of: find.byType(BCInputBar), matching: find.byType(IconButton)), findsOneWidget);
  });

  testWidgets('keys and automation ids of the field and Send are the agent\'s own', (t) async {
    await _open(t, (_) async => _reply('ok'));
    expect(find.byKey(AgentChatKeys.agentInput), findsOneWidget);
    expect(find.byKey(AgentChatKeys.agentSend), findsOneWidget);
    expect(find.bySemanticsIdentifier(AgentChatIds.agentInput), findsOneWidget);
    expect(find.bySemanticsIdentifier(AgentChatIds.agentSend), findsOneWidget);
  });

  testWidgets('placeholder is the agent hint, not the room one', (t) async {
    await _open(t, (_) async => _reply('ok'));
    expect(find.text('Message the agent'), findsOneWidget);
    expect(find.text('Message...'), findsNothing);
  });

  testWidgets('Send is off for an empty field and on once there is text', (t) async {
    await _open(t, (_) async => _reply('ok'));
    expect(_sendIsDisabled(t), isTrue);
    await t.enterText(find.byKey(AgentChatKeys.agentInput), 'hi');
    await t.pump();
    expect(_sendIsDisabled(t), isFalse);
    await t.enterText(find.byKey(AgentChatKeys.agentInput), '   ');
    await t.pump();
    expect(_sendIsDisabled(t), isTrue);
  });

  testWidgets('Enter sends, as in the room chat; Shift+Enter makes a new line and sends nothing', (t) async {
    var calls = 0;
    await _open(t, (_) async {
      calls++;
      return _reply('answer');
    });
    await t.tap(find.byKey(AgentChatKeys.agentInput));
    await t.enterText(find.byKey(AgentChatKeys.agentInput), 'one');
    await t.pump();
    await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await t.pump();
    expect(calls, 0);
    expect(t.widget<TextField>(find.byType(TextField)).controller!.text, 'one\n');
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await t.pumpAndSettle();
    expect(calls, 1);
    expect(find.text('answer'), findsOneWidget);
    expect(t.widget<TextField>(find.byType(TextField)).controller!.text, isEmpty);
  });

  testWidgets('Send is off while a reply is being written', (t) async {
    final gate = Completer<http.Response>();
    await _open(t, (_) => gate.future);
    await t.enterText(find.byKey(AgentChatKeys.agentInput), 'hello');
    await t.pump();
    await t.tap(find.byKey(AgentChatKeys.agentSend));
    await t.pump();
    await t.enterText(find.byKey(AgentChatKeys.agentInput), 'second');
    await t.pump();
    expect(_sendIsDisabled(t), isTrue);
    gate.complete(_reply('done'));
    await t.pumpAndSettle();
    expect(find.text('done'), findsOneWidget);
    expect(_sendIsDisabled(t), isFalse);
  });

  testWidgets('the room composer is unchanged: attach, emoji, formatting and voice are still there', (t) async {
    final c = TextEditingController();
    final f = FocusNode();
    addTearDown(() {
      c.dispose();
      f.dispose();
    });
    await t.pumpWidget(MaterialApp(home: Scaffold(body: BCInputBar(controller: c, focusNode: f, onSend: () {}, onPickMedia: () {}, onEmoji: () {}, onVoice: () {}))));
    await t.pump();
    expect(find.byKey(ChatKeys.chatComposerAttachFile), findsOneWidget);
    expect(find.bySemanticsIdentifier(ChatIds.chatComposerEmojiStickers), findsOneWidget);
    expect(find.byTooltip('Formatting'), findsWidgets);
    expect(find.byTooltip('Record voice message'), findsWidgets);
    expect(find.byKey(ChatKeys.chatSendButton), findsOneWidget);
    expect(find.text('Message...'), findsOneWidget);
  });

  test('a bar that is not text-only still needs the attach callback', () {
    final c = TextEditingController();
    final f = FocusNode();
    addTearDown(() {
      c.dispose();
      f.dispose();
    });
    expect(() => BCInputBar(controller: c, focusNode: f, onSend: () {}), throwsAssertionError);
  });
}
