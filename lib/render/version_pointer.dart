// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// START_VERSION_POINTER
/// purpose: Указатель-события версии (§3.1 ADR шва), контракт 14.12 08:00:
///   { widgetSetVersion, sha256, fallbackText }, mxc_uris опционально
///   (пустой список валиден). АВТОРИТЕТНОЕ поле сверки клиента —
///   widgetSetVersion (semver); клиент сверяет только его. fallbackText
///   носится в самом указателе — клиент читает его без пакета и без медиа,
///   поэтому при любой неудаче показывает текст, никогда пустой экран.
// END_VERSION_POINTER

/// Указатель версии пакета вида (state-событие в комнате плагина, §3.1).
class VersionPointer {
  /// Версия набора виджетов (semver) — авторитетное поле сверки клиента.
  final String widgetSetVersion;

  /// URI медиа-вложений пакета (mxc); опционально, по умолчанию пусто.
  final List<String> mxcUris;

  /// sha256 пакета вида — сверяется ДО рендера.
  final String sha256;

  /// Текстовый фолбэк — никогда не пустой.
  final String fallbackText;

  VersionPointer({
    required this.widgetSetVersion,
    this.mxcUris = const <String>[],
    required this.sha256,
    required this.fallbackText,
  });

  /// Парсит указатель из JSON по контракту 08:00. null в данных запрещён
  /// (rfw DynamicContent null не поддерживает): отсутствие значения —
  /// absence поля, не null. Явное null любого обязательного поля — ошибка;
  /// mxc_uris опционален: отсутствие — пустой список, явное null — ошибка.
  factory VersionPointer.fromJson(Map<String, dynamic> json) {
    final missing = <String>[];
    String requireString(String key, dynamic value) {
      if (value == null || value is! String) {
        missing.add(key);
        return '';
      }
      return value;
    }

    List<String> readUris(Map<String, dynamic> json) {
      if (!json.containsKey('mxc_uris')) return const <String>[];
      final value = json['mxc_uris'];
      if (value is! List || value.any((uri) => uri is! String)) {
        missing.add('mxc_uris');
        return const <String>[];
      }
      return value.cast<String>().toList();
    }

    final widgetSetVersion = requireString(
      'widgetSetVersion',
      json['widgetSetVersion'],
    );
    final mxcUris = readUris(json);
    final sha256 = requireString('sha256', json['sha256']);
    final fallbackText = requireString('fallbackText', json['fallbackText']);

    if (missing.isNotEmpty) {
      throw FormatException(
        'VersionPointer: отсутствуют или нестроковые поля: ${missing.join(', ')}',
      );
    }
    return VersionPointer(
      widgetSetVersion: widgetSetVersion,
      mxcUris: mxcUris,
      sha256: sha256,
      fallbackText: fallbackText.isNotEmpty ? fallbackText : 'Без описания',
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'widgetSetVersion': widgetSetVersion,
    if (mxcUris.isNotEmpty) 'mxc_uris': mxcUris,
    'sha256': sha256,
    'fallbackText': fallbackText,
  };
}
