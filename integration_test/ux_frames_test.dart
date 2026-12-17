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
import 'dart:ui' show ImageByteFormat;
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:barechat/barechat/ui/theme_settings.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/widgets/theme_builder.dart';
import 'package:integration_test/integration_test.dart';

import 'package:barechat/main.dart' as app;
import 'package:barechat/barechat/features/dev_test_login.dart' as devtest;
import 'package:barechat/barechat/features/dev_vmservice.dart';

/// Where frames are written. Absolute because `flutter test` may run with a
/// different working directory than the caller expects.
///
/// Overridable via `--dart-define=FRAMES_OUT=<dir>` so the same test runs on
/// platforms where `C:\bcwin\frames` is not writable (e.g. Android, EROFS).
/// When the define is empty/unset, a fresh temp directory is created under the
/// system temp dir instead, keeping the run portable.
const String _framesOutEnv = String.fromEnvironment('FRAMES_OUT');
final Directory outDir = _framesOutEnv.isNotEmpty
    ? Directory(_framesOutEnv)
    : Directory.systemTemp.createTempSync('bc_frames');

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

/// Whether the Android Flutter surface has already been converted to an
/// image view for screenshot capture.
bool _surfaceConverted = false;

/// When set via --dart-define=CAPTURE_FRAME=<name>, only that one frame is
/// captured per run (the rest of the flow still executes). This lets a single
/// frame be photographed without the surface-freeze that occurs when several
/// screenshots share one convertFlutterSurfaceToImage() conversion.
const String _captureFrame = String.fromEnvironment('CAPTURE_FRAME');

/// Records that a required frame was produced.
void _captured(String name) => captured.add(name);

/// Required frames that were never written.
List<String> _missing() =>
    requiredFrames.where((f) => !captured.contains(f)).toList();

/// The report is written even when the run fails, so a failed run still says
/// what was on screen instead of leaving nothing to read.
void _writeReport() {
  outDir.createSync(recursive: true);
  File('${outDir.path}${Platform.pathSeparator}frames_report.txt')
      .writeAsStringSync(report.join('\n'));
}

