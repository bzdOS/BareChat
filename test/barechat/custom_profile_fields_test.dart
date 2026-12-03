// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Widget tests for the "Custom profile fields" section BCUserSettings gained
// for REQ-MISC-016 (MSC4133): before this, BareChat only ever exposed
// display name and avatar. There's no real Matrix session in a `flutter
// test` sandbox, so these run against a real (but logged-out)
// BareChatBackend — the same approach test/barechat/account_manager_test.dart
// already uses — rather than a fake, since BCUserSettings has no DI seam for
// its backend and reads it via the process-wide singleton. Logged-out calls
// to the new FFI functions fail gracefully (see barechat_list_custom_profile_
// fields/barechat_set_profile_field's "not logged in" paths in lib.rs), so
// the page renders its real empty/error states instead of crashing — which
// is itself worth locking down.
import 'dart:io';

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/ui/user_settings.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const soPath = 'native/barechat_core/target/debug/libbarechat_core.so';
  final soAvailable = File(soPath).existsSync();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await BareChatBackend().init(dbPath: null);
  });

  Future<void> pump(WidgetTester tester) async {
    // BCUserSettings is a long page (avatar picker, display name, the new
    // custom-fields section, several more sections below) — the "Custom
    // profile fields" section sits well past the default 800x600 test
    // viewport, and a ListView only builds/lays out children within its
    // viewport+cache extent. A tall viewport avoids needing real scroll
    // gestures just to reach content that's actually there.
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: const BCUserSettings(),
      ),
    );
    // initState kicks off _load()/_loadCustomFields() as unawaited futures;
    // pumpAndSettle drains them without needing a real network round trip
    // (there's no session, so the FFI calls resolve locally and fast).
    await tester.pumpAndSettle();
  }

  // covers: REQ-MISC-016
  group('BCUserSettings custom profile fields', () {
    testWidgets(
      'shows the section with an empty state and an add button when logged out',
      (tester) async {
        await pump(tester);

        expect(find.text('Custom profile fields'), findsOneWidget);
        expect(
          find.widgetWithText(TextButton, 'Add custom field'),
          findsOneWidget,
        );
        // Logged out: no fields, but also not the "server doesn't support
        // this" message — those are two different states and only one should
        // ever show here.
        expect(
          find.textContaining("doesn't support extended profile fields"),
          findsNothing,
        );
      },
      skip: !soAvailable,
    ); // SKIP: $soPath not built — run native/build.sh first

    testWidgets(
      'Add custom field opens a dialog with name + value fields',
      (tester) async {
        await pump(tester);

        await tester.tap(find.widgetWithText(TextButton, 'Add custom field'));
        await tester.pumpAndSettle();

        expect(
          find.text('Add custom field'),
          findsWidgets,
        ); // dialog title + button label
        expect(find.widgetWithText(TextField, 'Field name'), findsOneWidget);
        expect(find.widgetWithText(TextField, 'Value'), findsOneWidget);
      },
      skip: !soAvailable,
    ); // SKIP: $soPath not built — run native/build.sh first

    testWidgets(
      'reserved field names (displayname/avatar_url) are rejected client-side',
      (tester) async {
        await pump(tester);

        await tester.tap(find.widgetWithText(TextButton, 'Add custom field'));
        await tester.pumpAndSettle();

        await tester.enterText(
          find.widgetWithText(TextField, 'Field name'),
          'displayname',
        );
        await tester.enterText(
          find.widgetWithText(TextField, 'Value'),
          'Someone',
        );
        await tester.tap(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.widgetWithText(FilledButton, 'Save'),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.textContaining('reserved'), findsOneWidget);
        // The dialog closes either way, but no field should ever have been
        // added to the visible list for a reserved name.
        expect(find.text('displayname'), findsNothing);
      },
      skip: !soAvailable,
    ); // SKIP: $soPath not built — run native/build.sh first

    testWidgets(
      'saving a real field while logged out fails gracefully (no crash)',
      (tester) async {
        await pump(tester);

        await tester.tap(find.widgetWithText(TextButton, 'Add custom field'));
        await tester.pumpAndSettle();

        await tester.enterText(
          find.widgetWithText(TextField, 'Field name'),
          'dev.barechat.pronouns',
        );
        await tester.enterText(
          find.widgetWithText(TextField, 'Value'),
          'they/them',
        );
        await tester.tap(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.widgetWithText(FilledButton, 'Save'),
          ),
        );
        await tester.pumpAndSettle();

        // The profile-field call runs on a short-lived isolate (it must not
        // park the UI isolate), so its answer arrives in real time, not in the
        // fake clock: give it real time, bounded, pumping between waits.
        for (var i = 0;
            i < 50 && find.textContaining('Failed').evaluate().isEmpty;
            i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 100)),
          );
          await tester.pump();
        }

        // Not logged in => the FFI call fails; the page must show a "Failed"
        // snackbar rather than throwing an uncaught exception. flutter_test
        // fails the test itself on any uncaught FlutterError, so reaching this
        // assertion at all is most of the proof.
        expect(find.textContaining('Failed'), findsOneWidget);
      },
      skip: !soAvailable,
    ); // SKIP: $soPath not built — run native/build.sh first

    // REQ-PLAT-033 (tablet layout follow-up sweep): this whole page (avatar
    // picker, display name, custom fields, everything below) had no
    // dedicated check at tablet-class widths, including a short-and-wide
    // landscape shape a real tablet in landscape often uses.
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
                home: const BCUserSettings(),
              ),
            );
            await tester.pumpAndSettle();

            expect(find.byType(BCUserSettings), findsOneWidget);
            expect(tester.takeException(), isNull);
          },
          skip: !soAvailable,
        ); // SKIP: $soPath not built — run native/build.sh first
      }
    });
  });
}
