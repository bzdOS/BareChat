// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-ROOM-014: "If room version is unknown, error message should clearly
// explain the situation." A prior audit pass found that chat_controller.dart
// caught any `loadMessages` failure (including exactly what
// matrix-rust-sdk throws for an unsupported/unknown room version) with only
// `debugPrint`, and chat_view.dart rendered the identical "No messages yet
// — say hi!" empty state for a genuinely-empty room and one that failed to
// load for any reason — no room-version-specific (or any failure-specific)
// error path existed anywhere.
//
// The fix: ChatController.loadError (set from the new pure
// `describeLoadError` — see space_test.dart's "describeLoadError" group for
// its message-selection logic) plus a dedicated error branch in
// chat_view.dart's message-list Stack, checked before the generic empty
// state. BCChatView itself needs a logged-in backend to pump directly (same
// constraint as elsewhere in this suite), so this test reproduces that
// error-branch widget tree verbatim and checks it appears instead of the
// generic empty state whenever `loadError` is set, with a working Retry
// button.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';
import 'support/glyph_finder.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // Verbatim reproduction of the three-way branch added to chat_view.dart:
  // loading -> load-error -> generic-empty -> list. Only the first three
  // matter here since retrying/list rendering are covered elsewhere.
  Widget messageArea({
    required bool loading,
    required String? loadError,
    required VoidCallback onRetry,
  }) {
    final empty = true; // events.isEmpty in all cases exercised by this test
    return Builder(
      builder: (context) {
        final theme = Theme.of(context);
        if (empty && loading) {
          return const Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                CircularProgressIndicator(),
                SizedBox(height: 12),
                Text('Loading messages...'),
              ],
            ),
          );
        }
        if (empty && loadError != null) {
          return Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                BCIcon(
                  BCIcons.alert,
                  size: 48,
                  color: theme.colorScheme.error,
                ),
                const SizedBox(height: 8),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 24),
                  child: Text(
                    loadError,
                    textAlign: TextAlign.center,
                    style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
                  ),
                ),
                const SizedBox(height: 8),
                TextButton.icon(
                  onPressed: onRetry,
                  icon: const BCIcon(BCIcons.refresh, size: 16),
                  label: const Text('Retry'),
                ),
              ],
            ),
          );
        }
        return const Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              BCIcon(BCIcons.thread, size: 48),
              SizedBox(height: 8),
              Text('No messages yet — say hi!'),
            ],
          ),
        );
      },
    );
  }

  Future<void> pump(WidgetTester tester, Widget child) =>
      tester.pumpWidget(MaterialApp(home: Scaffold(body: child)));

  testWidgets(
    'shows the room-version explanation, not the generic empty state, when loadError is the room-version message',
    (tester) async {
      var retried = false;
      await pump(
        tester,
        messageArea(
          loading: false,
          loadError:
              "This room uses a version of the Matrix protocol that BareChat doesn't support, so its messages can't be loaded.",
          onRetry: () => retried = true,
        ),
      );
      expect(find.textContaining('protocol that BareChat'), findsOneWidget);
      expect(find.text('No messages yet — say hi!'), findsNothing);
      expect(find.text('Retry'), findsOneWidget);

      await tester.tap(find.text('Retry'));
      expect(retried, isTrue);
    },
  );

  testWidgets('shows the generic empty state when there is no load error', (
    tester,
  ) async {
    await pump(
      tester,
      messageArea(loading: false, loadError: null, onRetry: () {}),
    );
    expect(find.text('No messages yet — say hi!'), findsOneWidget);
    expect(findGlyph(BCIcons.alert), findsNothing);
  });

  testWidgets(
    'shows the loading spinner instead of the error, while still loading',
    (tester) async {
      await pump(
        tester,
        messageArea(loading: true, loadError: 'some error', onRetry: () {}),
      );
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(findGlyph(BCIcons.alert), findsNothing);
    },
  );
}
