// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// BareChat codegen: requirements/*.xml → Dart source.
//
// Reads every XML file under requirements/ and emits generated Dart:
//   * requirements/settings.xml      → lib/barechat/generated/settings.g.dart
//   * requirements/<name>.xml (sm)   → lib/barechat/generated/<name>.g.dart
//
// Run:  dart run tool/gen.dart
// The generated files are committed and reviewed like hand-written code.
import 'dart:convert';
import 'dart:io';

import 'package:xml/xml.dart';

const _reqDir = 'requirements';
const _outDir = 'lib/barechat/generated';

void main() {
  final outDir = Directory(_outDir);
  if (!outDir.existsSync()) outDir.createSync(recursive: true);

  final generated = <String, String>{};

  for (final f in Directory(_reqDir).listSync().whereType<File>()) {
    if (!f.path.endsWith('.xml')) continue;
    final doc = XmlDocument.parse(f.readAsStringSync());
    final root = doc.rootElement;
    final moduleName = root.getAttribute('name') ?? root.name.local;
    switch (root.name.local) {
      case 'module':
        switch (moduleName) {
          case 'settings':
            generated['settings.g.dart'] = _genSettings(f, root);
          case 'features':
            generated['features.g.dart'] = _genFeatures(f, root);
          case 'release_notes':
            generated['release_notes.g.dart'] = _genReleaseNotes(f, root);
          default:
            stdout.writeln('skip: unknown module "$moduleName" in ${f.path}');
        }
      case 'state-machine':
        generated['${_snake(moduleName)}.g.dart'] = _genStateMachine(f, root);
    }
  }

  for (final entry in generated.entries) {
    final path = '${outDir.path}/${entry.key}';
    File(path).writeAsStringSync(entry.value);
    stdout.writeln('wrote $path');
  }
}

