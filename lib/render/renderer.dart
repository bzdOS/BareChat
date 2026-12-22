// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// START_RENDERER
/// purpose: Каркас рендерера rfw в клиенте: загрузка пакета вида из
///   ЛОКАЛЬНОГО файла или mxc-вложения (транспорт инжектится), сверка
///   указателя-версии (§3.1), рендер локальными виджетами или текстовый
///   фолбэк. Запись из интерфейса не делается: после события чтения из
///   интерфейса кнопка уходит в ядро обычным читающим событием onEvent.
// END_RENDERER
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';

import 'package:barechat/render/preconditions.dart';
import 'package:barechat/render/semver_rule.dart';
import 'package:barechat/render/version_pointer.dart';
import 'package:barechat/widgets/hub/hub_widget_library.dart';
import 'package:barechat/widgets/hub/widget_vocab.dart';

/// Дескриптор одного виджета описания: тип + данные.
class WidgetDescriptor {
  final String type;
  final dynamic data;
  WidgetDescriptor({required this.type, required this.data});
}

/// Описание вида: дерево виджетов + динамические данные.
class RfwDescription {
  final List<WidgetDescriptor> widgets;
  final dynamic data;
  RfwDescription({required this.widgets, required this.data});

  factory RfwDescription.fromJson(Map<String, dynamic> json) {
    final widgets = <WidgetDescriptor>[];
    for (final raw in (json['widgets'] as List? ?? const <dynamic>[])) {
      if (raw is Map<dynamic, dynamic>) {
        final type = raw['type'];
        widgets.add(
          WidgetDescriptor(type: type is String ? type : '', data: raw['data']),
        );
      }
    }
    return RfwDescription(widgets: widgets, data: json['data']);
  }
}

/// Результат рендера.
enum RenderResultKind { rendered, fallback }

class RenderResult {
  final RenderResultKind kind;
  final Widget? widget;
  final String fallbackText;

  RenderResult.rendered(this.widget)
    : kind = RenderResultKind.rendered,
      fallbackText = '';
  RenderResult.fallback(this.fallbackText)
    : kind = RenderResultKind.fallback,
      widget = null;
}

/// Базовые типы rfw-ядра, которые рендерер строит сам (не из словаря хаба).
const Set<String> _kBaseWidgetTypes = <String>{'Text', 'Column', 'Row'};

/// Локально известные виджеты: базовые rfw-типы + словарь хаба + фолбэк.
/// Словарь хаба берётся из одного источника с сервером
/// (`lib/widgets/hub/widget_vocab.dart`, генерируется из WIDGETS.md), поэтому
/// набор известных имён не может разойтись с зарегистрированными билдерами
/// `createHubWidgetLibrary()`.
const Set<String> kKnownWidgetTypes = <String>{
  ..._kBaseWidgetTypes,
  ...kHubWidgetNames,
  'HubFallback',
};

/// Версия набора виджетов у клиента (semver): с ней сверяется указатель.
/// Это версия самой библиотеки виджетов, второй копии числа нет.
const String kClientWidgetSetVersion = hubWidgetSetVersion;

/// Доставка байтов mxc-вложения: рендерер в сеть не ходит, транспорт
/// инжектится вызывающим (после ADR шва).
typedef MxcPackageFetcher = Future<Stream<List<int>>> Function(String mxcUri);

/// Рендерер rfw. Все проверки §3.1 проходят до первого пикселя.
class Renderer {
  final VersionPointer pointer;

  /// Версия набора виджетов у клиента для сверки с указателем.
  final String clientWidgetSetVersion;

  Renderer(
    this.pointer, {
    this.clientWidgetSetVersion = kClientWidgetSetVersion,
  });

  /// Указатель-версия из локального файла.
  static Future<VersionPointer> loadPointer(File file) async {
    final json = jsonDecode(await file.readAsString()) as Map<dynamic, dynamic>;
    return VersionPointer.fromJson(json.cast<String, dynamic>());
  }

  /// Пакет вида из локального файла.
  static Future<List<int>> loadPackage(File file) async => file.readAsBytes();

  /// Пакет вида из локального файла (rfw-бандл): чтение байтов описания.
  /// Код описания не исполняется — только данные.
  static Future<List<int>> loadBundle(File file) async => loadPackage(file);

  /// Пакет вида из mxc-вложения: байты читаются потоком с лимитом размера,
  /// сверх лимита остаток потока не читается. Код описания не исполняется.
  static Future<List<int>> loadPackageFromMxc(
    String mxcUri, {
    required MxcPackageFetcher fetch,
    int maxSize = kMaxPackageSize,
  }) async {
    final stream = await fetch(mxcUri);
    return readAllLimited(stream, maxSize: maxSize);
  }

