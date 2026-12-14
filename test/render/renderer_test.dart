// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// START_RENDERER_TEST
/// purpose: Проверка каркаса рендерера rfw (lib/render/): правило
///   «одно число ↔ semver», загрузка указателя и пакета из ЛОКАЛЬНЫХ
///   файлов, предусловия рендера (sha256 до рендера, null запрещён,
///   лимиты), фолбэк fallback_text при неизвестном виджете/пакете/версии.
/// intent: экран никогда не пуст — при любой неудаче показывается
///   fallback_text из указателя.
// END_RENDERER_TEST
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:barechat/render/preconditions.dart';
import 'package:barechat/render/renderer.dart';
import 'package:barechat/render/semver_rule.dart';
import 'package:barechat/render/version_pointer.dart';

const _samples = 'lib/render/samples';

Future<VersionPointer> _pointer(String name) async {
  return Renderer.loadPointer(File('$_samples/$name'));
}

void main() {
  test('число = major·10000 + minor·100 + patch (minor, patch ≤ 99)', () {
    expect(Semver.tryParse('1.2.3')!.asNumber, 10203);
    expect(Semver.tryParse('1.99.99')!.asNumber, 19999);
    expect(Semver.tryParse('0.0.0')!.asNumber, 0);
    expect(Semver.tryParse('1.100.0'), isNull);
    expect(Semver.tryParse('not-a-version'), isNull);
  });

  test('число, расходящееся с semver — повреждение (divergence)', () {
    expect(checkNumberVsSemver('1.2.3', 10203), SemverCheck.ok);
    expect(checkNumberVsSemver('1.2.3', 10204), SemverCheck.divergence);
    expect(checkNumberVsSemver('1.2.3', null), SemverCheck.ok);
    expect(checkNumberVsSemver('bad', 1), SemverCheck.unparseable);
  });

  testWidgets('указатель и пакет из локальных файлов рендерятся', (
    tester,
  ) async {
    // Реальный File I/O не доставляется в FakeAsync: грузим фикстуры вне него.
    final loaded = await tester.runAsync(() async {
      final pointer = await _pointer('pointer.json');
      final package = await Renderer.loadPackage(
        File('$_samples/simple_description.json'),
      );
      return (pointer: pointer, package: package);
    });
    final data = loaded!;
    final pointer = data.pointer;
    final package = data.package;
    final result = Renderer(pointer).render(
      packageBytes: package,
      dataDoc: <String, dynamic>{'theme': 'light'},
    );
    expect(result.kind, RenderResultKind.rendered);
    await tester.pumpWidget(MaterialApp(home: result.widget!));
    expect(find.text('Text: Добро пожаловать в чат'), findsOneWidget);
    expect(
      find.text('Text: Локальное описание вида, рfw-каркас'),
      findsOneWidget,
    );
  });

  testWidgets('неизвестный виджет → текстовый фолбэк, экран не пуст', (
    tester,
  ) async {
    // Реальный File I/O не доставляется в FakeAsync: грузим фикстуры вне него.
    final loaded = await tester.runAsync(() async {
      final pointer = await _pointer('pointer.json');
      final package = await Renderer.loadPackage(
        File('$_samples/unknown_widget.json'),
      );
      return (pointer: pointer, package: package);
    });
    final data = loaded!;
    final pointer = data.pointer;
    final package = data.package;
    final result = Renderer(pointer).render(
      packageBytes: package,
      dataDoc: <String, dynamic>{},
    );
    expect(result.kind, RenderResultKind.fallback);
    expect(result.fallbackText, 'Описание вида недоступно');
    await tester.pumpWidget(
      MaterialApp(home: result.widget ?? Text(result.fallbackText)),
    );
    expect(find.text('Описание вида недоступно'), findsOneWidget);
  });

  testWidgets('null в данных → текстовый фолбэк', (tester) async {
    // Реальный File I/O не доставляется в FakeAsync: грузим фикстуры вне него.
    final loaded = await tester.runAsync(() async {
      final pointer = await _pointer('pointer.json');
      final package = await Renderer.loadPackage(
        File('$_samples/simple_description.json'),
      );
      return (pointer: pointer, package: package);
    });
    final data = loaded!;
    final pointer = data.pointer;
    final package = data.package;
    final result = Renderer(pointer).render(
      packageBytes: package,
      dataDoc: <String, dynamic>{'theme': null},
    );
    expect(result.kind, RenderResultKind.fallback);
    expect(result.fallbackText, isNotEmpty);
  });

  testWidgets('несовпадение sha256 пакета → текстовый фолбэк', (
    tester,
  ) async {
    // Реальный File I/O указателя — вне FakeAsync; байты пакета уже в памяти.
    final loaded = await tester.runAsync(() async {
      return await _pointer('pointer.json');
    });
    final pointer = loaded!;
    final package = utf8.encode(jsonEncode({'widgets': <dynamic>[]}));
    final result = Renderer(pointer).render(
      packageBytes: package,
      dataDoc: <String, dynamic>{},
    );
    expect(result.kind, RenderResultKind.fallback);
    expect(result.fallbackText, isNotEmpty);
  });

  testWidgets('неизвестная версия набора виджетов → текстовый фолбэк', (
    tester,
  ) async {
    final pointer = VersionPointer(
      designVersion: '0.9.0',
      widgetSet: 'barechat',
      widgetSetVersion: 'bad-version',
      mxcUris: const [],
      sha256: 'deadbeef',
      fallbackText: 'Неизвестный набор виджетов',
    );
    final result = Renderer(pointer).render(
      packageBytes: utf8.encode(jsonEncode({'widgets': <dynamic>[]})),
      dataDoc: <String, dynamic>{},
    );
    expect(result.kind, RenderResultKind.fallback);
    expect(result.fallbackText, 'Неизвестный набор виджетов');
  });
}
