// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// A prior audit pass found that BCStickerManager._loadRoomEmoji
// (lib/barechat/ui/sticker_manager.dart) swallowed any failure loading a
// room's emoji pack with an empty `catch (_) {}` — the screen just showed
// its normal "no room stickers yet" empty state, indistinguishable from a
// room that genuinely has none. This reproduces that failure directly:
// with BareChatBackend() left uninitialized, `backend.backend` (a `!`
// null-check) throws, driving _loadRoomEmoji's real catch path.
import 'package:barechat/barechat/ui/sticker_manager.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  // Deliberately never touches BareChatBackend() at all — this test relies
  // on the backend singleton being uninitialized (its default, real-app
  // startup state before login/init() ever runs), the exact condition that
  // used to make _loadRoomEmoji's `backend.backend` (`_backend!`) throw and
  // fail completely silently.
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets(
    'a failure loading room emoji surfaces a real error, not a silent empty state',
    (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: Scaffold(body: BCStickerManager()),
        ),
      );
      // Nonzero-duration pump: L10n's generated delegate uses deferred
      // (`loadLibrary()`) per-locale imports, whose completion is
      // timer-based — a bare frame never lets that timer fire.
      await tester.pump(const Duration(milliseconds: 100));
      // Let _loadRoomEmoji's async catch path run and show its SnackBar.
      await tester.pump();

      expect(
        find.textContaining("Couldn't load this room's stickers"),
        findsOneWidget,
        reason:
            'a failed room-emoji load must tell the user, not just look like an empty room',
      );
    },
  );
}
