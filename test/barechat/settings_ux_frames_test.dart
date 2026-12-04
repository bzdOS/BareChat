// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Renders the user settings screen to PNG frames (normal, loading, server
// unavailable; phone and desktop width) so the layout can be judged by eye.
// Frames go to $SETTINGS_SHOTS_DIR when set; the test skips otherwise.
// ignore_for_file: unnecessary_lambdas

import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/ui/user_settings.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart' show ByteData, FontLoader;
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../mocks/mock_matrix_backend.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final outDir = Platform.environment['SETTINGS_SHOTS_DIR'];

  setUpAll(() async {
    if (outDir == null) return;
    final fonts =
        '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts';
    final f = File('$fonts/Roboto-Regular.ttf');
    final loader = FontLoader('Roboto')
      ..addFont(Future.value(ByteData.sublistView(f.readAsBytesSync())));
    await loader.load();
    final ic = File('$fonts/MaterialIcons-Regular.otf');
    final il = FontLoader('MaterialIcons')
      ..addFont(Future.value(ByteData.sublistView(ic.readAsBytesSync())));
    await il.load();
  });

  Future<void> shoot(WidgetTester tester, GlobalKey key, String name) async {
    late List<int> bytes;
    await tester.runAsync(() async {
      final ro =
          key.currentContext!.findRenderObject() as RenderRepaintBoundary;
      final image = await ro.toImage();
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      bytes = data!.buffer.asUint8List();
      image.dispose();
    });
    final d = Directory(outDir!)..createSync(recursive: true);
    File('${d.path}/$name.png').writeAsBytesSync(bytes);
  }

  for (final state in ['normal', 'loading', 'offline']) {
    for (final size in [const Size(390, 844), const Size(1280, 800)]) {
      final w = size.width.toInt();
      testWidgets('frame $state-$w', skip: outDir == null, (tester) async {
        SharedPreferences.setMockInitialValues(<String, Object>{});
        final mock = MockMatrixBackend();
        mock.fakeLogin('alice', 'https://matrix.example.org');
        if (state == 'normal') {
          when(() => mock.getOwnDisplayName()).thenAnswer((_) async => 'Alice');
          when(() => mock.getOwnAvatarUrl()).thenAnswer((_) async => '');
          when(
            () => mock.listCustomProfileFields(),
          ).thenAnswer((_) async => <Map<String, String>>[]);
        } else {
          when(
            () => mock.getOwnDisplayName(),
          ).thenAnswer((_) => Completer<String>().future);
          when(
            () => mock.getOwnAvatarUrl(),
          ).thenAnswer((_) => Completer<String>().future);
          when(
            () => mock.listCustomProfileFields(),
          ).thenAnswer((_) => Completer<List<Map<String, String>>>().future);
        }
        BareChatBackend.injectTestBackend(mock);
        addTearDown(BareChatBackend.resetBackend);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        tester.view.devicePixelRatio = 1.0;

        for (final full in [false, true]) {
          tester.view.physicalSize = full ? Size(size.width, 3400) : size;
          final key = GlobalKey();
          await tester.pumpWidget(
            MaterialApp(
              localizationsDelegates: L10n.localizationsDelegates,
              supportedLocales: L10n.supportedLocales,
              home: RepaintBoundary(key: key, child: const BCUserSettings()),
            ),
          );
          await tester.pump();
          await tester.pump(const Duration(seconds: 2));
          if (state == 'offline') {
            await tester.pump(const Duration(seconds: 40));
            await tester.pump(const Duration(milliseconds: 100));
          }
          if (outDir != null) {
            await shoot(tester, key, '$state-$w${full ? '-full' : ''}');
          }
          // unmount so the pending timeout timers are drained
          await tester.pumpWidget(const SizedBox());
          await tester.pump(const Duration(seconds: 60));
        }
      });
    }
  }
}
