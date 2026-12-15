// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// START_RENDERER
/// purpose: Каркас рендерера rfw в клиенте: загрузка пакета вида из
///   ЛОКАЛЬНОГО файла, сверка указателя-версии (§3.1), рендер локальными
///   виджетами или текстовый фолбэк. Запись из интерфейса не делается:
///   после события чтения из интерфейса кнопка уходит в ядро обычным
///   читающим событием onEvent.
// END_RENDERER
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';

import 'package:barechat/render/preconditions.dart';
import 'package:barechat/render/semver_rule.dart';
import 'package:barechat/render/version_pointer.dart';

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
        widgets.add(WidgetDescriptor(
          type: (raw['type'] as String? ?? ''),
          data: raw['data'],
        ));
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

/// Локально известные виджеты дизайна 0.9 (каркас; пополняется дорожкой L2).
const Set<String> kKnownWidgetTypes = <String>{
  'Text',
  'Column',
  'Row',
};

/// Рендерер rfw. Все проверки §3.1 проходят до первого пикселя.
class Renderer {
  final VersionPointer pointer;

  Renderer(this.pointer);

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

  /// Описание вида из локального файла: чтение + разбор JSON без исполнения кода.
  static Future<RfwDescription> fromFile(File file) async {
    final bytes = await file.readAsBytes();
    return RfwDescription.fromJson(
      jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>,
    );
  }

  /// Рендер из байт пакета и данных. Все §3.1 проверки — до первого пикселя.
  RenderResult render({
    required List<int> packageBytes,
    required dynamic dataDoc,
  }) {
    // (2.1) версия набора виджетов разбирается как semver.
    final semver = Semver.tryParse(pointer.widgetSetVersion);
    if (semver == null) {
      return RenderResult.fallback(pointer.fallbackText);
    }
    // «одно число ↔ semver»: число в данных не должно расходиться.
    final number = _declaredNumber(dataDoc);
    if (checkNumberVsSemver(pointer.widgetSetVersion, number) ==
        SemverCheck.divergence) {
      return RenderResult.fallback(pointer.fallbackText);
    }
    // (2.2–2.4) предусловия: sha256 пакета ДО рендера, null, лимиты.
    final violations = verifyPreconditions(
      packageBytes: packageBytes,
      pointerSha256: pointer.sha256,
      dataDoc: dataDoc,
    );
    if (violations.isNotEmpty) {
      return RenderResult.fallback(pointer.fallbackText);
    }
    // (3) дерево виджетов: неизвестный виджет — фолбэк.
    final description = RfwDescription.fromJson(
      jsonDecode(utf8.decode(packageBytes)) as Map<String, dynamic>,
    );
    for (final widget in description.widgets) {
      if (!kKnownWidgetTypes.contains(widget.type)) {
        return RenderResult.fallback(pointer.fallbackText);
      }
    }
    return RenderResult.rendered(_build(description, description.data));
  }

  /// Число версии набора, объявленное где-то в данных (если есть).
  int? _declaredNumber(dynamic doc) {
    if (doc is Map<dynamic, dynamic>) {
      final value = doc['widget_set_version_number'];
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
