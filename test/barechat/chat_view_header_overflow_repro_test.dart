// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Reproduction test for a REAL, currently-shipping defect found by today's
// UX screenshot pass (see the build artifacts directory/ux-2026-08-26/
// 12_timeline_with_message.png and INDEX.md): a visible red/black
// "OVERFLOWED BY ..." RenderFlex indicator is painted over the room header
// of BCChatView (lib/barechat/ui/chat_view.dart's AppBar `title:` Row,
// ~4563-4990 — sync dot + (when encrypted) lock icon + "Encrypted" pill +
// Flexible(room name) + optional space/DM/left/pinned/mention/muted/unread
// badges, all packed into a `Row(mainAxisSize: MainAxisSize.min, ...)` that
// is NOT itself wrapped in an outer `Expanded`/`Flexible` inside the
// AppBar's title slot).
//
// This is exactly the class of defect this harness's brief exists to make
// mechanically detectable: an overflow indicator IS a RenderFlex exception
// visible to `tester.takeException()`, at a fixed viewport, in a widget
// test — no live homeserver, no screenshot-eyeballing required.
//
// Notably, this codebase's OWN existing test helper
// (test/barechat/chat_view_header_keyboard_test.dart's
// `drainKnownExceptions`) already silently swallows *any*
// 'RenderFlex overflowed' exception raised while pumping BCChatView,
// attributing it to "this file's custom `leading` Row [being] wider than
// AppBar's fixed 56dp leading slot" — a DIFFERENT, pre-existing, separately
// accepted overflow. That drain does not distinguish between the known
// leading-row overflow and this title-row one; this file isolates and
// names the title-row one specifically.
//
// Per this harness's scope discipline: this is a PRODUCT DEFECT, not
// fixed here (out of scope — see the harness report). This test is
// committed `skip:`ped so `flutter test` stays green at the pre-existing
// baseline; the skip reason names exactly how to reproduce the failure.
// The harness report contains real pasted output from running this file
// with the skip removed, both to prove the defect is real today and so a
// future fix has a falsifiable regression test ready to un-skip.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:record_platform_interface/record_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _NoopRecordPlatform extends RecordPlatform {
  @override
  Future<void> create(String recorderId) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const _roomId = '!doesnotexist:localhost';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await BareChatBackend().init();
    await initializeDateFormatting();
  });

  setUp(() {
    RecordPlatform.instance = _NoopRecordPlatform();
  });

  // covers: REQ-CHAT (chat_view.dart AppBar title Row) — UX pass 2026-08-26,
  // 12_timeline_with_message.png
  //
  // FIXED 2026-09-02  REDACTED-52): the title Row is now wrapped in a
  // horizontal SingleChildScrollView (chat_view.dart, "scroll not clip" —
  // same remedy as chat_input.dart's REQ-THEME-018 quick-reactions row), and
  // the AppBar's custom leading Row is sized honestly via leadingWidth
  // instead of being clamped into the default 56dp slot. Un-skipped: this
  // was the falsifiable regression test the harness report asked for. Runs
  // at BOTH the original desktop repro geometry and the real TECNO BG6
  // phone geometry (720px @ dpr 2.0 = 360dp logical) that REDACTED-52
  // reported the ~7px header overflow on.
  testWidgets(
    'BCChatView\'s AppBar header does not overflow at a realistic '
    'desktop viewport (1280x800, matching the UX pass\'s Xvfb capture)',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: const BCChatView(roomId: _roomId),
      ));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      final exceptions = <Object>[];
      var e = tester.takeException();
      while (e != null) {
        exceptions.add(e);
        e = tester.takeException();
      }
      expect(
        exceptions.where((ex) => ex.toString().contains('RenderFlex overflowed')),
        isEmpty,
        reason: 'chat_view.dart\'s AppBar header (title Row or leading Row) '
            'overflows again — see the REDACTED-52 fix comment above the test '
            'and the file header for the original defect\'s call sites.',
      );
    },
  );

  testWidgets(
    'BCChatView\'s AppBar header does not overflow at a real phone '
    'viewport (720px @ dpr 2.0 = 360dp logical, TECNO BG6 — REDACTED-52)',
    (tester) async {
      tester.view.physicalSize = const Size(720, 1612);
      tester.view.devicePixelRatio = 2.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: const BCChatView(roomId: _roomId),
      ));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      final exceptions = <Object>[];
      var e = tester.takeException();
      while (e != null) {
        exceptions.add(e);
        e = tester.takeException();
      }
      expect(
        exceptions.where((ex) => ex.toString().contains('RenderFlex overflowed')),
        isEmpty,
        reason:  REDACTED-52 reported the header overflow visible on this '
            'exact device (TECNO BG6, 720px): ~7px over the room header. '
            'If this fails, the title-row scroll/leadingWidth fix in '
            'chat_view.dart has regressed.',
      );
    },
  );
}
