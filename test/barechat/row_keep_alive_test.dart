// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// The pointer comes to a row, its tooltip opens, and the next frame moves that
// row off the screen. The row must be dropped, not kept without a layout: a
// kept one made every hit test of the list throw, and the list took no click,
// no wheel and no hover until its screen was closed.
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_list.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart' show ChatlistKeys;
import 'package:barechat/barechat/ui/widgets/first_frame_list.dart';
import 'package:barechat/barechat/ui/widgets/unkept_row.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _count = 80;

/// Recent, so that no row goes to the collapsed Inactive section.
final int _now = DateTime.now().millisecondsSinceEpoch;

/// [first] is the room at the top; the others follow by number.
List<BCRoom> _rooms({required int first}) => [
  for (var i = 0; i < _count; i++)
    BCRoom(
      '!r$i:l',
      name: 'Room $i',
      latestEventTime: _now - ((i - first) % _count) * 1000,
    ),
];

/// The mouse comes to [at]; the frame that follows is the caller's.
Future<TestGesture> _come(WidgetTester tester, Offset at) async {
  final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
  await mouse.addPointer(location: Offset.zero);
  await tester.pump();
  await mouse.moveTo(at);
  return mouse;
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
    await AppState().setRoomListFilter(BCChatFilter.all.name);
    await AppState().setManualOrder(false);
  });

  testWidgets('the chat list takes the mouse after the row under it moved away', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final rooms = ValueNotifier(_rooms(first: 0));
    addTearDown(rooms.dispose);
    final opened = <String>[];
    final router = GoRouter(
      routes: [
        GoRoute(
          path: '/',
          builder: (_, _) => ValueListenableBuilder(
            valueListenable: rooms,
            builder: (_, value, _) =>
                BCChatList(rooms: value, isLoggedIn: true),
          ),
        ),
        GoRoute(
          path: '/bc/rooms/:id',
          builder: (_, state) {
            opened.add(state.pathParameters['id']!);
            return const SizedBox();
          },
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

    final row = find.byKey(ChatlistKeys.roomTooltip('!r0:l'));
    final at = tester.getCenter(row);
    final mouse = await _come(tester, at);
    rooms.value = _rooms(first: 40);
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(row, findsNothing);

    await tester.pumpAndSettle();
    await tester.tapAt(at);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(opened, hasLength(1));
    await tester.pump(BCChatListState.dataMaxWait);
    await mouse.removePointer();
    semantics.dispose();
  });

  testWidgets('the timeline and a hand-ordered list take the mouse too', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    for (final byHand in [false, true]) {
      final order = ValueNotifier([for (var i = 0; i < _count; i++) i]);
      final tapped = <int>[];
      Widget row(int i) => Tooltip(
        message: 'about $i',
        child: ListTile(title: Text('row $i'), onTap: () => tapped.add(i)),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ValueListenableBuilder(
              valueListenable: order,
              builder: (_, value, _) => byHand
                  ? ReorderableListView(
                      buildDefaultDragHandles: false,
                      onReorderItem: (_, _) {},
                      children: [
                        for (final i in value)
                          BCUnkeptRow(key: ValueKey(i), child: row(i)),
                      ],
                    )
                  : BCFirstFrameList(
                      generation: 0,
                      cacheExtent: 300,
                      itemCount: value.length,
                      findChildIndexCallback: (key) =>
                          value.indexOf((key as ValueKey<int>).value),
                      itemBuilder: (_, i) => KeyedSubtree(
                        key: ValueKey(value[i]),
                        child: row(value[i]),
                      ),
                    ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final at = tester.getCenter(find.byKey(const ValueKey(0)));
      final mouse = await _come(tester, at);
      order.value = [for (var i = 1; i < _count; i++) i, 0];
      await tester.pump();
      expect(tester.takeException(), isNull, reason: 'byHand: $byHand');
      await tester.pumpAndSettle();
      await tester.tapAt(at);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: 'byHand: $byHand');
      expect(tapped, [1], reason: 'byHand: $byHand');
      await mouse.removePointer();
      await tester.pumpWidget(const SizedBox());
      order.dispose();
    }
    semantics.dispose();
  });
}
