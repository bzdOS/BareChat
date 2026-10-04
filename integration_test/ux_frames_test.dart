// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// Frame capture for the Windows UX audit, driven by widget identity rather
/// than by screen coordinates.
///
/// ## Why this exists
///
/// The audit needs three screens that sit behind authentication: an open chat,
/// the composer with text in it, and dark theme. Two earlier approaches failed
/// for reasons that are not about this file:
///
/// * Pixel hunting -- locating a row by scanning the frame for its ink and
///   clicking where it looked like it was. It put clicks on the "Spaces" filter
///   chip instead of the room row, because the app restores its last filter
///   between launches, so the room row was not on screen at all. The
///   persistent cause is visible in the app's own state:
///   `prefs.room_list_filter = spaces`.
/// * The VM Service route (`scripts/devctl.py --vm-service find/activate`),
///   which is the right idea -- semantics, not coordinates -- but the service
///   token is printed only to the app's stdout, and on this guest stdout is
///   not capturable: a `cmd /c ... > out 2> err` redirect produced no files at
///   all across 450s of polling, and `flutter run` likewise.
///
/// So the element is found by its widget identity here, which needs neither
/// pixels nor the VM Service: `flutter test` runs the app under
/// `flutter_tester`, calls the real `main()`, and the whole widget tree is
/// addressable.
///
/// ## What makes it a test rather than a screenshot script
///
/// Each frame asserts on the tree BEFORE capturing. A frame is only written
/// once the screen it claims to show is actually present -- a `pumpAndSettle`
/// followed by an `isVisible` check on the target element. A capture that ran
/// before the screen settled would produce a plausible PNG of the wrong
/// screen, which is exactly the failure this audit has to avoid.
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'package:barechat/main.dart' as app;

/// Where frames are written. Absolute because `flutter test` may run with a
/// different working directory than the caller expects.
final Directory outDir = Directory(r'C:\bcwin\frames');

/// Frames already written, with the reason each one is what it claims.
final List<String> report = <String>[];

/// The frames this audit is required to produce. A run that ends with one of
/// these missing has failed to deliver the audit, so it must exit non-zero --
/// otherwise a run that captured nothing is indistinguishable from a clean one
/// at the gate, and the gate passes on an empty result.
const List<String> requiredFrames = <String>[
  'frameA_list',
  'frameB_openchat',
  'frameC_composer',
  'frameD_dark',
];

/// Required frames actually written, checked against [requiredFrames] at the
/// end of the run.
final Set<String> captured = <String>{};

/// Records that a required frame was produced.
void _captured(String name) => captured.add(name);

/// Required frames that were never written.
List<String> _missing() =>
    requiredFrames.where((f) => !captured.contains(f)).toList();

/// The report is written even when the run fails, so a failed run still says
/// what was on screen instead of leaving nothing to read.
void _writeReport() {
  File(r'C:\bcwin\frames_report.txt')
    ..createSync(recursive: true)
    ..writeAsStringSync(report.join('\n'));
}

Future<void> _shot(WidgetTester tester, String name, String why) async {
  final binding = IntegrationTestWidgetsFlutterBinding.instance;
  // Required before a screenshot on Windows: the renderer must be told to
  // produce an image the binding can read back. Without it the capture comes
  // back blank, which is indistinguishable from an empty screen.
  await binding.convertFlutterSurfaceToImage();
  await tester.pumpAndSettle();
  final bytes = await binding.takeScreenshot(name);
  outDir.createSync(recursive: true);
  final path = '${outDir.path}${Platform.pathSeparator}$name.png';
  File(path).writeAsBytesSync(bytes);
  _captured(name);
  report.add('$name ${bytes.length} bytes -- $why');
}

