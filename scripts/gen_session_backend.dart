// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// START_AI_HEADER
// purpose: Writes SessionBackend, the handle a screen holds: every public member of BareChatBackend, each call
//   that returns a Future refused once the account the screen was opened under is no longer the one bound.
// input: lib/barechat/barechat_backend.dart.
// output: lib/barechat/session_backend.g.dart. With --check nothing is written: rc 1 when the file is not what
//   the facade as it stands gives (scripts/check_session_backend.py runs it in check_generated).
// END_AI_HEADER
import 'dart:io';

import 'package:analyzer/dart/analysis/features.dart';
import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';

const source = 'lib/barechat/barechat_backend.dart';
const target = 'lib/barechat/session_backend.g.dart';
const script = 'scripts/gen_session_backend.dart';

String arguments(FormalParameterList? list) => list == null
    ? ''
    : list.parameters
          .map(
            (p) => p.isNamed
                ? '${p.name!.lexeme}: ${p.name!.lexeme}'
                : p.name!.lexeme,
          )
          .join(', ');

void main(List<String> args) {
  final check = args.contains('--check');
  final unit = parseFile(
    path: File(source).absolute.path,
    featureSet: FeatureSet.latestLanguageVersion(),
  ).unit;
  final facade = unit.declarations.whereType<ClassDeclaration>().firstWhere(
    (c) => c.namePart.typeName.lexeme == 'BareChatBackend',
  );
  final members = <String>[];
  final body = facade.body as BlockClassBody;
  for (final member in body.members) {
    if (member is FieldDeclaration && !member.isStatic) {
      final type = member.fields.type?.toSource() ?? 'dynamic';
      for (final v in member.fields.variables) {
        final name = v.name.lexeme;
        if (name.startsWith('_')) continue;
        members.add('  @override\n  $type get $name => _real.$name;\n');
        if (!member.fields.isFinal) {
          members.add(
            '  @override\n  set $name($type value) => _real.$name = value;\n',
          );
        }
      }
    }
    if (member is! MethodDeclaration || member.isStatic) continue;
    final name = member.name.lexeme;
    if (name.startsWith('_')) continue;
    final result = member.returnType?.toSource() ?? 'dynamic';
    final generics = member.typeParameters?.toSource() ?? '';
    final parameters = member.parameters?.toSource() ?? '';
    if (member.isGetter) {
      // The core itself: whoever holds it acts past this handle.
      members.add(
        name == 'backend'
            ? '  @override\n  $result get $name {\n    _own();\n    return _real.$name;\n  }\n'
            : '  @override\n  $result get $name => _real.$name;\n',
      );
    } else if (member.isSetter) {
      members.add(
        '  @override\n  set $name$parameters => _real.$name = ${arguments(member.parameters)};\n',
      );
    } else {
      final call = '_real.$name(${arguments(member.parameters)})';
      final acts = result.startsWith('Future');
      members.add(
        '  @override\n  $result $name$generics$parameters'
        '${acts ? ' async {\n    _own();\n    return $call;\n  }\n' : ' => $call;\n'}',
      );
    }
  }
  final imports = unit.directives
      .whereType<ImportDirective>()
      .map((d) => d.toSource())
      .join('\n');
  // Formatted inside the package, so both get the same language version, and
  // outside lib/: lints running beside this check read every file there.
  final out = check ? '.dart_tool/session_backend.check.dart' : target;
  File(out).writeAsStringSync('''
// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Written by scripts/gen_session_backend.dart from barechat_backend.dart.
// ignore_for_file: unused_import, invalid_use_of_visible_for_testing_member

$imports
import 'package:barechat/barechat/barechat_backend.dart';

/// The facade as one screen holds it: bound to the account bound when the
/// screen was opened. Once that account's core is released, a call that acts
/// or waits fails with [SessionClosedError] instead of running as whoever is
/// signed in now.
class SessionBackend implements BareChatBackend {
  SessionBackend(this._real) : _session = _real.session;

  @override
  void addListener(VoidCallback listener) => _real.addListener(listener);
  @override
  void removeListener(VoidCallback listener) => _real.removeListener(listener);
  @override
  bool get hasListeners => throw UnsupportedError('a screen does not ask this');
  @override
  void notifyListeners() => throw UnsupportedError('a screen does not notify');

  final BareChatBackend _real;
  final int _session;

  void _own() {
    if (_real.session != _session) throw const SessionClosedError();
  }

${members.join('\n')}}
''');
  Process.runSync(Platform.resolvedExecutable, ['format', out]);
  if (!check) {
    stdout.writeln('$target: ${members.length} members');
    return;
  }
  final fresh = File(out).readAsStringSync();
  File(out).deleteSync();
  final kept = File(target).existsSync() ? File(target).readAsStringSync() : '';
  if (fresh != kept) {
    stdout.writeln(
      '$target is not what $source gives now; run dart run $script',
    );
    exitCode = 1;
  }
}
