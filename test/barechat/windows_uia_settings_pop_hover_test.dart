// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Windows scenario "settings" -> "unread_before_restart": the wide shell
// (rail + chat list + open chat) pushes settings from the chat-list overflow
// menu, pops it with the back button, and the mouse then rests on the rail's
// new-chat button until its tooltip shows. The AXTree spy
// (support/semantics_update_spy.dart) must report no violation at any step.
import 'dart:async';

import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/ui/app_settings_page.dart' show BCAppSettings;
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_list.dart' show BCChatFilter;
import 'package:barechat/barechat/ui/generated/keys.g.dart' show AppShellKeys;
import 'package:barechat/barechat/ui/widgets/shell_frame.dart';
import 'package:barechat/config/routes.dart';
import 'package:barechat/config/setting_keys.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart' show ChatKeys;
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:flutter/services.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:record_platform_interface/record_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'b3_chat_view_harness.dart';
import 'support/semantics_update_spy.dart';

class _Backend extends B3ChatBackend {
  @override
  bool get isLoggedIn => true;
  @override
  Future<List<BCRoom>> getRooms() async => const [];
}

BCEvent _msg(String id, String body, int ts) => BCEvent(
  id,
  senderId: '@bob:localhost',
  senderName: 'Bob',
  body: body,
  messageType: 'm.text',
  eventType: 'm.room.message',
  originServerTs: ts,
);

