// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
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
      final pointer = await Renderer.loadPointer(File('$_samples/pointer.json'));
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

    await tester.pumpWidget(MaterialApp(home: result.widget!));
    await tester.pumpAndSettle();

    await expectLater(
      find.byType(Column),
      matchesGoldenFile('goldens/render_sample_linux.png'),
    );
  });
}