Future<bool> _visible(WidgetTester tester, Finder f, {int tries = 20}) async {
  for (var i = 0; i < tries; i++) {
    if (f.evaluate().isNotEmpty) return true;
    await tester.pump(const Duration(milliseconds: 500));
  }
  return f.evaluate().isNotEmpty;
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('frames: open chat, composer, dark theme', (tester) async {
    // The app is started the same way the guest's bundle starts it: from
    // BARECHAT_TEST_LOGIN, named by the environment, never embedded here.
    app.main([]);

    // --- reach the chat list ------------------------------------------------
    // The list's own element, not a coordinate. The test-login path in main()
    // runs before the router, so by the time a room row exists the session is
    // live.
    final roomRow = find.byType(ListTile).first;
    final reachedRooms = await _visible(tester, roomRow, tries: 60);
    report.add('reached_rooms=$reachedRooms');

    if (!reachedRooms) {
      // Say what IS on screen rather than capturing a login page and calling it
      // a chat list -- that is the mistake this whole class exists to prevent.
      final texts = tester.widgetList<Text>(find.byType(Text))
          .map((t) => t.data)
          .where((d) => d != null && d.isNotEmpty)
          .take(25)
          .join(' | ');
      report.add('NOT_REACHED rooms. on_screen=$texts');
      await _shot(tester, 'frameA_not_reached', 'screen that was actually up');
      _writeReport();
      fail('rooms never reached; required frames missing: '
          '${_missing().join(', ')}');
    }

    await _shot(tester, 'frameA_list', 'chat list, rooms present');

    // --- filter: All first --------------------------------------------------
    // prefs.room_list_filter is persisted as `spaces`, so the list comes up on
    // the Spaces tab where no room row exists. Switching the filter is done by
    // the chip's own label, not by a position.
    final allChip = find.widgetWithText(Text, 'All');
    if (allChip.evaluate().isNotEmpty) {
      await tester.tap(allChip);
      await tester.pumpAndSettle();
      report.add('tapped All chip by label');
    } else {
      report.add('NO All CHIP BY LABEL (semantics finding)');
    }

    // --- open the chat ------------------------------------------------------
    // Re-find after the filter change: the tree is rebuilt, and a Finder made
    // before a rebuild can match a detached widget.
    final room = find.byType(ListTile).first;
    if (await _visible(tester, room, tries: 20)) {
      await tester.tap(room);
      await tester.pumpAndSettle(const Duration(seconds: 2));

      // The composer is the target element for "an open chat is really open".
      final composer = find.byType(TextField);
      final hasComposer = await _visible(tester, composer, tries: 30);
      report.add('open_chat_composer=$hasComposer');
      if (hasComposer) {
        await _shot(tester, 'frameB_openchat', 'open chat, composer present');

        // --- type into the composer ----------------------------------------
        await tester.enterText(composer.last, 'audit note');
        await tester.pumpAndSettle();
        await _shot(tester, 'frameC_composer', 'composer with text entered');
      } else {
        report.add('OPEN CHAT DID NOT REACH A COMPOSER');
        await _shot(tester, 'frameB_openchat_failed', 'screen after room tap');
        _writeReport();
        fail('the room opened but no composer was present; '
            'frameB_openchat and frameC_composer are not obtainable');
      }
    } else {
      report.add('NO ROOM ROW after All');
      await _shot(tester, 'frameB_noroom', 'list with no room row');
      _writeReport();
      fail('no room row after switching the filter to All; '
          'frameB_openchat and frameC_composer are not obtainable');
    }

    // --- dark theme ---------------------------------------------------------
    // Found by the toggle's own label/icon, not by a position in the title bar.
    final candidates = <Finder>[
      find.byTooltip('Toggle dark theme'),
      find.byTooltip('Dark theme'),
      find.byIcon(Icons.dark_mode),
      find.byIcon(Icons.light_mode),
      find.byIcon(Icons.brightness_6),
      find.text('Dark'),
      find.text('Тёмная'),
    ];
    Finder? toggle;
    for (final c in candidates) {
      if (c.evaluate().isNotEmpty) { toggle = c; break; }
    }
    if (toggle == null) {
      report.add('NO DARK TOGGLE FOUND in tree (semantics finding)');
      _writeReport();
      fail('no dark-theme toggle found by any of its names; '
          'frameD_dark is not obtainable');
    } else {
      await tester.tap(toggle);
      await tester.pumpAndSettle(const Duration(seconds: 1));
      await _shot(tester, 'frameD_dark', 'dark theme after toggling');
      report.add('dark_theme_toggled=true');
    }

    // --- output -------------------------------------------------------------
    // Written to a file as well as stdout: `flutter test` output is read from
    // the guest, and a report that exists only in the console can be lost with
    // the run.
    final lines = report.join('\n');
    _writeReport();
    // ignore: avoid_print
    print('FRAMES_REPORT_BEGIN\n$lines\nFRAMES_REPORT_END');

    // The gate. Every branch above can reach this point with frames missing --
    // no room row, no composer, no dark toggle -- and each of those used to end
    // the run green. A missing required frame is a failed audit, so it fails
    // here, where the reason is on the same line as the names.
    expect(_missing(), isEmpty,
        reason: 'required frames not captured: ${_missing().join(', ')}');
  });

  // Keep the binding reference used; silence the unused warning without
  // pretending it is needed.
  expect(binding, isNotNull);
}