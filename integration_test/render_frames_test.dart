// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// START_RENDER_FRAMES_TEST
/// purpose: V3-кадры рендерера как свидетельство приёмки: три экрана
///   (sample, фолбэк версии, неизвестный виджет) снимаются в PNG только
///   после проверки, что на экране именно они (find.text до захвата).
/// intent: кадр, снятый до появления нужного экрана, не считается
///   свидетельством: тест падает, а не отдаёт правдоподобный PNG.
/// END_RENDER_FRAMES_TEST
library;

import 'dart:convert';
import 'dart:io';
import 'dart:ui' show ImageByteFormat;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'package:barechat/render/renderer.dart';
import 'package:barechat/render/version_pointer.dart';

/// Куда писать кадры. На устройстве репозитория нет, поэтому содержимое
/// сэмплов передаётся с хоста через --dart-define (см. harness
/// test/render/capture_goldens.sh); в дереве оно читается из файлов.
const String _framesOutEnv = String.fromEnvironment('FRAMES_OUT');
const String _pointerJson = String.fromEnvironment('POINTER_JSON');
const String _sampleJson = String.fromEnvironment('SAMPLE_JSON');
const String _unknownJson = String.fromEnvironment('UNKNOWN_JSON');

final Directory outDir = _framesOutEnv.isNotEmpty
    ? Directory(_framesOutEnv)
    : Directory.systemTemp.createTempSync('bc_render_frames');

/// Обязательные кадры: пропуск любого валит прогон в конце.
const List<String> requiredFrames = <String>[
  'frame1_sample',
  'frame2_version_fallback',
  'frame3_unknown_widget',
];

final Set<String> captured = <String>{};

String _sample(String name, String define) {
  if (define.isNotEmpty) return define;
  return File('lib/render/samples/$name').readAsStringSync();
}

Future<void> _shot(
  WidgetTester tester,
  String name,
  String shownText,
) async {
  await tester.pumpAndSettle();
  expect(
    find.text(shownText),
    findsWidgets,
    reason: 'экран $name не на экране до захвата',
  );
  final boundary = find
      .byType(RepaintBoundary)
      .evaluate()
      .first
      .renderObject as RenderRepaintBoundary;
  final image = await tester.binding.runAsync(
    () => boundary.toImage(pixelRatio: 1.0),
  );
  expect(image, isNotNull, reason: 'toImage $name');
  final bytes = (await image!.toByteData(
    format: ImageByteFormat.png,
  ))!.buffer.asUint8List();
  outDir.createSync(recursive: true);
  File('${outDir.path}/$name.png').writeAsBytesSync(bytes);
  captured.add(name);
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('render frames: 3 кадра как свидетельство', (tester) async {
    tester.view.physicalSize = const Size(800, 600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final pointer = VersionPointer.fromJson(
      jsonDecode(_sample('pointer.json', _pointerJson)) as Map<String, dynamic>,
    );
    final sample = utf8.encode(_sample('simple_description.json', _sampleJson));
    final unknown = utf8.encode(_sample('unknown_widget.json', _unknownJson));

    final rendered = Renderer(
      pointer,
    ).render(packageBytes: sample, dataDoc: <String, dynamic>{'theme': 'light'});
    expect(rendered.kind, RenderResultKind.rendered);
    await tester.pumpWidget(MaterialApp(home: rendered.widget));
    await _shot(tester, 'frame1_sample', 'Text: Добро пожаловать в чат');

    final oldPointer = VersionPointer(
      widgetSetVersion: '2.0.0',
      mxcUris: const <String>[],
      sha256: 'deadbeef',
      fallbackText: 'Версия набора виджетов не поддерживается',
    );
    final fallback = Renderer(oldPointer).render(
      packageBytes: utf8.encode('{}'),
      dataDoc: <String, dynamic>{},
    );
    expect(fallback.kind, RenderResultKind.fallback);
    await tester.pumpWidget(
      MaterialApp(home: Center(child: Text(fallback.fallbackText))),
    );
    await _shot(
      tester,
      'frame2_version_fallback',
      'Версия набора виджетов не поддерживается',
    );

    final unknownResult = Renderer(
      pointer,
    ).render(packageBytes: unknown, dataDoc: <String, dynamic>{});
    expect(unknownResult.kind, RenderResultKind.fallback);
    await tester.pumpWidget(
      MaterialApp(home: Text(unknownResult.fallbackText)),
    );
    await _shot(tester, 'frame3_unknown_widget', 'Описание вида недоступно');

    expect(
      requiredFrames.where((f) => !captured.contains(f)),
      isEmpty,
      reason: 'кадры не сняты: $outDir',
    );
  });
}
