// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// START_VERSION_POINTER
/// purpose: Указатель-события версии (§3.1 ADR шва): {
///   design_version, widget_set, widget_set_version, mxc_uris[], sha256,
///   fallback_text }. АВТОРИТЕТНОЕ поле сверки клиента —
///   widget_set_version (semver); клиент сверяет только его. fallback_text
///   носится в самом указателе — клиент читает его без пакета и без медиа,
///   поэтому при любой неудаче показывает текст, никогда пустой экран.
// END_VERSION_POINTER
import 'dart:convert';

/// Указатель версии пакета вида (state-событие в комнате плагина, §3.1).
class VersionPointer {
  /// Версия дизайн-системы (semver).
  final String designVersion;
  /// Имя набора виджетов дизайна.
  final String widgetSet;
  /// Версия набора виджетов (semver) — авторитетное поле сверки клиента.
  final String widgetSetVersion;
  /// URI медиа-вложений пакета (mxc).
  final List<String> mxcUris;
  /// sha256 пакета вида — сверяется ДО рендера.
  final String sha256;
  /// Текстовый фолбэк — никогда не пустой.
  final String fallbackText;

  VersionPointer({
    required this.designVersion,
    required this.widgetSet,
    required this.widgetSetVersion,
    required this.mxcUris,
    required this.sha256,
    required this.fallbackText,
  });

  /// Парсит указатель из JSON. null в данных запрещён (rfw
  /// DynamicContent null не поддерживает): отсутствие значения — absence
  /// поля, не null. Явное null любого обязательного поля — ошибка.
  factory VersionPointer.fromJson(Map<String, dynamic> json) {
    final missing = <String>[];
    String requireString(String key, dynamic value) {
      if (value == null || value is! String) {
        missing.add(key);
        return '';
      }
      return value as String;
    }

    List<String> requireUris(dynamic value) {
      if (value == null || value is! List) {
        missing.add('mxc_uris');
        return const <String>[];
      }
      return (value as List).whereType<String>().toList();
    }

    final designVersion = requireString('design_version', json['design_version']);
    final widgetSet = requireString('widget_set', json['widget_set']);
    final widgetSetVersion = requireString(
      'widget_set_version',
      json['widget_set_version'],
    );
    final mxcUris = requireUris(json['mxc_uris']);
    final sha256 = requireString('sha256', json['sha256']);
    final fallbackText = requireString('fallback_text', json['fallback_text']);

    if (missing.isNotEmpty) {
      throw FormatException(
        'VersionPointer: отсутствуют или нестроковые поля: ${missing.join(', ')}',
      );
    }
    return VersionPointer(
      designVersion: designVersion,
      widgetSet: widgetSet,
      widgetSetVersion: widgetSetVersion,
      mxcUris: mxcUris,
      sha256: sha256,
      fallbackText: fallbackText.isNotEmpty ? fallbackText : 'Без описания',
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'design_version': designVersion,
    'widget_set': widgetSet,
    'widget_set_version': widgetSetVersion,
    'mxc_uris': mxcUris,
    'sha256': sha256,
    'fallback_text': fallbackText,
  };
}
