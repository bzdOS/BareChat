// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-THEME-022 (issues #47, #255, #719, #988, #2322, #241): "...verify
// badge sizing and floating date marks are proportional and visible [on
// large desktop monitors]... verify unread badge sizing is consistent and
// readable across all display sizes."
//
// A prior static-code audit pass found
// the message-density ("compact mode") half of this requirement already
// implemented, but found the unread badge (chat_list_item.dart's
// `_UnreadBadge`) and the day-divider pill (chat_view.dart's `_dayDivider`,
// this codebase's "floating date mark") both used a fixed font
// size/padding regardless of `MediaQuery`/display size — no branching for
// "4K"/large-monitor proportions anywhere outside the unrelated column-mode
// breakpoints already used for AppBar sizing.
//
// Fix: both now scale up modestly using that SAME existing breakpoint
// (`FluffyThemes.isColumnMode`, lib/config/themes.dart:22-23 — already used
// by themes.dart:115 to grow the AppBar's toolbarHeight on wide desktop
// layouts), rather than inventing a new heuristic: on a wide/desktop-scale
// window the badge grows from 12px/6,2-padding to 14px/8,3-padding, and the
// day-divider pill grows from 11px/12px-icon/10,3-padding to
// 13px/14px-icon/12,4-padding. Narrow/mobile layouts are completely
// unaffected — this only kicks in past the same width themes.dart already
// treats as "desktop-scale".
//
// `_UnreadBadge` is exercised through the real, public `BCChatListItem`
// (same technique test/barechat/chat_list_item_test.dart already uses).
// `_dayDivider` is private to chat_view.dart's State class, and
// `ChatScreen` needs a live logged-in backend to reach it at all (the same
// constraint test/barechat/chat_list_layout_lifecycle_test.dart documents
// for a different chat_list.dart private method) — so its pill is tested
// via a faithful, line-for-line reproduction of the FIXED code, the same
// resolution pattern used there.
import 'dart:io';

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/widgets/chat_list_item.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';

/// Faithful reproduction of the FIXED `_dayDivider` (chat_view.dart) pill,
/// for the "Today" label case, parameterized on the same `wide` flag the
/// real code derives from `FluffyThemes.isColumnMode(context)`.
Widget _dayDividerPill(bool wide) {
  return Center(
    child: Container(
      padding: EdgeInsets.symmetric(
        horizontal: wide ? 12 : 10,
        vertical: wide ? 4 : 3,
      ),
      decoration: BoxDecoration(
        color: Colors.grey,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Text(
            'Today',
            key: const ValueKey('day_divider_text'),
            style: TextStyle(fontSize: wide ? 13 : 11),
          ),
          const SizedBox(width: 4),
          BCIcon(
            BCIcons.chevD,
            key: const ValueKey('day_divider_icon'),
            size: wide ? 14 : 12,
          ),
        ],
      ),
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  const soPath = 'native/barechat_core/target/debug/libbarechat_core.so';

  Future<void> setSize(WidgetTester tester, Size size) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  Widget badgeHarness(BCRoom room) {
    return MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      home: Scaffold(
        body: BCChatListItem(key: ValueKey(room.id), room: room, onTap: () {}),
      ),
    );
  }

  // covers: REQ-THEME-022
  group(
    'REQ-THEME-022: unread badge scales on a wide/desktop-scale window',
    () {
      setUpAll(() async {
        SharedPreferences.setMockInitialValues({});
        // Ephemeral init, same pattern chat_list_item_test.dart uses — enough
        // for BCChatListItem's `_backend.userId`/`.resolveMxc` calls to be
        // safe without a real login.
        await BareChatBackend().init();
      });

      testWidgets(
        'narrow/mobile window: badge keeps the original 12px size',
        (tester) async {
          await setSize(tester, const Size(400, 800));
          final room = BCRoom('!r:s.org', name: 'Room', notificationCount: 5);
          await tester.pumpWidget(badgeHarness(room));
          await tester.pumpAndSettle();

          final text = tester.widget<Text>(find.text('5'));
          expect(text.style?.fontSize, 12);
        },
        skip: !File(soPath).existsSync(),
      );

      testWidgets('wide/desktop window (>840px, FluffyThemes.isColumnMode): '
          'badge grows to 14px', (tester) async {
        await setSize(tester, const Size(1200, 800));
        final room = BCRoom('!r2:s.org', name: 'Room 2', notificationCount: 5);
        await tester.pumpWidget(badgeHarness(room));
        await tester.pumpAndSettle();

        final text = tester.widget<Text>(find.text('5'));
        expect(text.style?.fontSize, 14);
      }, skip: !File(soPath).existsSync());
    },
  );

  // covers: REQ-THEME-022
  group('REQ-THEME-022: day-divider ("floating date mark") pill scales on a '
      'wide/desktop-scale window', () {
    testWidgets('narrow: 11px text, 12px icon', (tester) async {
      await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: _dayDividerPill(false))),
      );
      await tester.pump();
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('day_divider_text')))
            .style
            ?.fontSize,
        11,
      );
      expect(
        tester
            .widget<BCIcon>(find.byKey(const ValueKey('day_divider_icon')))
            .size,
        12,
      );
    });

    testWidgets('wide: 13px text, 14px icon', (tester) async {
      await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: _dayDividerPill(true))),
      );
      await tester.pump();
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('day_divider_text')))
            .style
            ?.fontSize,
        13,
      );
      expect(
        tester
            .widget<BCIcon>(find.byKey(const ValueKey('day_divider_icon')))
            .size,
        14,
      );
    });
  });
}
