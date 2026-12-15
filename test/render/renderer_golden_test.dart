// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:barechat/render/renderer.dart';
import 'package:barechat/render/version_pointer.dart';

const _samples = 'lib/render/samples';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('golden: sample renders on Linux', (tester) async {
    tester.view.physicalSize = const Size(800, 600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final loaded = await tester.runAsync(() async {
      final pointer = await Renderer.loadPointer(
        File('$_samples/pointer.json'),
      );
      final package = await Renderer.loadBundle(
        File('$_samples/simple_description.json'),
      );
      return (pointer: pointer, package: package);
    });
    final data = loaded!;
    final result = Renderer(data.pointer).render(
      packageBytes: data.package,
      dataDoc: <String, dynamic>{'theme': 'light'},
    );
    expect(result.kind, RenderResultKind.rendered);

    await tester.pumpWidget(MaterialApp(home: result.widget));
    await tester.pumpAndSettle();

    await expectLater(
      find.byType(Column),
      matchesGoldenFile('goldens/render_sample_linux.png'),
    );
  });

  /// START_RENDERER_GOLDEN_VERSION
  /// purpose: Снимок фолбэка версии: клиенту не хватает версии набора из
  ///   указателя (major 2 против клиентского 1) — показывается текст из
  ///   описания, не пустой экран.
  /// END_RENDERER_GOLDEN_VERSION
  testWidgets('golden: version fallback on Linux', (tester) async {
    tester.view.physicalSize = const Size(800, 600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final pointer = VersionPointer(
      designVersion: '0.9.0',
      widgetSet: 'barechat',
      widgetSetVersion: '2.0.0',
      mxcUris: const <String>[],
      sha256: 'deadbeef',
      fallbackText: 'Версия набора виджетов не поддерживается',
    );
    final result = Renderer(
      pointer,
    ).render(packageBytes: utf8.encode('{}'), dataDoc: <String, dynamic>{});
    expect(result.kind, RenderResultKind.fallback);

    await tester.pumpWidget(
      MaterialApp(home: Center(child: Text(result.fallbackText))),
    );
    await tester.pumpAndSettle();

    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/render_version_fallback_linux.png'),
    );
  });
}
