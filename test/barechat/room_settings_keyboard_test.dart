// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-THEME-019 (issue #3120): part of the broader "web app can be fully
// operated using only the keyboard" sweep. This pass's primary focus is
// lib/barechat/ui/room_settings.dart — the largest untouched file named by
// the prior pass's gap (4 bare `GestureDetector` call sites, none of which
// accept keyboard focus or Enter/Space activation). 3 of those 4 are
// converted to the same `Semantics(button: true, label: ...)` > `Material` >
// `InkWell` pattern already used across chat_view.dart/message_bubble.dart/
// etc. (`InkWell` is focusable and Enter/Space-activatable by default,
// unlike a bare `GestureDetector`); the 4th (`_memberAvatar`'s per-member
// long-press-to-copy-user-ID GestureDetector) is deliberately left
// unconverted — see that method's own doc comment in room_settings.dart for
// why (onLongPress-only, no onTap at all, same as message_bubble.dart's
// sender-name long-press).
//
// One of the 3 conversions is exercised here against the real, unmodified
// `BCRoomSettings` production widget: the avatar-tap-to-change target.
// `BCRoomSettings._load()` calls `_backend.getRoom(roomId)`, which for a
// room ID with no matching room resolves to `null` rather than throwing (no
// logged-in session needed to reach that — confirmed empirically pumping the
// real widget against `!doesnotexist:localhost`), so `_loading` still
// settles to `false` and the avatar/name/topic section of the ListView
// renders with empty defaults. That's enough to exercise the avatar-tap
// conversion for real. The other 2 conversions (room-alias-copy nested in
// the "Room ID" ListTile's subtitle, and the members-summary row that
// navigates to the member list) are each gated behind `_alias`/`_memberCount`
// state that only a real room with an alias and members would populate —
// `_backend.getMembers` throws for a nonexistent room and is caught
// (`_members` stays empty, `_memberCount` stays 0), so neither renders here.
// Those 2 are covered by a faithful reproduction of each fixed call site's
// exact widget shape instead, the same established pattern
// chat_view_header_keyboard_test.dart already uses for its own
// backend-state-gated conversions.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/ui/room_settings.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';

/// Records calls and returns null (as if the user dismissed the picker
/// without choosing anything) — enough to prove the avatar's onTap actually
/// fired via keyboard activation, without needing this test to also stand up
/// a working media-upload round trip against a real backend (same
/// "cancelled pick" shortcut theme_settings_wallpaper_test.dart's
/// _FakeImagePicker sibling class establishes for this exact plugin).
class _CountingCancelledImagePicker extends ImagePickerPlatform {
  int calls = 0;

  @override
  Future<XFile?> getImageFromSource({
    required ImageSource source,
    ImagePickerOptions options = const ImagePickerOptions(),
  }) async {
    calls++;
    return null;
  }
}

