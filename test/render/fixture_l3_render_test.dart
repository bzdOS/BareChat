// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// START_FIXTURE_L3_RENDER_TEST
/// purpose: Приёмка L3 на фикстуре набора: пакет вида рендерится клиентом
///   поимённо по 10 ролям (view/by_role внутри data, указатель по контракту
///   08:00). Каталог фикстуры задаётся окружением BC_L3_FIXTURE, чтобы путь
///   не жил в репо; без него тест пропускается.
/// intent: Раскладка серверного пакета и словарь клиента сходятся, а не
///   только «что-то отрисовалось».
// END_FIXTURE_L3_RENDER_TEST
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:barechat/render/renderer.dart';
import 'package:barechat/render/version_pointer.dart';

void main() {
  final fixtureDir = Platform.environment['BC_L3_FIXTURE'];

  test('L3: пакет фикстуры рендерится поимённо по 10 ролям', () {
    if (fixtureDir == null || fixtureDir.isEmpty) {
      markTestSkipped('BC_L3_FIXTURE не задан');
      return;
    }
    final pointer = VersionPointer.fromJson(
      jsonDecode(File('$fixtureDir/pointer.json').readAsStringSync())
          as Map<String, dynamic>,
    );
    final packageBytes = File('$fixtureDir/view-package.json').readAsBytesSync();
    final package =
        jsonDecode(utf8.decode(packageBytes)) as Map<String, dynamic>;
    final data = package['data'];
    expect(data, isA<Map<String, dynamic>>(), reason: 'data пакета');
    final dataMap = data as Map<String, dynamic>;
    final byRole = dataMap['by_role'];
    expect(byRole, isA<Map<String, dynamic>>());
    expect(dataMap.containsKey('view'), isTrue);
    final widgets = (package['widgets'] as List).cast<Map<String, dynamic>>();

    final result = Renderer(pointer).render(
      packageBytes: packageBytes,
      dataDoc: dataMap,
    );
    expect(result.kind, RenderResultKind.rendered, reason: 'весь пакет');

    final column = result.widget as Column;
    expect(column.children.length, widgets.length);
    final roles = <String>{};
    for (var i = 0; i < widgets.length; i++) {
      final role = widgets[i]['role'] as String;
      final type = widgets[i]['type'] as String;
      roles.add(role);
      expect((byRole as Map<String, dynamic>)[role], type, reason: role);
      final text = (column.children[i] as Text).data as String;
      expect(text.startsWith('$type: '), isTrue, reason: 'роль $role');
      // ignore: avoid_print
      print('CLIENT_RENDER_RESULT=rendered role=$role type=$type');
    }
    expect(roles.length, 10);
    final byRoleKeys = (byRole as Map<String, dynamic>).keys.toSet();
    expect(roles, byRoleKeys);
  });
}
