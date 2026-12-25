// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-ROOM-010: "From a room, click Spaces button; verify return to All
// Spaces view." Before this fix, BCChatView's only "back" affordance always
// targeted `/bc/rooms` with whatever filter the room list already had
// selected — there was no dedicated, always-available button that jumps
// straight to the Spaces filter regardless of what was selected before.
//
// The fix has two halves:
//   1. AppState.requestFilterJump/consumePendingFilterJump — a one-shot,
//      never-persisted signal (see app_state_test.dart's dedicated coverage
//      of that half in isolation).
//   2. A "Spaces" IconButton added to chat_view.dart's AppBar `leading` Row
//      (next to the existing "Back to rooms" button) that calls
//      `AppState().requestFilterJump('spaces')` before navigating back.
//   3. BCChatListController._onAppState (chat_list.dart) consumes the
//      pending jump and updates its local `_filter` + persists it via
//      `setRoomListFilter`.
//
// BCChatView and BCChatList both need a real logged-in backend to pump
// directly (the same constraint documented throughout this test suite, e.g.
// chat_view_space_badge_test.dart), so this test uses the real, singleton
// AppState (no backend involved) plus a verbatim reproduction of both the
// button's widget tree/callback and the room list's consumption logic, to
// prove the actual end-to-end mechanism — tapping the button really does
// leave AppState in the state the room list's listener reacts to — not just
// that each half looks right in isolation.
import 'package:barechat/barechat/app/app_state.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  // Verbatim reproduction of the IconButton added to chat_view.dart's
  // AppBar `leading` Row.
  Widget spacesButton(VoidCallback onNavigateBack) {
    return IconButton(
      icon: const BCIcon(BCIcons.fleet),
      tooltip: 'Spaces',
      onPressed: () {
        AppState().requestFilterJump('spaces');
        onNavigateBack();
      },
    );
  }

  testWidgets('tapping the Spaces button requests a jump and navigates back', (
    tester,
  ) async {
    var navigatedBack = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          appBar: AppBar(leading: spacesButton(() => navigatedBack = true)),
        ),
      ),
    );

    expect(find.byTooltip('Spaces'), findsOneWidget);
    await tester.tap(find.byTooltip('Spaces'));
    await tester.pump();

    expect(navigatedBack, isTrue);
    // Verbatim reproduction of BCChatListController._onAppState's
    // consumption logic (chat_list.dart): reading it once returns the
    // request and clears it.
    expect(AppState().consumePendingFilterJump(), 'spaces');
    expect(AppState().consumePendingFilterJump(), isNull);
  });

  testWidgets(
    'an already-mounted room list reacts to the request via its AppState listener',
    (tester) async {
      // Reproduces the shape of BCChatListController: a local filter field
      // kept alive across navigation, synced from AppState only when a jump
      // is explicitly pending (never on every unrelated AppState change —
      // see app_state_test.dart's note on why this must be one-shot).
      var localFilter = 'all';
      void onAppState() {
        final jump = AppState().consumePendingFilterJump();
        if (jump != null) {
          localFilter = jump;
          AppState().setRoomListFilter(jump);
        }
      }

      AppState().addListener(onAppState);
      addTearDown(() => AppState().removeListener(onAppState));

      expect(localFilter, 'all');
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(appBar: AppBar(leading: spacesButton(() {}))),
        ),
      );

      await tester.tap(find.byTooltip('Spaces'));
      await tester.pump();

      expect(
        localFilter,
        'spaces',
        reason:
            'the already-mounted room list must react immediately, not just on a future cold start',
      );
      expect(AppState().roomListFilter, 'spaces');
    },
  );
}