  /// Пакет вида из mxc-вложения (rfw-бандл): те же байты и лимиты.
  static Future<List<int>> loadBundleFromMxc(
    String mxcUri, {
    required MxcPackageFetcher fetch,
    int maxSize = kMaxPackageSize,
  }) => loadPackageFromMxc(mxcUri, fetch: fetch, maxSize: maxSize);

  /// Описание вида из локального файла: чтение + разбор JSON без исполнения кода.
  static Future<RfwDescription> fromFile(File file) async {
    final bytes = await file.readAsBytes();
    return RfwDescription.fromJson(
      jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>,
    );
  }

  /// START_DESCRIBE
  /// purpose: все §3.1 проверки пакета — до первого пикселя. Описание вида,
  ///   которое можно рисовать, или null (тогда текстовый фолбэк указателя).
  /// intent: [dataDoc] — документ данных, где запрещён null и сверяется число
  ///   версии; не задан — проверяется весь разобранный пакет.
  /// END_DESCRIBE
  RfwDescription? describe({required List<int> packageBytes, dynamic dataDoc}) {
    // (2.1) версии набора у клиента хватает для этого описания (неразборчивая
    // semver — не хватает).
    if (!widgetSetSupported(
      required: pointer.widgetSetVersion,
      client: clientWidgetSetVersion,
    )) {
      return null;
    }
    // (2.2–2.4) sha256 пакета и лимиты — ДО разбора.
    bool violates(dynamic doc) => verifyPreconditions(
      packageBytes: packageBytes,
      pointerSha256: pointer.sha256,
      dataDoc: doc,
    ).isNotEmpty;
    if (violates(dataDoc ?? const <String, dynamic>{})) return null;
    // Верный sha256 не делает пакет разборчивым.
    final Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(packageBytes));
    } on FormatException {
      return null;
    }
    if (decoded is! Map<String, dynamic> || decoded['widgets'] is! List) {
      return null;
    }
    if (dataDoc == null && violates(decoded)) return null;
    // «одно число ↔ semver»: число в данных не должно расходиться. Ключ числа
    // в данных — widget_set_version_num (как в WIDGETS.md); если числа нет,
    // оно выводится из semver указателя (единственный источник).
    final number =
        _declaredNumber(dataDoc ?? decoded) ??
        widgetSetNumber(pointer.widgetSetVersion);
    if (checkNumberVsSemver(pointer.widgetSetVersion, number) ==
        SemverCheck.divergence) {
      return null;
    }
    // (3) дерево виджетов: пустое или с неизвестным виджетом — фолбэк.
    final description = RfwDescription.fromJson(decoded);
    if (description.widgets.isEmpty ||
        description.widgets.any((w) => !kKnownWidgetTypes.contains(w.type))) {
      return null;
    }
    return description;
  }

  /// Рендер из байт пакета и данных. Все §3.1 проверки — до первого пикселя.
  RenderResult render({
    required List<int> packageBytes,
    required dynamic dataDoc,
  }) {
    final description = describe(packageBytes: packageBytes, dataDoc: dataDoc);
    if (description == null) {
      return RenderResult.fallback(pointer.fallbackText);
    }
    return RenderResult.rendered(_build(description, description.data));
  }

  /// Рендер пакета из mxc-вложения, объявленного указателем. Любая неудача
  /// (не тот URI, лимит, sha256, глубина, версия, разбор) — текстовый
  /// фолбэк из указателя, никогда пустой экран.
  Future<RenderResult> renderFromMxc({
    required String mxcUri,
    required MxcPackageFetcher fetch,
    required dynamic dataDoc,
  }) async {
    if (!pointer.mxcUris.contains(mxcUri)) {
      return RenderResult.fallback(pointer.fallbackText);
    }
    try {
      final bytes = await loadPackageFromMxc(mxcUri, fetch: fetch);
      return render(packageBytes: bytes, dataDoc: dataDoc);
    } catch (_) {
      // Error (TypeError и прочие) — такая же неудача, как и Exception.
      return RenderResult.fallback(pointer.fallbackText);
    }
  }

  /// Число версии набора, объявленное где-то в данных (если есть).
  /// Ключ — `widget_set_version_num` (контракт WIDGETS.md); производное от
  /// semver, поэтому при отсутствии считается из версии указателя.
  int? _declaredNumber(dynamic doc) {
    if (doc is Map<dynamic, dynamic>) {
      final value = doc['widget_set_version_num'];
      if (value is int) return value;
      for (final element in doc.values) {
        final found = _declaredNumber(element);
        if (found != null) return found;
      }
    }
    if (doc is List<dynamic>) {
      for (final element in doc) {
        final found = _declaredNumber(element);
        if (found != null) return found;
      }
    }
    return null;
  }

  Widget _build(RfwDescription description, dynamic data) {
    final children = <Widget>[
      for (final widget in description.widgets)
        Text('${widget.type}: ${widget.data}', textAlign: TextAlign.center),
    ];
    return Column(children: children);
  }
}