void main() {
  final spy = SpyTestBinding.ensureInitialized();

  setUpAll(() {
    PackageInfo.setMockInitialValues(
      appName: 'BareChat',
      packageName: 'chat.barechat.barechat',
      version: 'test-version',
      buildNumber: '1',
      buildSignature: '',
    );
  });

  Future<void> run(
    WidgetTester tester, {
    required bool settingsRoundTrip,
    required bool hover,
    String settingsPath = 'menu',
  }) async {
    final handle = tester.ensureSemantics();
    SharedPreferences.setMockInitialValues({
      'whats_new_seen_version': 'test-version',
    });
    await AppSettings.init(loadWebConfigFile: false);
    await AppState().setRoomListFilter(BCChatFilter.all.name);
    RecordPlatform.instance = B3NoopRecordPlatform();
    BareChatBackend.injectTestBackend(_Backend());
    addTearDown(BareChatBackend.resetBackend);
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final now = DateTime.now().millisecondsSinceEpoch;
    BareChatBackend().syncStoreForTest.merge([
      BCRoom(
        '!r:localhost',
        name: 'scn-room',
        memberCount: 2,
        latestEvent: _msg(r'$a', 'first', now),
        latestEventTime: now,
      ),
    ]);
    final router = GoRouter(
      routes: AppRoutes.routes,
      initialLocation: '/bc/rooms',
    );
    await tester.pumpWidget(
      MaterialApp.router(
        locale: const Locale('en'),
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        routerConfig: router,
      ),
    );
    Future<void> settle([int n = 10]) async {
      for (var i = 0; i < n; i++) {
        await tester.pump(const Duration(milliseconds: 120));
      }
    }

    await settle();
    expect(find.byType(ShellFrame), findsOneWidget);
    await tester.tap(find.text('scn-room').first);
    await settle();
    final log = <String>[];
    final mouse = TestPointer(3, PointerDeviceKind.mouse);
    int mark() => spy.model.violations.length;
    void step(String name, int from) {
      final v = spy.model.violations.sublist(from);
      log.add('$name: ${v.length} violations');
      for (final x in v) {
        log.add('  $x');
      }
    }

    final start = mark();
    if (settingsPath == 'roomBack') {
      // Scenario step "chat -> back to the list". Beside the list there is no
      // back control; Esc in the composer closes the chat.
      final m = mark();
      await tester.tap(find.byKey(ChatKeys.chatComposerField).first);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await settle(15);
      step('chat back to rooms (Esc)', m);
      expect(find.byType(ShellFrame), findsOneWidget);
      expect(find.byType(BCChatView), findsNothing);
    } else if (settingsRoundTrip && settingsPath == 'app') {
      var m = mark();
      unawaited(router.push('/bc/settings/app'));
      await settle(15);
      step('push app settings', m);
      expect(find.byType(BCAppSettings), findsOneWidget);
      m = mark();
      final back = find.descendant(
        of: find.byType(AppBar),
        matching: find.byType(IconButton),
      );
      expect(back, findsWidgets);
      final bc = tester.getCenter(back.first);
      await tester.sendEventToBinding(mouse.hover(bc));
      await tester.pump(const Duration(milliseconds: 700));
      await tester.sendEventToBinding(mouse.down(bc));
      await tester.sendEventToBinding(mouse.up());
      await settle(15);
      step('pop app settings (button at $bc)', m);
      expect(find.byType(ShellFrame), findsOneWidget);
    } else if (settingsRoundTrip) {
      var m = mark();
      final more = find.byTooltip('More');
      final mc = tester.getCenter(more.first);
      await tester.sendEventToBinding(mouse.hover(mc));
      await tester.pump(const Duration(milliseconds: 700));
      await tester.sendEventToBinding(mouse.down(mc));
      await tester.sendEventToBinding(mouse.up());
      await settle(6);
      final item = find.byWidgetPredicate(
        (w) => w is PopupMenuItem<String> && w.value == 'settings',
      );
      expect(item, findsOneWidget);
      final ic = tester.getCenter(item);
      await tester.sendEventToBinding(mouse.hover(ic));
      await tester.sendEventToBinding(mouse.down(ic));
      await tester.sendEventToBinding(mouse.up());
      await settle(15);
      step('push settings', m);
      expect(find.text('Settings'), findsWidgets);
      m = mark();
      final back = find.descendant(
        of: find.byType(AppBar),
        matching: find.byType(IconButton),
      );
      expect(
        back,
        findsWidgets,
        reason: 'settings has a leading close/back button',
      );
      final bc = tester.getCenter(back.first);
      await tester.sendEventToBinding(mouse.hover(bc));
      await tester.pump(const Duration(milliseconds: 700));
      await tester.sendEventToBinding(mouse.down(bc));
      await tester.sendEventToBinding(mouse.up());
      await settle(15);
      step('pop (back button at $bc)', m);
      expect(find.byType(ShellFrame), findsOneWidget);
    }
    if (hover) {
      final m = mark();
      final nc = find.byKey(AppShellKeys.railNewChat);
      expect(nc, findsOneWidget);
      await tester.sendEventToBinding(mouse.hover(tester.getCenter(nc)));
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pumpAndSettle();
      expect(
        find.text('New DM'),
        findsWidgets,
        reason: 'the hover tooltip must show, else the test proves nothing',
      );
      step('hover rail new chat', m);
    }
    // ignore: avoid_print
    print(
      'SPY settingsRoundTrip=$settingsRoundTrip hover=$hover\n${log.join('\n')}',
    );
    // Popping /bc/settings moves the route's full-window wrapper node from
    // the popped page's parent to the root. The engine first removes a
    // reparented node from its old parent, which destroys the node AND its
    // committed subtree (ax_tree.cc DeleteOldChildren); descendants that are
    // not re-sent stay pending, Unserialize fails and the Windows tree
    // collapses to a few nodes. That is rule LOSS of the spy model.
    final all = spy.model.violations
        .sublist(start)
        .where(
          (v) =>
              v.rule == 'REACH' ||
              v.rule == 'R1' ||
              v.rule == 'R3' ||
              v.rule == 'LOSS',
        );
    expect(all.map((v) => v.toString()).toList(), isEmpty);
    await tester.pumpWidget(const SizedBox());
    BareChatBackend.resetBackend();
    handle.dispose();
  }

  testWidgets(
    'wide shell: settings round trip then hover on new chat',
    (tester) => run(tester, settingsRoundTrip: true, hover: true),
  );
  testWidgets(
    'wide shell: hover on new chat only',
    (tester) => run(tester, settingsRoundTrip: false, hover: true),
  );
  testWidgets(
    'wide shell: app settings round trip then hover on new chat',
    (tester) =>
        run(tester, settingsRoundTrip: true, hover: true, settingsPath: 'app'),
  );
  testWidgets(
    'wide shell: open chat then back to the room list',
    (tester) => run(
      tester,
      settingsRoundTrip: false,
      hover: false,
      settingsPath: 'roomBack',
    ),
  );
  testWidgets(
    'wide shell: settings round trip only',
    (tester) => run(tester, settingsRoundTrip: true, hover: false),
  );
}
