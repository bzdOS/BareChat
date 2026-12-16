// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_GEN_WIDGET_VOCAB
/// purpose: Generate the clean hub widget vocabulary from WIDGETS.md: only the
///   widget names of the "Widgets" table's first column, in first-seen order.
///   WIDGETS.md itself is not a usable dictionary: the server parser takes
///   EVERY backtick span on a line, so argument names would leak in.
/// input: lib/widgets/hub/WIDGETS.md
/// output: lib/widgets/hub/widget_vocab.txt (backtick names, one per line, for
///   the server's MATRIX_HS_WIDGETS_VOCAB) and lib/widgets/hub/widget_vocab.dart
///   (the same names as a Dart const list, the client's single source).
/// run: dart run test/widgets/hub/gen_widget_vocab.dart
/// sideEffects: writes the two files above; deterministic, byte for byte.
// END_GEN_WIDGET_VOCAB
import 'dart:io';

const String _source = 'lib/widgets/hub/WIDGETS.md';
const String _txtOut = 'lib/widgets/hub/widget_vocab.txt';
const String _dartOut = 'lib/widgets/hub/widget_vocab.dart';

final RegExp _backtick = RegExp(r'`([^`]+)`');
final RegExp _separator = RegExp(r'^:?-+:?$');

/// Widget names from the first column of the "Widgets" table, deduped in
/// first-seen order.
List<String> parseWidgetNames(List<String> lines) {
  final names = <String>[];
  var inWidgets = false;
  for (final line in lines) {
    final trimmed = line.trimLeft();
    if (trimmed.startsWith('## ')) {
      inWidgets = trimmed.startsWith('## Widgets');
      continue;
    }
    if (!inWidgets || !trimmed.startsWith('|')) continue;
    final cells = trimmed.split('|');
    if (cells.length < 2) continue;
    final first = cells[1].trim();
    if (first.isEmpty || _separator.hasMatch(first)) continue;
    for (final match in _backtick.allMatches(first)) {
      final name = match.group(1)!.trim();
      if (name.isNotEmpty && !names.contains(name)) names.add(name);
    }
  }
  return names;
}

String renderTxt(List<String> names) =>
    '${names.map((name) => '`$name`').join('\n')}\n';

String renderDart(List<String> names) {
  final buffer = StringBuffer()
    ..writeln('// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat')
    ..writeln('// SPDX-License-Identifier: AGPL-3.0-or-later')
    ..writeln()
    ..writeln('// GENERATED FILE - do not edit by hand.')
    ..writeln('// Source: lib/widgets/hub/WIDGETS.md')
    ..writeln('// Command: dart run test/widgets/hub/gen_widget_vocab.dart')
    ..writeln()
    ..writeln('// START_WIDGET_VOCAB')
    ..writeln('/// Hub widget names, in WIDGETS.md order. Single source for the')
    ..writeln('/// client known-type set and the server vocabulary.')
    ..writeln('const List<String> kHubWidgetNames = <String>[');
  for (final name in names) {
    buffer.writeln("  '$name',");
  }
  buffer
    ..writeln('];')
    ..writeln('// END_WIDGET_VOCAB');
  return buffer.toString();
}

void main() {
  final names = parseWidgetNames(File(_source).readAsLinesSync());
  if (names.isEmpty) {
    stderr.writeln('gen_widget_vocab: no widget names found in $_source');
    exitCode = 1;
    return;
  }
  File(_txtOut).writeAsStringSync(renderTxt(names));
  File(_dartOut).writeAsStringSync(renderDart(names));
  stdout.writeln('wrote ${names.length} names to $_txtOut and $_dartOut');
}
