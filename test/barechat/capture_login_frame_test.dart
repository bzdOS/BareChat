// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Resnap of the desktop login screen at e321742 (gate-green-desktop lane). Same hermetic pumping
// convention as capture_510_frame_test.dart: render the real screen widget
// at 1280x800, assert its acceptance content, dump the frame as PNG.
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:barechat/barechat/ui/login.dart';
import 'package:barechat/config/setting_keys.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Decodes [png] and checks the frame is not blank: at least 3 distinct
/// colours, and at least 2% of pixels differ from the most common colour.
Future<bool> pngIsNotBlank(List<int> png) async {
  final codec = await ui.instantiateImageCodec(Uint8List.fromList(png));
  final image = (await codec.getNextFrame()).image;
  final data = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
  final total = image.width * image.height;
  image.dispose();
  final counts = <int, int>{};
  for (var i = 0; i < total; i++) {
    final c = data.getUint32(i * 4);
    counts[c] = (counts[c] ?? 0) + 1;
  }
  final most = counts.values.reduce((a, b) => a > b ? a : b);
  return counts.length >= 3 && (total - most) / total >= 0.02;
}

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
        home: RepaintBoundary(key: repaintKey, child: const BCLogin()),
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
    final notBlank = await tester.runAsync(() => pngIsNotBlank(bytes));
    expect(notBlank, isTrue, reason: 'login frame looks blank');
  });

  testWidgets('not-blank check rejects an all-one-colour 1280x800 frame', (
    tester,
  ) async {
    final blank = await tester.runAsync(() async {
      final rec = ui.PictureRecorder();
      ui.Canvas(rec).drawRect(
        const Rect.fromLTWH(0, 0, 1280, 800),
        ui.Paint()..color = const Color(0xFFFAFAFA),
      );
      final img = await rec.endRecording().toImage(1280, 800);
      final data = await img.toByteData(format: ui.ImageByteFormat.png);
      img.dispose();
      return pngIsNotBlank(data!.buffer.asUint8List());
    });
    expect(blank, isFalse);
  });
}
