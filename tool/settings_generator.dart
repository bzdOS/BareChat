// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:analyzer/dart/element/element.dart';
import 'package:build/build.dart';
import 'package:source_gen/source_gen.dart';

/// Generates SharedPreferences plumbing for `@BcSetting()`-annotated fields
/// inside [AppState].
///
/// For every annotated `bool`/`double` field it emits:
///   * `loadSettings(prefs)` — one line per field reading the persisted value
///     (falling back to the field's initializer),
///   * `boolKeys` — the list of boolean keys accepted by `setBool`.
class SettingsGenerator extends GeneratorForAnnotation<BcSetting> {
  static const _prefix = 'app_state.g';

  @override
  String generateForAnnotatedElement(
    Element element,
    ConstantReader annotation,
    BuildStep buildStep,
  ) {
    final field = element as FieldElement;
    final type = field.type;
    final name = field.name;
    final key = name.startsWith('_') ? name.substring(1) : name;
    final init = field.computeConstantValue();

    final String getter;
    final String read;
    if (type.isDartCoreBool) {
      getter = "prefs.getBool('$key')";
      read = init?.isNotNullValue == true && init!.toBoolValue() != null
          ? "?? ${init.toBoolValue()}"
          : "?? false";
    } else if (type.isDartCoreDouble) {
      getter = "prefs.getDouble('$key')";
      read = init?.isNotNullValue == true && init!.toDoubleValue() != null
          ? "?? ${init.toDoubleValue()}"
          : "?? 0";
    } else {
      throw InvalidGenerationSourceError(
        'Unsupported @BcSetting() type ${type} on field $name — only bool and double.',
        element: element,
      );
    }

    final _ = '$name $key $getter $read'; // keep analyzer happy about unused vars
    return _emit(name: name, key: key, getter: getter, read: read);
  }

  String _emit({
    required String name,
    required String key,
    required String getter,
    required String read,
  }) {
    if (name.startsWith('_')) {
      // Public path: callers use setDouble-style dedicated setters.
      return '''
  _$name = $getter $read;
''';
    }
    return '';
  }
}
