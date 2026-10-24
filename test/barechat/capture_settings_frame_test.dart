// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Resnap of the desktop user-settings screen at e321742 (dispatch
// (gate-green-desktop lane). Pumping
// convention mirrors custom_profile_fields_test.dart (real BCUserSettings
// widget, local FFI, no network).
import 'dart:io';
import 'dart:ui' as ui;

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/barechat/ui/user_settings.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final repaintKey = GlobalKey();

  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await BareChatBackend().init(dbPath: null);
  });

  tearDown(BareChatBackend.resetBackend);

  testWidgets('capture settings frame at 1280x800', (tester) async {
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
          child: const BCUserSettings(),
        ),
      ),
    );
    // The page spins until both guarded profile fields settle; each is
    // bounded at 25s (user_settings.dart _profileFieldTimeout) and the
    // fixture backend never answers, so the pump must advance past 25s of
    // fake time for the fallback content to render. One-second steps let
    // the timeout timer fire inside the loop.
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(seconds: 1));
    }

    expect(find.byType(BCUserSettings), findsOneWidget);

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
    final filename = '${ts}_${sha}_settings.png';
    final path = '${outDir.path}/$filename';
    File(path).writeAsBytesSync(bytes);

    // ignore: avoid_print
    print('FRAME_CAPTURED: $path ${bytes.length} bytes');
    expect(bytes.length, greaterThan(10000));
  });
}