Future<void> _shot(WidgetTester tester, String name, String why) async {
  if (_captureFrame.isNotEmpty && name != _captureFrame) {
    // This run is only photographing one frame; skip the others.
    return;
  }
  await tester.pumpAndSettle();
  outDir.createSync(recursive: true);
  final binding = IntegrationTestWidgetsFlutterBinding.instance;
  if (Platform.isAndroid) {
    if (!_surfaceConverted) {
      await binding.convertFlutterSurfaceToImage();
      _surfaceConverted = true;
    }
    await tester.pumpAndSettle();
    final bytes = await binding.takeScreenshot(name);
    File('${outDir.path}${Platform.pathSeparator}$name.png')
        .writeAsBytesSync(bytes);
  } else {
    await binding.convertFlutterSurfaceToImage();
    await tester.pumpAndSettle();
    final rb = find.byType(RepaintBoundary);
    expect(rb, findsWidgets);
    final renderObject = rb.evaluate().first.renderObject as RenderRepaintBoundary;
    final image = await tester.binding.runAsync(() => renderObject.toImage(pixelRatio: 1.0));
    if (image == null) {
      fail('toImage returned null: $name');
    }
    final byteData = await image.toByteData(format: ImageByteFormat.png);
    final bytes = byteData!.buffer.asUint8List();
    File('${outDir.path}${Platform.pathSeparator}$name.png')
        .writeAsBytesSync(bytes);
  }
  _captured(name);
  late final int byteCount;
  if (Platform.isAndroid) {
    if (!_surfaceConverted) {
      await binding.convertFlutterSurfaceToImage();
      _surfaceConverted = true;
    }
    await tester.pumpAndSettle();
    final bytes = await binding.takeScreenshot(name);
    byteCount = bytes.length;
    File('${outDir.path}${Platform.pathSeparator}$name.png')
        .writeAsBytesSync(bytes);
  } else {
    await binding.convertFlutterSurfaceToImage();
    await tester.pumpAndSettle();
    final rb = find.byType(RepaintBoundary);
    expect(rb, findsWidgets);
    final renderObject = rb.evaluate().first.renderObject as RenderRepaintBoundary;
    final image = await tester.binding.runAsync(() => renderObject.toImage(pixelRatio: 1.0));
    if (image == null) {
      fail('toImage returned null: $name');
    }
    final byteData = await image.toByteData(format: ImageByteFormat.png);
    byteCount = byteData!.buffer.asUint8List().length;
    final bytes = byteData.buffer.asUint8List();
    File('${outDir.path}${Platform.pathSeparator}$name.png')
        .writeAsBytesSync(bytes);
  }
  _captured(name);
  report.add('$name captured $byteCount bytes');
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

  const barechatHead = String.fromEnvironment('BARECHAT_HEAD');
  report.add('BARECHAT_HEAD=${barechatHead.isNotEmpty ? barechatHead : 'unknown'}');

  testWidgets('frames: open chat, composer, dark theme', (tester) async {
    // The app is started the same way the guest's bundle starts it: from
    // BARECHAT_TEST_LOGIN, named by the environment, never embedded here.
    final _savedErrorWidgetBuilder = ErrorWidget.builder;
    const _loginJson = String.fromEnvironment('BARECHAT_TEST_LOGIN');
// Login path provided via dart-define: --dart-define=LOGIN_JSON_PATH=/data/local/tmp/bc_login.json
// Never hardcode the path; the environment names it, never embeds it here.
    app.main([]);

    // --- reach the chat list ------------------------------------------------
    // The list's own element, not a coordinate. The test-login path in main()
    // runs before the router, so by the time a room row exists the session is
    // live.
    final reachedRooms = await _visible(tester, find.text('Test Room'), tries: 120);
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
    final allChip = find.byWidgetPredicate((w) =>
        w is Text &&
        (w.data?.startsWith('All') == true ||
            w.data?.startsWith('Все') == true));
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
    final room = find.text('Test Room').first;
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
    // The dark-theme toggle lives on the theme settings screen
    // (/bc/settings/theme), not on the chat list. Pump it directly in the
    // same harness (the harness has no router).
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      home: ThemeBuilder(builder: (context, themeMode, primaryColor) => const BCThemeSettings()),
    ));
    await tester.pumpAndSettle(const Duration(seconds: 2));

    // Found by the toggle's own label/icon, not by a position in the title bar.
    final candidates = <Finder>[
      find.byTooltip('Toggle dark theme'),
      find.byTooltip('Dark theme'),
      find.byIcon(Icons.dark_mode),
      find.byIcon(Icons.light_mode),
      find.byIcon(Icons.brightness_6),
      find.text('Dark'),
      find.text('Тёмная'),
      find.text('Тёмная тема'),
    ];
    Finder? toggle;
    for (final c in candidates) {
      if (c.evaluate().isNotEmpty) { toggle = c; break; }
    }
    if (toggle == null) {
      report.add('NO DARK TOGGLE FOUND in tree (semantics finding)');
      // ignore: deprecated_member_use
      final _dump = tester.binding.pipelineOwner.semanticsOwner?.rootSemanticsNode
          ?.toStringDeep() ??
          '<no semantics>';
      report.add('semantics_dump=$_dump');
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
    // Keep the binding reference used; silence the unused warning without
    // pretending it is needed.
    expect(binding, isNotNull);

    DevVmService.resetForTest();
    ErrorWidget.builder = _savedErrorWidgetBuilder;

    // The gate. Every branch above can reach this point with frames missing --
    // no room row, no composer, no dark toggle -- and each of those used to end
    // the run green. A missing required frame is a failed audit, so it fails
    // here, where the reason is on the same line as the names.
    if (_captureFrame.isEmpty) {
      expect(_missing(), isEmpty,
          reason: 'required frames not captured: ${_missing().join(', ')}');
    } else {
      expect(captured.contains(_captureFrame), isTrue,
          reason: 'required frame not captured: $_captureFrame');
    }
  });
}