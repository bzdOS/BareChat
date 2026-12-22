// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Chat list filter chips: one non-wrapping row, list starts right below it,
// every BCChatFilter stays reachable (UX242 item 1).
import 'package:barechat/barechat/agent/hub/hub_list_row.dart';
import 'package:barechat/barechat/agent/domain/agent_store.dart';
import 'package:barechat/barechat/agent/ui/agent_list_entry.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart';
import 'package:barechat/barechat/ui/chat_list.dart';
import 'package:barechat/barechat/ui/widgets/chat_list_item.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// In-memory secure storage: the agent row shows nothing until its store has
/// answered, so the store must (no key: the add-a-key row).
class _MemSecure extends FlutterSecureStorage {
  _MemSecure();
  @override
  Future<String?> read({
    required String key,
    dynamic iOptions,
    dynamic aOptions,
    dynamic lOptions,
    dynamic webOptions,
    dynamic mOptions,
    dynamic wOptions,
  }) async => null;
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
    AgentStore.instance = AgentStore(secure: _MemSecure());
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({
      'whats_new_seen_version': 'test-version',
    });
    await AppState().setRoomListFilter(BCChatFilter.all.name);
    await AppState().setManualOrder(false);
  });

  Future<void> pump(
    WidgetTester tester,
    List<BCRoom> rooms, {
    Size size = const Size(1280, 900),
    Locale? locale,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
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
          builder: (c, s) => const Scaffold(body: Text('login')),
        ),
        GoRoute(
          path: '/bc/whatsnew',
          builder: (c, s) => const Scaffold(body: Text('whatsnew')),
        ),
      ],
    );
    await tester.pumpWidget(
      MaterialApp.router(
        locale: locale,
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        routerConfig: router,
      ),
    );
    await tester.pumpAndSettle();
  }

  final rooms = [
    BCRoom('!a:s.org', name: 'Alpha Room', isEncrypted: true),
    BCRoom('!b:s.org', name: 'Beta Room'),
  ];

  for (final size in const [Size(1280, 720), Size(400, 800)]) {
    final tag = '${size.width.toInt()}x${size.height.toInt()}';
    final more = find.byKey(ChatlistKeys.moreFilters);

    testWidgets('$tag: controls share one row, list starts right below', (
      tester,
    ) async {
      await pump(tester, rooms, size: size);
      final controls = [
        ...find.byType(FilterChip, skipOffstage: false).evaluate(),
        ...more.evaluate(),
      ];
      expect(controls.length, greaterThanOrEqualTo(3));
      final tops = {
        for (final e in controls)
          tester
              .getRect(find.byWidget(e.widget, skipOffstage: false))
              .center
              .dy
              .round(),
      };
      expect(tops.length, 1, reason: 'controls not on one line: $tops');
      for (final e in controls) {
        final r = tester.getRect(find.byWidget(e.widget, skipOffstage: false));
        expect(r.right, lessThanOrEqualTo(size.width), reason: '$r');
        expect(r.height, greaterThanOrEqualTo(40));
      }
      expect(tester.getSize(more).shortestSide, greaterThanOrEqualTo(48));
      final searchBottom = tester
          .getBottomLeft(find.byType(TextField).first)
          .dy;
      // In the plain list (filter All, no search) the agent row is the first
      // list row and counts as part of the list: it must start right below
      // the controls, the hub row and then the first room follow with no gap.
      final agent = find.byType(AgentListEntry);
      expect(agent, findsOneWidget);
      final agentTop = tester.getTopLeft(agent).dy;
      final agentBottom = tester.getBottomLeft(agent).dy;
      final hub = find.byType(HubListRow);
      expect(hub, findsOneWidget);
      final hubTop = tester.getTopLeft(hub).dy;
      final hubBottom = tester.getBottomLeft(hub).dy;
      expect(
        hubTop - agentBottom,
        inInclusiveRange(0, 8),
        reason: 'agent bottom $agentBottom, hub row top $hubTop',
      );
      expect(
        agentTop - searchBottom,
        lessThanOrEqualTo(64),
        reason: 'search bottom $searchBottom, agent row top $agentTop',
      );
      expect(agentTop, greaterThanOrEqualTo(searchBottom));
      final firstRow = tester.getTopLeft(find.byType(BCChatListItem).first).dy;
      expect(
        firstRow - hubBottom,
        inInclusiveRange(0, 8),
        reason: 'hub bottom $hubBottom, first room top $firstRow',
      );
    });

    testWidgets('$tag: every filter is reachable and selectable', (
      tester,
    ) async {
      await pump(tester, rooms, size: size);
      for (final f in BCChatFilter.values) {
        if (f == BCChatFilter.all || f == BCChatFilter.unread) {
          await tester.tap(find.byType(FilterChip).at(f.index));
        } else {
          await tester.tap(more);
          await tester.pumpAndSettle();
          final items = find.byType(CheckedPopupMenuItem<Object>);
          expect(items.evaluate().length, greaterThanOrEqualTo(8));
          final item = items.at(f.index - 2);
          expect(tester.getSize(item).height, greaterThanOrEqualTo(48));
          await tester.tap(item);
        }
        await tester.pumpAndSettle();
        expect(AppState().roomListFilter, f.name, reason: '$f');
      }
    });
  }
}
