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

/// START_RENDERER_GOLDEN_PLATFORM
/// purpose: Голден выбирается по суффиксу платформы прогона: Linux
///   проверяет существующие *_linux.png, Android/Мак — свои
///   *_android.png/*_mac.png. Голдена своей платформы нет при прогоне на
///   ней = FAIL, а не молчаливый зелёный: замок падает, когда исчезает
///   цель (снимок удалили или забыли снять).
/// intent: один и тот же файл описания принимается на каждой платформе
///   своим снимком, и пропажа снимка не выглядит как пройденный прогон.
/// END_RENDERER_GOLDEN_PLATFORM

/// Ключ — `Platform.operatingSystem` прогона, значение — суффикс голдена.
const Map<String, String> _goldenPlatforms = <String, String>{
  'linux': 'linux',
  'android': 'android',
  'macos': 'mac',
};

String? _platformSuffix() => _goldenPlatforms[Platform.operatingSystem];

/// Путь голдена своей платформы. Отсутствующий файл на поддерживаемой
/// платформе валит тест с командой снятия, а не проходит пустым.
String _golden(String base) {
  final suffix = _platformSuffix();
  if (suffix == null) {
    fail(
      'no golden suffix for ${Platform.operatingSystem} '
      '(known: ${_goldenPlatforms.keys.join(', ')})',
    );
  }
  final path = 'goldens/${base}_$suffix.png';
  // matchesGoldenFile resolves against this test file's directory; the
  // existence lock must look at the same file, not at the project root.
  if (!File('test/render/$path').existsSync()) {
    fail(
      'golden $path is missing for ${Platform.operatingSystem}: '
      'capture it with test/render/capture_goldens.sh (test/render/README.md)',
    );
  }
  return path;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'golden: sample renders on ${Platform.operatingSystem}',
    skip: _platformSuffix() == null,
    (tester) async {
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
      matchesGoldenFile(_golden('render_sample')),
    );
  });

  /// START_RENDERER_GOLDEN_VERSION
  /// purpose: Снимок фолбэка версии: клиенту не хватает версии набора из
  ///   указателя (major 2 против клиентского 1) — показывается текст из
  ///   описания, не пустой экран.
  /// END_RENDERER_GOLDEN_VERSION
  testWidgets(
    'golden: version fallback on ${Platform.operatingSystem}',
    skip: _platformSuffix() == null,
    (tester) async {
    tester.view.physicalSize = const Size(800, 600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final pointer = VersionPointer(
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
      matchesGoldenFile(_golden('render_version_fallback')),
    );
  });
}
