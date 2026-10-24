// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Resnap of the desktop login screen at e321742 (gate-green-desktop lane). Same hermetic pumping
// convention as capture_510_frame_test.dart: render the real screen widget
// at 1280x800, assert its acceptance content, dump the frame as PNG.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:barechat/barechat/ui/login.dart';
import 'package:barechat/config/setting_keys.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final repaintKey = GlobalKey();

  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await AppSettings.init(loadWebConfigFile: false);
  });

  testWidgets('capture login frame at 1280x800', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: RepaintBoundary(
          key: repaintKey,
          child: const BCLogin(),
        ),
      ),
    );
    // Explicit pumps instead of pumpAndSettle(): the fire-and-forget
    // microtasks resolve frame-by-frame and toImage()'s GPU flush no
    // longer stalls during teardown (10-16 hang, EXIT=124).
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }

    // Desktop layout (>=1000px): wordmark + explanations + fields; the
    // screen heading is deliberately not repeated here (app bar names the
    // screen), so assert the form instead of the heading.
    expect(find.byType(TextField), findsWidgets);
    expect(find.text('Sign in'), findsWidgets);

    late List<int> bytes;
    await tester.runAsync(() async {
      final renderObject =
          repaintKey.currentContext!.findRenderObject()
              as RenderRepaintBoundary;
      final image = await renderObject.toImage();
      final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
      bytes = byteData!.buffer.asUint8List();
      image.dispose();
    });

    final outDir = Directory(
      Platform.environment['BARECHAT_SHOTS_LINUX'] ?? Directory.systemTemp.path,
    );
    outDir.createSync(recursive: true);

    final now = DateTime.now().toUtc();
    final ts =
        '${now.year}${now.month.toString().padLeft(2, '0')}${now.day.toString().padLeft(2, '0')}-${now.hour.toString().padLeft(2, '0')}${now.minute.toString().padLeft(2, '0')}';
    const sha = 'e321742';
    final filename = '${ts}_${sha}_login.png';
    final path = '${outDir.path}/$filename';
    File(path).writeAsBytesSync(bytes);

    // ignore: avoid_print
    print('FRAME_CAPTURED: $path ${bytes.length} bytes');
    expect(bytes.length, greaterThan(10000));
  });
}
