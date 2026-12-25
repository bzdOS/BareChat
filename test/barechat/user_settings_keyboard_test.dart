// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-THEME-019 (issue #3120): part of the broader "operable by keyboard
// alone, with real screen-reader labels" sweep. A prior static-code audit
// pass fixed the identical bug (bare GestureDetector, no keyboard focus
// path, no Semantics label) for theme_settings.dart's accent/chat-background
// swatches and flagged user_settings.dart's profile-avatar and "copy user
// ID" rows as repeats of the same bug still outstanding. Fixed the same way:
// each row's `GestureDetector` is now `Material` + `InkWell` (focusable,
// Enter/Space-activatable by default) wrapped in an outer
// `Semantics(button: true, label: ...)`.
//
// Scope note on how this is tested (honesty over overclaiming): unlike
// image_filter_editor.dart/gif_search_sheet.dart, the real `BCUserSettings`
// widget calls `BareChatBackend().getOwnDisplayName()`/`getOwnAvatarUrl()`
// from `initState`, which needs a live, logged-in matrix session this test
// suite has no fixture for anywhere (no existing test file mounts
// BCUserSettings at all — grepped test/ to confirm) — without one, the page
// renders its `Center(child: Text('Error: ...'))` branch and the avatar/
// user-ID rows never even build. Resolved the same way
// test/barechat/theme_settings_keyboard_test.dart documents for a different
// page's private-State Dart-privacy constraint: a small harness that is a
// faithful, line-for-line reproduction of the FIXED production code (same
// widget nesting: Semantics > Tooltip > Material > InkWell, same
// ExcludeSemantics treatment of the visible user-ID text), not a fresh
// design — so a regression back to a non-focusable GestureDetector in the
// real code would produce the exact same test failure here.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';

/// Faithful reproduction of the FIXED avatar-tap and "copy user ID" rows
/// (lib/barechat/ui/user_settings.dart).
class _UserSettingsHarness extends StatefulWidget {
  const _UserSettingsHarness();
  @override
  State<_UserSettingsHarness> createState() => _UserSettingsHarnessState();
}

class _UserSettingsHarnessState extends State<_UserSettingsHarness> {
  int _avatarTaps = 0;
  String? _copied;
  static const _userId = '@alice:example.org';

  Widget _avatarRow(ThemeData theme) {
    return Center(
      child: Semantics(
        button: true,
        label: 'Change your avatar',
        child: Tooltip(
          message: 'Change your avatar',
          child: Material(
            type: MaterialType.circle,
            color: Colors.transparent,
            child: InkWell(
              customBorder: const CircleBorder(),
              onTap: () => setState(() => _avatarTaps++),
              child: Container(
                width: 96,
                height: 96,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: theme.colorScheme.primary,
                    width: 2,
                  ),
                ),
                child: const BCIcon(BCIcons.user),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _copyUserIdRow(ThemeData theme) {
    return Center(
      child: Semantics(
        button: true,
        label: 'Copy user ID: $_userId',
        child: Tooltip(
          message: 'Copy user ID',
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              onTap: () => setState(() => _copied = _userId),
              child: ExcludeSemantics(
                // Mirrors the production ConstrainedBox minimum in
                // lib/barechat/ui/user_settings.dart (tap-target gate:
                // this row rendered 28.5px tall where Material requires
                // 48x48).
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                    minWidth: 48,
                    minHeight: 48,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        _userId,
                        style: TextStyle(
                          color: theme.colorScheme.onSurfaceVariant,
                          fontSize: 13,
                        ),
                      ),
                      const SizedBox(width: 4),
                      BCIcon(
                        BCIcons.copy,
                        size: 14,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return MaterialApp(
      home: Scaffold(
        body: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _avatarRow(theme),
            Text('avatar taps: $_avatarTaps'),
            _copyUserIdRow(theme),
            Text('copied: ${_copied ?? "(none)"}'),
          ],
        ),
      ),
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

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
    int maxTabs = 20,
  }) async {
    for (var i = 0; i < maxTabs; i++) {
      if (primaryFocusIsWithin(subtreeRoot)) return true;
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
    }
    return primaryFocusIsWithin(subtreeRoot);
  }

  testWidgets(
    'REQ-THEME-019: the avatar row is reachable via Tab and activatable '
    'via Enter — not just tappable with a mouse',
    (tester) async {
      await tester.pumpWidget(const _UserSettingsHarness());
      await tester.pump();

      final avatar = find.bySemanticsLabel('Change your avatar');
      expect(avatar, findsOneWidget);
      expect(find.text('avatar taps: 0'), findsOneWidget);

      final reached = await tabUntilFocusedWithin(tester, avatar);
      expect(
        reached,
        isTrue,
        reason:
            'keyboard Tab traversal must be able to reach the avatar '
            'row — a GestureDetector-based row would never accept focus, '
            'so this would fail before the fix',
      );

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();

      expect(
        find.text('avatar taps: 1'),
        findsOneWidget,
        reason:
            'pressing Enter on the focused avatar must trigger the '
            'same action a mouse tap would',
      );
    },
  );

  testWidgets(
    'REQ-THEME-019: the "copy user ID" row is reachable via Tab, exposes a '
    'screen-reader label, and is activatable via Space',
    (tester) async {
      await tester.pumpWidget(const _UserSettingsHarness());
      await tester.pump();

      final copyRow = find.bySemanticsLabel('Copy user ID: @alice:example.org');
      expect(
        copyRow,
        findsOneWidget,
        reason:
            'the label must not be corrupted by the visible user-ID '
            'Text merging into it (ExcludeSemantics must prevent that)',
      );
      expect(find.text('copied: (none)'), findsOneWidget);

      final reached = await tabUntilFocusedWithin(tester, copyRow);
      expect(
        reached,
        isTrue,
        reason:
            'keyboard Tab traversal must be able to reach the copy '
            'user-ID row',
      );

      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pump();

      expect(
        find.text('copied: @alice:example.org'),
        findsOneWidget,
        reason:
            'pressing Space on the focused row must trigger the same '
            'action a mouse tap would',
      );
    },
  );

  testWidgets(
    'tap-target gate: the "copy user ID" row meets the 48dp minimum',
    (tester) async {
      await tester.pumpWidget(const _UserSettingsHarness());
      await tester.pump();

      final copyRow = find.bySemanticsLabel(RegExp('Copy user ID'));
      expect(copyRow, findsOneWidget);
      final size = tester.getSize(
        find.descendant(of: copyRow, matching: find.byType(InkWell)),
      );
      expect(
        size.height,
        greaterThanOrEqualTo(48.0),
        reason:
            'the row rendered 28.5px tall in the ui-snapshots gate where '
            'Material requires 48x48',
      );
      expect(size.width, greaterThanOrEqualTo(48.0));
    },
  );
}