const _roomId = '!doesnotexist:localhost';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await BareChatBackend().init();
  });

  bool primaryFocusIsWithin(Finder subtreeRoot) {
    final primaryContext = FocusManager.instance.primaryFocus?.context;
    if (primaryContext == null) return false;
    return find
        .descendant(
          of: subtreeRoot,
          matching: find.byElementPredicate((e) => e == primaryContext),
        )
        .evaluate()
        .isNotEmpty;
  }

  Future<bool> tabUntilFocusedWithin(
    WidgetTester tester,
    Finder subtreeRoot, {
    int maxTabs = 40,
  }) async {
    for (var i = 0; i < maxTabs; i++) {
      if (primaryFocusIsWithin(subtreeRoot)) return true;
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
    }
    return primaryFocusIsWithin(subtreeRoot);
  }

  // covers: REQ-THEME-019
  group('REQ-THEME-019: real BCRoomSettings — avatar tap-to-change', () {
    testWidgets(
      'reachable via Tab and activatable via Space, invokes the image picker',
      (tester) async {
        final picker = _CountingCancelledImagePicker();
        ImagePickerPlatform.instance = picker;

        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            home: const BCRoomSettings(roomId: _roomId),
          ),
        );
        // L10n uses deferred loading (l10n.yaml's use-deferred-loading: true)
        // — settle it before interacting, same reasoning as
        // call_screen_test.dart's _pumpCallScreen.
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        final avatarTarget = find.bySemanticsLabel('Change room avatar');
        expect(avatarTarget, findsOneWidget);
        final reached = await tabUntilFocusedWithin(tester, avatarTarget);
        expect(
          reached,
          isTrue,
          reason:
              'a GestureDetector-based avatar tap target would never accept focus',
        );

        await tester.sendKeyEvent(LogicalKeyboardKey.space);
        await tester.pump();
        expect(
          picker.calls,
          1,
          reason:
              'Space-activating the focused avatar must invoke the same _pickAvatar the '
              'mouse/touch tap already did',
        );
      },
    );

    testWidgets('activatable via Enter too', (tester) async {
      final picker = _CountingCancelledImagePicker();
      ImagePickerPlatform.instance = picker;

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: const BCRoomSettings(roomId: _roomId),
        ),
      );
      // L10n uses deferred loading (l10n.yaml's use-deferred-loading: true)
      // — settle it before interacting, same reasoning as
      // call_screen_test.dart's _pumpCallScreen.
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      final avatarTarget = find.bySemanticsLabel('Change room avatar');
      expect(await tabUntilFocusedWithin(tester, avatarTarget), isTrue);

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(picker.calls, 1);
    });
  });

  // --- Reproduction-based tests for the other 2 conversions --------------
  //
  // Each needs `_alias`/`_members` state that only a real room populates —
  // unavailable in this test suite (see this file's header comment). Each
  // reproduction below is a literal copy of the fixed call site's widget
  // shape from room_settings.dart, with the real callback (Clipboard write +
  // SnackBar, or context.push) stood in for by a simple counter, the same
  // substitution chat_view_header_keyboard_test.dart's own repro helper uses
  // for its own backend-dependency constraint.

  // covers: REQ-THEME-019
  group('REQ-THEME-019: room-alias-copy nested in the "Room ID" ListTile subtitle '
      '(room_settings.dart ~:1100)', () {
    testWidgets('reachable via Tab and activatable via Enter, independent of the '
        'ListTile\'s own (different) onTap', (tester) async {
      var aliasCopied = 0;
      var roomIdCopied = 0;
      const alias = '#general:example.org';

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const BCIcon(BCIcons.hash),
              title: const Text('Room ID: !abc:example.org'),
              subtitle: Semantics(
                button: true,
                label: 'Room alias: $alias — tap to copy',
                child: Material(
                  type: MaterialType.transparency,
                  child: InkWell(
                    onTap: () => aliasCopied++,
                    child: ExcludeSemantics(
                      child: Row(
                        children: [
                          Flexible(child: Text('Alias: $alias')),
                          const SizedBox(width: 4),
                          const BCIcon(BCIcons.copy, size: 12),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              trailing: const BCIcon(BCIcons.copy, size: 18),
              onTap: () => roomIdCopied++,
            ),
          ),
        ),
      );

      final aliasTarget = find.bySemanticsLabel(
        'Room alias: $alias — tap to copy',
      );
      expect(aliasTarget, findsOneWidget);
      final reached = await tabUntilFocusedWithin(tester, aliasTarget);
      expect(
        reached,
        isTrue,
        reason:
            'a GestureDetector-based alias-copy target would never accept focus',
      );

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(aliasCopied, 1);
      expect(
        roomIdCopied,
        0,
        reason:
            'activating the nested alias target must not also fire the outer '
            "ListTile's own (different) onTap",
      );
    });

    testWidgets(
      "the outer ListTile's own onTap is still separately reachable and "
      'copies the room ID, not the alias',
      (tester) async {
        var aliasCopied = 0;
        var roomIdCopied = 0;
        const alias = '#general:example.org';

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const BCIcon(BCIcons.hash),
                title: const Text('Room ID: !abc:example.org'),
                subtitle: Semantics(
                  button: true,
                  label: 'Room alias: $alias — tap to copy',
                  child: Material(
                    type: MaterialType.transparency,
                    child: InkWell(
                      onTap: () => aliasCopied++,
                      child: ExcludeSemantics(
                        child: Row(
                          children: [
                            Flexible(child: Text('Alias: $alias')),
                            const SizedBox(width: 4),
                            const BCIcon(BCIcons.copy, size: 12),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                trailing: const BCIcon(BCIcons.copy, size: 18),
                onTap: () => roomIdCopied++,
              ),
            ),
          ),
        );

        await tester.tap(find.text('Room ID: !abc:example.org'));
        await tester.pump();
        expect(roomIdCopied, 1);
        expect(aliasCopied, 0);
      },
    );
  });

  // covers: REQ-THEME-019
  group(
    'REQ-THEME-019: members-summary row → member list (room_settings.dart ~:1230)',
    () {
      testWidgets('reachable via Tab and activatable via Enter', (
        tester,
      ) async {
        var opened = 0;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Center(
                child: Semantics(
                  button: true,
                  label: 'Members (3) — open member list',
                  child: Material(
                    type: MaterialType.transparency,
                    child: InkWell(
                      onTap: () => opened++,
                      child: ExcludeSemantics(
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: const [
                            BCIcon(BCIcons.users, size: 16),
                            SizedBox(width: 6),
                            Text('3 members'),
                            SizedBox(width: 2),
                            BCIcon(BCIcons.chevR, size: 16),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );

        final target = find.bySemanticsLabel('Members (3) — open member list');
        expect(target, findsOneWidget);
        final reached = await tabUntilFocusedWithin(tester, target);
        expect(
          reached,
          isTrue,
          reason:
              'a GestureDetector-based members row would never accept focus',
        );

        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();
        expect(opened, 1);
      });
    },
  );

  // REQ-PLAT-033 (tablet layout follow-up sweep): the real BCRoomSettings
  // page (avatar/name/topic section — the only section that renders for a
  // nonexistent room, per this file's own setup) had no dedicated check at
  // tablet-class widths, including a short-and-wide landscape shape a real
  // tablet in landscape often uses.
  // covers: REQ-PLAT-033
  group('REQ-PLAT-033: tablet-width layout', () {
    for (final size in const [Size(768, 1024), Size(1024, 600)]) {
      testWidgets(
        'renders with no overflow at ${size.width.toInt()}x${size.height.toInt()}',
        (tester) async {
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          await tester.pumpWidget(
            MaterialApp(
              localizationsDelegates: L10n.localizationsDelegates,
              supportedLocales: L10n.supportedLocales,
              home: const BCRoomSettings(roomId: _roomId),
            ),
          );
          await tester.pumpAndSettle();

          expect(find.byType(BCRoomSettings), findsOneWidget);
          expect(tester.takeException(), isNull);
        },
      );
    }
  });
}
