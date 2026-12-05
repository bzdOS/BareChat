// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Every entry of the room options menu must carry its visible title as the
// label of its own semantics node (screen readers, MSAA on Windows).
// Original header: the room options (overflow) menu as the tree sees it. The Windows scenario finds the "Room Settings" entry by its
// AutomationId (chat.menu-room-settings) or, failing that, by an accessible
// name equal to l10n roomSettingsTitle. The entry sits in a Tooltip whose message
// is merged into the node, so its name alone is not the title.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/config/setting_keys.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'b3_chat_view_harness.dart';

void main() {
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
    await AppSettings.init(loadWebConfigFile: false);
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({
      'whats_new_seen_version': 'test-version',
    });
  });

  String dump(SemanticsNode n) {
    final d = n.getSemanticsData();
    return 'id="${d.identifier}" label="${d.label}" tooltip="${d.tooltip}" '
        'value="${d.value}" flags=${[
      for (final f in SemanticsFlag.values)
        // ignore: deprecated_member_use
        if (d.hasFlag(f)) f.toString().split('.').last
    ]} actions=${[
      for (final a in SemanticsAction.values)
        if (d.hasAction(a)) a.toString().split('.').last
    ]}';
  }

  testWidgets('room options menu: every entry has its own named node',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    BareChatBackend.injectTestBackend(B3ChatBackend());
    addTearDown(BareChatBackend.resetBackend);
    final handle = tester.ensureSemantics();
    final router = GoRouter(
      initialLocation: '/bc/rooms/!r:localhost',
      routes: [
        GoRoute(
          path: '/bc/rooms/:roomid',
          builder: (context, state) =>
              BCChatView(roomId: state.pathParameters['roomid']!),
        ),
      ],
    );
    await tester.pumpWidget(MaterialApp.router(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      routerConfig: router,
    ));
    for (var i = 0; i < 15; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }
    final l10n = L10n.of(tester.element(find.byType(BCChatView)));
    await tester.tap(find.byTooltip(l10n.chatViewRoomOptionsTooltip));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }
    final items = find.byType(PopupMenuItem<String>);
    expect(items, findsWidgets);
    final unnamed = <String>[];
    final ids = <int, String>{};
    final duplicates = <String>[];
    var checked = 0;
    for (final e in items.evaluate()) {
      final w = e.widget as PopupMenuItem<String>;
      // The visible title: the Text inside the entry's ListTile.
      final title = find
          .descendant(
              of: find.byElementPredicate((x) => x == e),
              matching: find.byType(Text))
          .evaluate()
          .map((t) => (t.widget as Text).data ?? '')
          .where((s) => s.isNotEmpty)
          .first;
      final n = tester.getSemantics(find.byElementPredicate((x) => x == e));
      final d = n.getSemanticsData();
      // ignore: avoid_print
      print('ENTRY ${w.value} title="$title": ${dump(n)}');
      checked++;
      if (d.label.isEmpty || !d.label.contains(title)) {
        unnamed.add('${w.value} (label="${d.label}", title="$title")');
      }
      final prev = ids[n.id];
      if (prev != null) duplicates.add('${w.value} shares node with $prev');
      ids[n.id] = '${w.value}';
      if (w.value == 'room_settings') {
        expect(d.identifier, 'chat.menu-room-settings');
      }
    }
    expect(checked, greaterThan(10));
    expect(duplicates, isEmpty);
    expect(unnamed, isEmpty, reason: 'entries without their title as label');
    handle.dispose();
  });
}
