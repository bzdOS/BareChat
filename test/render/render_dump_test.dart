// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// START_RENDERER_DUMP_TEST
/// purpose: V2-гейт рендерера: дамп дерева виджетов и семантики описания,
///   стабильный x3 (три независимых прогона дают идентичный дамп), и
///   платформо-независимый страж структуры и фолбэка. В дамп входят только
///   типы виджетов, тексты и семантические метки — ни размеров, ни
///   координат, ни шрифтовых метрик, поэтому он один и тот же на Linux,
///   Android и Маке, а не «одинаковый на вид».
/// intent: изменение структуры экрана или потеря текста фолбэка видны
///   диффом дампа, а не только пиксельным голденом одной платформы.
/// END_RENDERER_DUMP_TEST
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:barechat/render/renderer.dart';
import 'package:barechat/render/version_pointer.dart';

const _samples = 'lib/render/samples';

/// Дамп дерева: отступ по глубине, тип виджета, текст и семантическая
/// метка. Позиции и размеры не входят намеренно (см. контракт выше).
String dumpTree(WidgetTester tester, Element root) {
  final buf = StringBuffer();
  void walk(Element e, int depth) {
    final w = e.widget;
    final name = w.runtimeType.toString();
    final extra = <String>[];
    if (w is Text) {
      final t = w.data ?? w.textSpan?.toPlainText();
      if (t != null && t.isNotEmpty) extra.add('text="$t"');
    }
    if (w is RichText) {
      final t = w.text.toPlainText();
      if (t.isNotEmpty) extra.add('text="$t"');
    }
    if (w is Semantics) {
      final label = w.properties.label;
      if (label != null && label.isNotEmpty) extra.add('label="$label"');
    }
    buf.writeln(
      '${'  ' * depth}$name${extra.isEmpty ? '' : ' ${extra.join(' ')}'}',
    );
    e.visitChildren((c) => walk(c, depth + 1));
  }

  walk(root, 0);
  return buf.toString();
}

/// Один прогон: рендер пакета, показ виджета (или текста фолбэка) и дамп.
Future<String> _oneRun(
  WidgetTester tester, {
  required List<int> packageBytes,
  required dynamic dataDoc,
  required VersionPointer pointer,
}) async {
  final result = Renderer(
    pointer,
  ).render(packageBytes: packageBytes, dataDoc: dataDoc);
  final shown = result.widget ?? Text(result.fallbackText);
  await tester.pumpWidget(
    Directionality(textDirection: TextDirection.ltr, child: shown),
  );
  await tester.pumpAndSettle();
  final shownElement = tester.allElements.firstWhere((e) => e.widget == shown);
  return dumpTree(tester, shownElement);
}

Future<VersionPointer> _pointer() =>
    Renderer.loadPointer(File('$_samples/pointer.json'));

Future<List<int>> _package(String name) =>
    Renderer.loadBundle(File('$_samples/$name'));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('дамп дерева стабилен x3: sample', (tester) async {
    final loaded = await tester.runAsync(() async {
      return (pointer: await _pointer(), package: await _package('simple_description.json'));
    });
    final data = loaded!;
    final dumps = <String>[];
    for (var i = 0; i < 3; i++) {
      dumps.add(
        await _oneRun(
          tester,
          pointer: data.pointer,
          packageBytes: data.package,
          dataDoc: <String, dynamic>{'theme': 'light'},
        ),
      );
    }
    expect(dumps[1], dumps[0], reason: 'прогон 2 против 1');
    expect(dumps[2], dumps[0], reason: 'прогон 3 против 1');
  });

  testWidgets('дамп дерева стабилен x3: фолбэк версии', (tester) async {
    final pointer = VersionPointer(
      widgetSetVersion: '2.0.0',
      mxcUris: const <String>[],
      sha256: 'deadbeef',
      fallbackText: 'Версия набора виджетов не поддерживается',
    );
    final dumps = <String>[];
    for (var i = 0; i < 3; i++) {
      dumps.add(
        await _oneRun(
          tester,
          pointer: pointer,
          packageBytes: utf8.encode('{}'),
          dataDoc: <String, dynamic>{},
        ),
      );
    }
    expect(dumps[1], dumps[0], reason: 'прогон 2 против 1');
    expect(dumps[2], dumps[0], reason: 'прогон 3 против 1');
  });

  testWidgets('страж структуры: sample даёт Column с двумя Text', (
    tester,
  ) async {
    final loaded = await tester.runAsync(() async {
      return (pointer: await _pointer(), package: await _package('simple_description.json'));
    });
    final data = loaded!;
    final dump = await _oneRun(
      tester,
      pointer: data.pointer,
      packageBytes: data.package,
      dataDoc: <String, dynamic>{'theme': 'light'},
    );
    final lines = dump.split('\n').where((l) => l.isNotEmpty).toList();
    final structure = lines.map((l) => l.trim().split(' ').first).toList();
    expect(
      structure,
      <String>['Column', 'Text', 'RichText', 'Text', 'RichText'],
      reason: dump,
    );
    expect(dump, contains('text="Text: Добро пожаловать в чат"'));
    expect(dump, contains('text="Text: Локальное описание вида, рfw-каркас"'));
  });

  testWidgets('страж фолбэка: неизвестный виджет не даёт пустой экран', (
    tester,
  ) async {
    final loaded = await tester.runAsync(() async {
      return (pointer: await _pointer(), package: await _package('unknown_widget.json'));
    });
    final data = loaded!;
    final dump = await _oneRun(
      tester,
      pointer: data.pointer,
      packageBytes: data.package,
      dataDoc: <String, dynamic>{},
    );
    expect(dump, contains('text="Описание вида недоступно"'), reason: dump);
    expect(dump.trim(), isNotEmpty);
  });
}
