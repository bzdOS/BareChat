// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-PLAT: chat list filter chips must expose a tap target of at least 48
// logical px in height (Material minimum).
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_list.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/date_symbol_data_local.dart';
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
    await initializeDateFormatting();
    SharedPreferences.setMockInitialValues({
      'whats_new_seen_version': 'test-version',
    });
    await BareChatBackend().init();
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({
      'whats_new_seen_version': 'test-version',
    });
    await AppState().setRoomListFilter(BCChatFilter.all.name);
    await AppState().setManualOrder(false);
  });

  BCRoom room(String id) => BCRoom(id, name: id);

  Widget chatList(List<BCRoom> rooms) {
    final router = GoRouter(
      initialLocation: '/',
      routes: [
        GoRoute(
          path: '/',
          builder: (context, state) =>
              BCChatList(rooms: rooms, isLoggedIn: true),
        ),
        GoRoute(
          path: '/bc/login',
          builder: (context, state) =>
              const Scaffold(body: Text('fake login screen')),
        ),
        GoRoute(
          path: '/bc/whatsnew',
          builder: (context, state) =>
              const Scaffold(body: Text('fake whatsnew screen')),
        ),
      ],
    );
    return MaterialApp.router(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      routerConfig: router,
    );
  }

  testWidgets('chat list filter chip tap target height >= 48', (tester) async {
    tester.view.physicalSize = const Size(800, 600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final rooms = List.generate(5, (i) => room('room-$i'));
    await tester.pumpWidget(chatList(rooms));
    await tester.pumpAndSettle();

    // Find a filter chip's semantics node by its label.
    final l10n = L10n.of(tester.element(find.byType(BCChatList)));
    final root = tester.binding.pipelineOwner.semanticsOwner!.rootSemanticsNode!;
    double? chipHeight;
    void walk(SemanticsNode n) {
      final d = n.getSemanticsData();
      final label = d.label ?? '';
      if (label.contains('Unread') || label.contains('Непрочитанные') ||
          label.contains('All')) {
        chipHeight ??= n.rect.height;
      }
      n.visitChildren((c) {
        walk(c);
        return true;
      });
    }
    walk(root);

    expect(chipHeight, isNotNull, reason: 'no filter chip semantics node found');
    expect(chipHeight!, greaterThanOrEqualTo(48.0),
        reason: 'filter chip height $chipHeight < 48');
  });
}
