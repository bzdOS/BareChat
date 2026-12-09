// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// The room chat's bubble and the agent chat's bubble draw from one shape:
// corner radius with the tail corner, inset, width limit, shadow.
import 'dart:convert';

import 'package:barechat/barechat/agent/domain/agent_client.dart';
import 'package:barechat/barechat/agent/domain/agent_store.dart';
import 'package:barechat/barechat/agent/ui/agent_chat_view.dart';
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/generated/settings.g.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart' show AgentChatKeys;
import 'package:barechat/barechat/ui/widgets/bubble_shape.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'agent_fake_core.dart';

class _MemSecure extends FlutterSecureStorage {
  _MemSecure();
  final m = <String, String>{'agent_api_key_v1': 'sk-test-fake'};
  @override
  Future<String?> read({required String key, dynamic iOptions, dynamic aOptions, dynamic lOptions, dynamic webOptions, dynamic mOptions, dynamic wOptions}) async => m[key];
}

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await AppState().setDouble(SettingKeys.bubbleRadius, 0);
    await AppState().setBool(SettingKeys.compactMode, false);
  });

  test('radius is 12 when the setting is unset and the setting when it is set', () async {
    expect(bubbleRadius(), 12.0);
    await AppState().setDouble(SettingKeys.bubbleRadius, 20);
    expect(bubbleRadius(), 20.0);
  });

  test('the tail corner is small on the sender\'s side: right for outgoing, left for incoming', () {
    final out = bubbleCorners(outgoing: true, radius: 12);
    expect(out.bottomRight, const Radius.circular(2));
    expect(out.bottomLeft, const Radius.circular(12));
    expect(out.topLeft, const Radius.circular(12));
    final inc = bubbleCorners(outgoing: false, radius: 12);
    expect(inc.bottomLeft, const Radius.circular(2));
    expect(inc.bottomRight, const Radius.circular(12));
  });

  test('inset is 12, and 6 in compact mode', () async {
    expect(bubbleInset(), 12.0);
    await AppState().setBool(SettingKeys.compactMode, true);
    expect(bubbleInset(), 6.0);
  });

  testWidgets('an agent chat bubble has the room bubble\'s shape, width limit and shadow', (t) async {
    await AppState().setDouble(SettingKeys.bubbleRadius, 18);
    t.view.physicalSize = const Size(800, 600);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final client = AgentClient(fakeCore(MockClient((_) async => http.Response(
      jsonEncode({'content': [{'type': 'text', 'text': 'reply text'}]}), 200))));
    await t.pumpWidget(MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      home: AgentChatView(client: client, store: AgentStore(secure: _MemSecure())),
    ));
    await t.pumpAndSettle();
    await t.enterText(find.byKey(AgentChatKeys.agentInput), 'my words');
    await t.pump();
    await t.tap(find.byKey(AgentChatKeys.agentSend));
    await t.pumpAndSettle();

    BoxDecoration decorationOf(String text) {
      final box = find.ancestor(of: find.text(text), matching: find.byType(Container)).evaluate()
          .map((e) => e.widget as Container)
          .firstWhere((c) => c.decoration is BoxDecoration && (c.decoration as BoxDecoration).borderRadius != null);
      return box.decoration! as BoxDecoration;
    }

    final mine = decorationOf('my words');
    expect(mine.borderRadius, bubbleCorners(outgoing: true, radius: 18));
    expect(mine.boxShadow, bubbleShadow);
    final theirs = decorationOf('reply text');
    expect(theirs.borderRadius, bubbleCorners(outgoing: false, radius: 18));
    expect(theirs.boxShadow, bubbleShadow);

    final width = t.getSize(find.ancestor(of: find.text('my words'), matching: find.byType(Container)).first).width;
    expect(width, lessThanOrEqualTo(bubbleMaxWidth(t.element(find.byType(AgentChatView)))));
  });
}
