// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-PLAT-037 (ipad/macOS UI sizing — "menu and contact font sizes... can
// be adjusted"): the user-adjustable "Message font size" setting
// (AppState's 'fontSize' key, default 14.5) previously only ever reached
// message-bubble text (lib/barechat/ui/widgets/message_bubble.dart) — the
// member/contact list (lib/barechat/ui/member_list.dart) never referenced
// it at all, so a member's display name always rendered at ListTile's
// fixed default title size no matter what the user picked. Fixed by giving
// that Text an explicit `style: TextStyle(fontSize: AppState()
// .doubleOf(SettingKeys.fontSize))`, exactly mirroring the pattern already used for
// this same setting elsewhere in the app.
//
// Scope note (honesty over overclaiming, matching the same constraint
// test/barechat/chat_list_layout_lifecycle_test.dart already documents for
// this exact backend): BCMemberList.initState calls the real
// BareChatBackend().getMembers(roomId), which needs a live Matrix session —
// there is no in-memory fake/demo-login seam, so the full BCMemberList
// widget can't be reached hermetically in a widget-test sandbox. This test
// instead drives the real AppState().doubleOf(SettingKeys.fontSize) read (not a
// fake) through a minimal harness reproducing member_list.dart's exact
// title Text construction (displayName wrapped in the same Flexible +
// TextStyle(fontSize: ...) shape, at the time of writing member_list.dart's
// title: Row(...) block), proving the mechanism this fix relies on: that
// changing the persisted setting changes what size that Text actually
// renders at.
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/generated/settings.g.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Faithful extraction of member_list.dart's row title Text (the member's
/// display name) as it exists after the REQ-PLAT-037 fix.
class _MemberTitleHarness extends StatelessWidget {
  final String displayName;

  /// When non-null, reproduces the "Admin"/"Mod" role-pill Container that
  /// sits next to the name (member_list.dart's `title: Row(...)`, the
  /// `if (role != null) ...` block) — omitted by default since the original
  /// REQ-PLAT-037 tests below don't need it.
  final String? role;
  const _MemberTitleHarness({required this.displayName, this.role});

  @override
  Widget build(BuildContext context) => MaterialApp(
    home: Scaffold(
      body: ListTile(
        title: Row(
          children: [
            Flexible(
              child: Text(
                displayName,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: AppState().doubleOf(SettingKeys.fontSize)),
              ),
            ),
            if (role != null) ...[
              const SizedBox(width: 4),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                decoration: BoxDecoration(
                  color: Colors.blueGrey,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  role!,
                  style: const TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  // covers: REQ-PLAT-037
  group('REQ-PLAT-037: member/contact list honors the font size setting', () {
    testWidgets('default fontSize (14 on a phone) renders at 14', (tester) async {
      await tester.pumpWidget(const _MemberTitleHarness(displayName: 'Alice'));
      await tester.pumpAndSettle();

      final text = tester.widget<Text>(find.text('Alice'));
      expect(text.style?.fontSize, 14);
    });

    testWidgets('bumping the setting to the max (22) changes the rendered '
        'size — proves this is a live read, not a frozen default', (
      tester,
    ) async {
      await AppState().setDouble(SettingKeys.fontSize, 22);

      await tester.pumpWidget(const _MemberTitleHarness(displayName: 'Bob'));
      await tester.pumpAndSettle();

      final text = tester.widget<Text>(find.text('Bob'));
      expect(text.style?.fontSize, 22);
    });

    testWidgets('dropping the setting to the min (11) changes the rendered '
        'size too — not just clamped/ignored below the old default', (
      tester,
    ) async {
      await AppState().setDouble(SettingKeys.fontSize, 11);

      await tester.pumpWidget(const _MemberTitleHarness(displayName: 'Cara'));
      await tester.pumpAndSettle();

      final text = tester.widget<Text>(find.text('Cara'));
      expect(text.style?.fontSize, 11);
    });
  });

  // REQ-PLAT-033 (tablet layout follow-up sweep): BCMemberList's own row
  // title (name + role pill) can't be pumped hermetically (see this file's
  // own scope note above), so this reproduces it — as this file already
  // does — at tablet-class widths with a long name, the max font size, AND
  // the role pill all combined (the worst case for this Row overflowing),
  // including a short-and-wide landscape shape a real tablet in landscape
  // often uses.
  // covers: REQ-PLAT-033
  group('REQ-PLAT-033: tablet-width layout', () {
    for (final size in const [Size(768, 1024), Size(1024, 600)]) {
      testWidgets('a long name + max font size + role pill render with no '
          'overflow at ${size.width.toInt()}x${size.height.toInt()}', (
        tester,
      ) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await AppState().setDouble(SettingKeys.fontSize, 22);
        await tester.pumpWidget(
          const _MemberTitleHarness(
            displayName:
                'A Genuinely Very Long Display Name That Keeps Going On And On',
            role: 'Admin',
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Admin'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }
  });
}
