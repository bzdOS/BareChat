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
import 'package:barechat/widgets/hub/hub_widget_library.dart';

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

  test('указатель по контракту 08:00: camelCase, mxc_uris опционален', () {
    final pointer = VersionPointer.fromJson(<String, dynamic>{
      'widgetSetVersion': '1.0.0',
      'sha256': 'abc',
      'fallbackText': 'Описание вида недоступно',
    });
    expect(pointer.widgetSetVersion, '1.0.0');
    expect(pointer.mxcUris, isEmpty);
    expect(pointer.toJson(), <String, dynamic>{
      'widgetSetVersion': '1.0.0',
      'sha256': 'abc',
      'fallbackText': 'Описание вида недоступно',
    });

    final withUris = VersionPointer.fromJson(<String, dynamic>{
      'widgetSetVersion': '1.0.0',
      'mxc_uris': <String>['mxc://server/a'],
      'sha256': 'abc',
      'fallbackText': 'Описание вида недоступно',
    });
    expect(withUris.mxcUris, <String>['mxc://server/a']);
    expect(withUris.toJson()['mxc_uris'], <String>['mxc://server/a']);
    expect(
      VersionPointer.fromJson(withUris.toJson()).mxcUris,
      <String>['mxc://server/a'],
    );
    expect(
      VersionPointer.fromJson(<String, dynamic>{
        'widgetSetVersion': '1.0.0',
        'mxc_uris': <String>[],
        'sha256': 'abc',
        'fallbackText': 'Описание вида недоступно',
      }).mxcUris,
      isEmpty,
    );

    expect(
      () => VersionPointer.fromJson(<String, dynamic>{
        'sha256': 'abc',
        'fallbackText': 'x',
      }),
      throwsFormatException,
    );
    expect(
      () => VersionPointer.fromJson(<String, dynamic>{
        'widgetSetVersion': '1.0.0',
        'mxc_uris': null,
        'sha256': 'abc',
        'fallbackText': 'x',
      }),
      throwsFormatException,
    );
  });

  test('словарь первого пакета L2 известен рендереру', () {
    for (final type in <String>[
      'TaskCard',
      'PresenceStrip',
      'LawsCard',
      'JournalRow',
      'HubFallback',
    ]) {
      expect(kKnownWidgetTypes, contains(type), reason: type);
    }
  });

  test('известные типы покрывают библиотеку хаба и фолбэк', () {
    final registered = createHubWidgetLibrary().widgets.keys;
    expect(kKnownWidgetTypes, containsAll(registered));
    expect(kKnownWidgetTypes, contains('HubFallback'));
    expect(kKnownWidgetTypes, contains('Text'));
  });

  test('число версии набора выводится из semver', () {
    expect(widgetSetNumber('1.0.0'), 10000);
    expect(widgetSetNumber('0.9.2'), 902);
    expect(widgetSetNumber('2.3.4'), 20304);
    expect(widgetSetNumber('bad'), isNull);
  });

  test('ключ числа — widget_set_version_num, фантомный не читается', () {
    final package = utf8.encode(
      jsonEncode(<String, dynamic>{
        'widgets': <dynamic>[
          <String, dynamic>{'type': 'Text', 'data': 'x'},
        ],
        'data': <String, dynamic>{},
      }),
    );
    final pointer = VersionPointer(
      widgetSetVersion: '1.0.0',
      sha256: packageSha256(package),
      fallbackText: 'fb',
    );
    final renderer = Renderer(pointer);
    expect(
      renderer
          .render(
            packageBytes: package,
            dataDoc: <String, dynamic>{'widget_set_version_num': 10000},
          )
          .kind,
      RenderResultKind.rendered,
    );
    expect(
      renderer
          .render(
            packageBytes: package,
            dataDoc: <String, dynamic>{'widget_set_version_num': 9999},
          )
          .kind,
      RenderResultKind.fallback,
    );
    expect(
      renderer
          .render(
            packageBytes: package,
            dataDoc: <String, dynamic>{'widget_set_version_number': 9999},
          )
          .kind,
      RenderResultKind.rendered,
    );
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
    await tester.pumpWidget(MaterialApp(home: result.widget));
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
    final result = Renderer(
      pointer,
    ).render(packageBytes: package, dataDoc: <String, dynamic>{});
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
    final result = Renderer(
      pointer,
    ).render(packageBytes: package, dataDoc: <String, dynamic>{'theme': null});
    expect(result.kind, RenderResultKind.fallback);
    expect(result.fallbackText, isNotEmpty);
  });

  testWidgets('несовпадение sha256 пакета → текстовый фолбэк', (tester) async {
    // Реальный File I/O указателя — вне FakeAsync; байты пакета уже в памяти.
    final loaded = await tester.runAsync(() async {
      return await _pointer('pointer.json');
    });
    final pointer = loaded!;
    final package = utf8.encode(jsonEncode({'widgets': <dynamic>[]}));
    final result = Renderer(
      pointer,
    ).render(packageBytes: package, dataDoc: <String, dynamic>{});
    expect(result.kind, RenderResultKind.fallback);
    expect(result.fallbackText, isNotEmpty);
  });

  testWidgets('неизвестная версия набора виджетов → текстовый фолбэк', (
    tester,
  ) async {
    final pointer = VersionPointer(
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

  test('версия набора у клиента: тот же мажор и не старше требуемой', () {
    expect(widgetSetSupported(required: '1.0.0', client: '1.0.0'), isTrue);
    expect(widgetSetSupported(required: '1.2.3', client: '1.3.0'), isTrue);
    expect(widgetSetSupported(required: '1.3.0', client: '1.2.3'), isFalse);
    expect(widgetSetSupported(required: '2.0.0', client: '1.9.9'), isFalse);
    expect(widgetSetSupported(required: 'bad', client: '1.0.0'), isFalse);
  });

  test('глубина JSON считается до разбора', () {
    expect(jsonMaxDepth(utf8.encode('{"a":{"b":[1]}}')), 3);
    expect(jsonMaxDepth(utf8.encode('{"a":"[[[["}')), 1);
    expect(jsonMaxDepth(utf8.encode('[1,[2,[3]]]')), 3);
  });

  test('чтение mxc-потока не превышает лимит', () async {
    final bytes = await readAllLimited(
      Stream.fromIterable(<List<int>>[
        <int>[1, 2],
        <int>[3],
      ]),
      maxSize: 3,
    );
    expect(bytes, <int>[1, 2, 3]);
    await expectLater(
      readAllLimited(
        Stream.fromIterable(<List<int>>[
          <int>[1, 2],
          <int>[3, 4],
        ]),
        maxSize: 3,
      ),
      throwsA(isA<PackageLimitExceeded>()),
    );
  });

  testWidgets('mxc-пакет с верным sha256 рендерится', (tester) async {
    final package = utf8.encode(
      jsonEncode(<String, dynamic>{
        'widgets': <dynamic>[
          <String, dynamic>{'type': 'Text', 'data': 'Из mxc'},
        ],
        'data': <String, dynamic>{},
      }),
    );
    final pointer = VersionPointer(
      widgetSetVersion: '1.0.0',
      mxcUris: const <String>['mxc://server/package'],
      sha256: packageSha256(package),
      fallbackText: 'Описание вида недоступно',
    );
    final result = await Renderer(pointer).renderFromMxc(
      mxcUri: 'mxc://server/package',
      fetch: (_) async => Stream.fromIterable(<List<int>>[
        package.sublist(0, 10),
        package.sublist(10),
      ]),
      dataDoc: <String, dynamic>{},
    );
    expect(result.kind, RenderResultKind.rendered);
    await tester.pumpWidget(MaterialApp(home: result.widget));
    expect(find.text('Text: Из mxc'), findsOneWidget);
  });

  testWidgets('mxc-пакет сверх лимита размера → текстовый фолбэк', (
    tester,
  ) async {
    final pointer = VersionPointer(
      widgetSetVersion: '1.0.0',
      mxcUris: const <String>['mxc://server/huge'],
      sha256: 'deadbeef',
      fallbackText: 'Описание вида недоступно',
    );
    final half = List<int>.filled(kMaxPackageSize ~/ 2 + 1, 0);
    final result = await Renderer(pointer).renderFromMxc(
      mxcUri: 'mxc://server/huge',
      fetch: (_) async => Stream.fromIterable(<List<int>>[half, half]),
      dataDoc: <String, dynamic>{},
    );
    expect(result.kind, RenderResultKind.fallback);
    expect(result.fallbackText, 'Описание вида недоступно');
  });

  testWidgets('mxc-пакет с чужим sha256 → текстовый фолбэк', (tester) async {
    final package = utf8.encode(
      jsonEncode(<String, dynamic>{
        'widgets': <dynamic>[],
        'data': <String, dynamic>{},
      }),
    );
    final pointer = VersionPointer(
      widgetSetVersion: '1.0.0',
      mxcUris: const <String>['mxc://server/bad'],
      sha256: 'deadbeef',
      fallbackText: 'Описание вида недоступно',
    );
    final result = await Renderer(pointer).renderFromMxc(
      mxcUri: 'mxc://server/bad',
      fetch: (_) async => Stream.fromIterable(<List<int>>[package]),
      dataDoc: <String, dynamic>{},
    );
    expect(result.kind, RenderResultKind.fallback);
    expect(result.fallbackText, isNotEmpty);
  });

  testWidgets('пакет глубже лимита → текстовый фолбэк', (tester) async {
    final package = utf8.encode(
      '${'[' * (kMaxPackageDepth + 1)}${']' * (kMaxPackageDepth + 1)}',
    );
    final pointer = VersionPointer(
      widgetSetVersion: '1.0.0',
      mxcUris: const <String>[],
      sha256: packageSha256(package),
      fallbackText: 'Описание вида недоступно',
    );
    final result = Renderer(
      pointer,
    ).render(packageBytes: package, dataDoc: <String, dynamic>{});
    expect(result.kind, RenderResultKind.fallback);
    expect(result.fallbackText, isNotEmpty);
  });

  testWidgets('клиенту не хватает версии набора → текст из описания', (
    tester,
  ) async {
    final pointer = VersionPointer(
      widgetSetVersion: '1.0.0',
      mxcUris: const <String>[],
      sha256: 'deadbeef',
      fallbackText: 'Версия набора виджетов не поддерживается',
    );
    final result = Renderer(
      pointer,
      clientWidgetSetVersion: '0.9.0',
    ).render(packageBytes: utf8.encode('{}'), dataDoc: <String, dynamic>{});
    expect(result.kind, RenderResultKind.fallback);
    expect(result.fallbackText, 'Версия набора виджетов не поддерживается');
    await tester.pumpWidget(MaterialApp(home: Text(result.fallbackText)));
    expect(
      find.text('Версия набора виджетов не поддерживается'),
      findsOneWidget,
    );
  });
}
