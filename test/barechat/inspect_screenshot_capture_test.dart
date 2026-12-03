// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:ui' as ui;

import 'package:barechat/barechat/features/dev_inspect_server.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Future<ui.Image> _solid(int w, int h, Color c) async {
  final rec = ui.PictureRecorder();
  Canvas(rec).drawRect(
    Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
    Paint()..color = c,
  );
  return rec.endRecording().toImage(w, h);
}

/// RGB of pixel (x, y).
Future<List<int>> _pixel(ui.Image img, int x, int y) async {
  final d = (await img.toByteData(format: ui.ImageByteFormat.rawRgba))!;
  final o = (y * img.width + x) * 4;
  return [d.getUint8(o), d.getUint8(o + 1), d.getUint8(o + 2)];
}

void main() {
  testWidgets('a throwing root capture falls back to the boundary and logs', (
    tester,
  ) async {
    final logs = <Map<String, Object?>>[];
    final img = await tester.runAsync(() async {
      return DevInspectServer.captureScreenshotImage(
        captureRoot: () async => throw StateError('root boom'),
        captureBoundary: () => _solid(3, 2, const Color(0xFF00FF00)),
        log: logs.add,
      );
    });
    expect(img, isNotNull);
    expect(img!.width, 3);
    expect(logs, hasLength(1));
    expect(logs.single['error'], contains('root boom'));
  });

  testWidgets('no boundary but a root layer still yields an image', (
    tester,
  ) async {
    final img = await tester.runAsync(() async {
      return DevInspectServer.captureScreenshotImage(
        captureRoot: () => _solid(4, 4, const Color(0xFF0000FF)),
        captureBoundary: null,
        log: (_) {},
      );
    });
    expect(img, isNotNull);
    expect(img!.width, 4);
  });

  testWidgets('neither source gives null (the caller answers 503)', (
    tester,
  ) async {
    final img = await DevInspectServer.captureScreenshotImage(
      captureRoot: null,
      captureBoundary: null,
      log: (_) {},
    );
    expect(img, isNull);
  });

  testWidgets('the root capture of the real view contains an open dialog', (
    tester,
  ) async {
    const dialogColor = Color(0xFFFF00FF);
    late BuildContext ctx;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (c) {
            ctx = c;
            return const Scaffold(backgroundColor: Color(0xFFFFFFFF));
          },
        ),
      ),
    );
    showDialog<void>(
      context: ctx,
      builder: (_) => const Dialog(
        backgroundColor: dialogColor,
        child: SizedBox(key: Key('dlg'), width: 200, height: 100),
      ),
    );
    await tester.pumpAndSettle();
    final rect = tester.getRect(find.byKey(const Key('dlg')));
    final view = tester.binding.renderViews.first;
    final dpr = view.flutterView.devicePixelRatio;
    final img = await tester.runAsync(() async {
      return DevInspectServer.captureScreenshotImage(
        captureRoot: DevInspectServer.rootLayerCapture(view),
        captureBoundary: null,
        log: (_) {},
      );
    });
    expect(img, isNotNull);
    final inDialog = await tester.runAsync(
      () => _pixel(
        img!,
        (rect.center.dx * dpr).round(),
        (rect.center.dy * dpr).round(),
      ),
    );
    final outside = await tester.runAsync(() => _pixel(img!, 1, 1));
    expect(inDialog, [0xFF, 0x00, 0xFF]);
    expect(outside, isNot([0xFF, 0x00, 0xFF]));
  });
}