String _genSettings(File src, XmlElement root) {
  final sections = <XmlElement>[
    for (final s in root.childElements)
      if (s.name.local == 'section') s,
  ];
  final flat = <XmlElement>[
    for (final s in root.childElements)
      if (s.name.local == 'setting') s,
  ];

  final buf = StringBuffer()
    ..writeln('// GENERATED CODE — DO NOT EDIT BY HAND.')
    ..writeln('// Source: ${src.path}')
    ..writeln('// Regenerate with: dart run tool/gen.dart')
    ..writeln('// ignore_for_file: type=lint,public_member_api_docs,constant_identifier_names')
    ..writeln()
    ..writeln("import 'package:flutter/foundation.dart';")
    ..writeln("import 'package:shared_preferences/shared_preferences.dart';")
    ..writeln()
    ..writeln('/// One row in the App Settings page (generated from settings.xml).')
    ..writeln('class BcSettingRow {')
    ..writeln('  final String key;')
    ..writeln('  final String type; // "bool" | "double" | "string"')
    ..writeln('  final num defaultValue; // bool: 0/1, double: value, string: unused (see stringDefault)')
    ..writeln('  final String stringDefault; // only meaningful when type == "string"')
    ..writeln('  final num? desktopDefault; // double: the desktop value, when it differs')
    ..writeln('  final double min, max;')
    ..writeln('  final int divisions;')
    ..writeln('  final String label;')
    ..writeln('  final String icon;')
    ..writeln('  final String page; // "settings" | "media" | "platform" | "none"')
    ..writeln('  const BcSettingRow({required this.key, required this.type, this.defaultValue = 0,')
    ..writeln('    this.desktopDefault, this.stringDefault = \'\', this.min = 0, this.max = 1, this.divisions = 0, required this.label,')
    ..writeln('    required this.icon, this.page = \'settings\'});')
    ..writeln()
    ..writeln('  /// The value of a setting nobody has chosen, on this platform.')
    ..writeln('  num get unchosen => desktopDefault != null &&')
    ..writeln('          (defaultTargetPlatform == TargetPlatform.linux ||')
    ..writeln('              defaultTargetPlatform == TargetPlatform.windows ||')
    ..writeln('              defaultTargetPlatform == TargetPlatform.macOS)')
    ..writeln('      ? desktopDefault!')
    ..writeln('      : defaultValue;')
    ..writeln('}');

  // The generated settings list.
  buf.writeln();
  buf.writeln('/// All settings, grouped by settings-page section (generated).');
  buf.writeln('const List<BcSettingRow> kSettings = [');

  final keyNames = <String>[];

  void emit(XmlElement s, {String page = 'settings'}) {
    final key = s.getAttribute('key')!;
    keyNames.add(key);
    final type = s.getAttribute('type')!;
    final attrPage = s.getAttribute('page');
    page = attrPage ?? page;
    final min = s.getAttribute('min') ?? (type == 'double' ? '0' : '');
    final max = s.getAttribute('max') ?? (type == 'double' ? '1' : '');
    final div = s.getAttribute('divisions') ?? '';
    final label = s.getAttribute('label')!.replaceAll('\'', '\\\'');
    final icon = s.getAttribute('icon') ?? 'settings';
    if (type == 'string') {
      final strDef = (s.getAttribute('default') ?? '').replaceAll('\'', '\\\'');
      buf.writeln("  BcSettingRow(key: '$key', type: '$type', stringDefault: '$strDef',"
          " label: '$label', icon: '$icon', page: '$page'),");
      return;
    }
    final def = type == 'bool'
        ? (s.getAttribute('default') == 'true' ? '1' : '0')
        : (s.getAttribute('default') ?? '0');
    final desktop = s.getAttribute('desktopDefault');
    buf.writeln("  BcSettingRow(key: '$key', type: '$type', defaultValue: $def,"
        "${desktop == null ? '' : ' desktopDefault: $desktop,'}"
        "${min.isNotEmpty ? ' min: $min,' : ''}"
        "${max.isNotEmpty ? ' max: $max,' : ''}"
        "${div.isNotEmpty ? ' divisions: $div,' : ''}"
        " label: '$label', icon: '$icon', page: '$page'),");
  }

  for (final sec in sections) {
    for (final s in sec.childElements) {
      if (s.name.local == 'setting') emit(s);
    }
  }
  for (final s in flat) emit(s);

  buf
    ..writeln('];')
    ..writeln()
    ..writeln('/// Preference key of every setting in [kSettings] (generated).')
    ..writeln('abstract final class SettingKeys {');
  for (final k in keyNames) {
    // Same wrapping `dart format` applies (80 columns), so the output is
    // already format-stable.
    final line = "  static const String $k = '$k';";
    if (line.length <= 80) {
      buf.writeln(line);
    } else {
      buf
        ..writeln('  static const String $k =')
        ..writeln("      '$k';");
    }
  }
  buf
    ..writeln('}')
    ..writeln()
    ..writeln('/// Reads a persisted bool setting (generated).')
    ..writeln('bool bcReadBool(SharedPreferences prefs, String key) => prefs.getBool(key) ?? (kSettings.firstWhere((s) => s.key == key).defaultValue == 1);')
    ..writeln('/// Reads a persisted double setting (generated).')
    ..writeln('double bcReadDouble(SharedPreferences prefs, String key) => prefs.getDouble(key) ?? kSettings.firstWhere((s) => s.key == key).unchosen.toDouble();')
    ..writeln('/// Reads a persisted string setting (generated).')
    ..writeln('String bcReadString(SharedPreferences prefs, String key) => prefs.getString(key) ?? kSettings.firstWhere((s) => s.key == key).stringDefault;');

  return '${_header(src)}$buf';
}

String _genFeatures(File src, XmlElement root) {
  final features = [for (final s in root.childElements) if (s.name.local == 'feature') s];

  final buf = StringBuffer()
    ..writeln('// GENERATED CODE — DO NOT EDIT BY HAND.')
    ..writeln('// Source: ${src.path}')
    ..writeln('// Regenerate with: dart run tool/gen.dart')
    ..writeln('// ignore_for_file: type=lint,public_member_api_docs')
    ..writeln()
    ..writeln('/// One shipped feature (generated from features.xml).')
    ..writeln('class BcFeature {')
    ..writeln('  final String version;')
    ..writeln('  final String issue;')
    ..writeln('  final String icon;')
    ..writeln('  final String title;')
    ..writeln('  final String description;')
    ..writeln('  const BcFeature({required this.version, required this.issue,')
    ..writeln('    required this.icon, required this.title, required this.description});')
    ..writeln('}')
    ..writeln()
    ..writeln('/// All shipped features, newest first (generated).')
    ..writeln('const List<BcFeature> kFeatures = [');

  for (final f in features) {
    final version = f.getAttribute('version') ?? '1.0.1';
    final issue = f.getAttribute('issue') ?? '';
    final icon = f.getAttribute('icon') ?? 'check';
    final title = f.getAttribute('title')!.replaceAll('\'', '\\\'');
    final desc = (f.innerText.trim()).replaceAll('\n', ' ').replaceAll('\'', '\\\'');
    buf.writeln("  BcFeature(version: '$version', issue: '$issue', icon: '$icon',"
        " title: '$title', description: '$desc'),");
  }

  buf.writeln('];');
  return '${_header(src)}$buf';
}

String _genReleaseNotes(File src, XmlElement root) {
  String text(XmlElement note, String lang) => note
      .getElement(lang)!
      .innerText
      .trim()
      .replaceAll('\\', r'\\')
      .replaceAll('\'', r"\'")
      .replaceAll(r'$', r'\$');

  final buf = StringBuffer()
    ..writeln('// GENERATED CODE — DO NOT EDIT BY HAND.')
    ..writeln('// Source: ${src.path}')
    ..writeln('// Regenerate with: dart run tool/gen.dart')
    ..writeln('// ignore_for_file: type=lint,public_member_api_docs')
    ..writeln()
    ..writeln(
      '/// One line of release notes (generated from release_notes.xml).',
    )
    ..writeln('class BcReleaseNote {')
    ..writeln('  final String en;')
    ..writeln('  final String ru;')
    ..writeln('  const BcReleaseNote({required this.en, required this.ru});')
    ..writeln('}')
    ..writeln()
    ..writeln('/// Notes by exact app version (generated).')
    ..writeln('const Map<String, List<BcReleaseNote>> kReleaseNotes = {');
  for (final release in root.findElements('release')) {
    buf.writeln("  '${release.getAttribute('version')!}': [");
    for (final note in release.findElements('note')) {
      buf
        ..writeln('    BcReleaseNote(')
        ..writeln("      en: '${text(note, 'en')}',")
        ..writeln("      ru: '${text(note, 'ru')}',")
        ..writeln('    ),');
    }
    buf.writeln('  ],');
  }
  buf.writeln('};');
  return '${_header(src)}$buf';
}

String _genStateMachine(File src, XmlElement root) {
  final name = root.getAttribute('name')!;
  final states = [for (final s in root.childElements) if (s.name.local == 'state') s.getAttribute('id')!];
  final transitions = [
    for (final t in root.childElements)
      if (t.name.local == 'transition')
        (
          from: t.getAttribute('from')!,
          event: t.getAttribute('event')!,
          to: t.getAttribute('to')!,
          guard: t.getAttribute('guard') ?? '',
        ),
  ];
  final events = transitions.map((t) => t.event).toSet().toList()..sort();

  final buf = StringBuffer()
    ..writeln('// GENERATED CODE — DO NOT EDIT BY HAND.')
    ..writeln('// Source: ${src.path}')
    ..writeln('// ignore_for_file: type=lint')
    ..writeln('enum ${name}State { ${states.join(', ')} }')
    ..writeln('enum ${name}Event { ${events.join(', ')} }')
    ..writeln()
    ..writeln('/// State machine for ${src.path.split('/').last} (generated).')
    ..writeln('class ${name}Machine {')
    ..writeln('  ${name}State _state = ${name}State.${states.first};')
    ..writeln('  ${name}State get state => _state;')
    ..writeln('  /// Last transition that was rejected by a guard (or null).')
    ..writeln('  ${name}Event? rejectedEvent;')
    ..writeln('  /// Fired on every accepted transition (subclass / hook).')
    ..writeln('  void Function(${name}State from, ${name}Event event, ${name}State to)? onTransition;')
    ..writeln()
    ..writeln('  /// Subclasses override guards. Guard returns true to allow.')
    ..writeln('  bool guard(${name}Event event) => true;')
    ..writeln('  bool dispatch(${name}Event event) {')
    ..writeln('    final from = _state;')
    ..writeln('    final candidate = _table[(from, event)];')
    ..writeln('    if (candidate == null) return false;')
    ..writeln('    if (!guard(event)) { rejectedEvent = event; return false; }')
    ..writeln('    rejectedEvent = null;')
    ..writeln('    _state = candidate;')
    ..writeln('    onTransition?.call(from, event, candidate);')
    ..writeln('    return true;')
    ..writeln('  }')
    ..writeln('  static const Map<(${name}State, ${name}Event), ${name}State> _table = {');

  for (final t in transitions) {
    final guardComment = t.guard.isEmpty ? '' : ' // guard: ${t.guard}';
    buf.writeln('    (${name}State.${t.from}, ${name}Event.${t.event}): ${name}State.${t.to},$guardComment');
  }

  buf
    ..writeln('  };')
    ..writeln('}');

  final _ = transitions.where((t) => t.guard != null).length;
  return '${_header(src)}$buf';
}

String _header(File src) => '// GENERATED from ${src.path}\n';

String _snake(String s) =>
    s.replaceAllMapped(RegExp(r'(?<=[a-z0-9])[A-Z]'), (m) => '_${m.group(0)!.toLowerCase()}').toLowerCase();
