// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// What a person can no longer get to, over lib/ (generated code and l10n
// aside), as a JSON list on stdout. A syntactic pass (parseString).
//
//   handler  a widget takes `on...` as a parameter and neither it nor its
//            State ever calls it or hands it on; comparing it with null is
//            not a use.
//   method   a private method or function of lib/barechat/ui that nothing
//            public reaches. A reference handed to such a dead handler does
//            not count.
//   screen   a widget class that nothing started from main() ever names: no
//            person can bring it up, whatever tests and fixtures mount it.
//
// The analyzer sees neither: the field is read and the method is referenced.
//
// Usage: dart run tool/unreached_lint.dart [root]
import 'dart:convert';
import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';

class _Names extends RecursiveAstVisitor<void> {
  final found = <String>{};

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    if (node.parent is! Label && !node.inDeclarationContext()) {
      found.add(node.name);
    }
  }

  @override
  void visitNamedType(NamedType node) {
    found.add(node.name.lexeme);
    super.visitNamedType(node);
  }
}

class _Identifiers extends RecursiveAstVisitor<void> {
  final found = <SimpleIdentifier>[];

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    if (node.parent is! Label && !node.inDeclarationContext()) found.add(node);
  }
}

List<SimpleIdentifier> _identifiers(AstNode node) {
  final visitor = _Identifiers();
  node.accept(visitor);
  return visitor.found;
}

bool _comparedWithNull(SimpleIdentifier id) {
  AstNode node = id;
  final parent = node.parent;
  if (parent is PrefixedIdentifier && parent.identifier == id ||
      parent is PropertyAccess && parent.propertyName == id) {
    node = parent!;
  }
  final above = node.parent;
  if (above is! BinaryExpression) return false;
  final op = above.operator.lexeme;
  return (op == '==' || op == '!=') &&
      (above.leftOperand is NullLiteral || above.rightOperand is NullLiteral);
}

/// The class a call constructs, as written: `Foo(...)`, `const Foo.bar(...)`.
String? _constructed(AstNode? call) {
  if (call is InstanceCreationExpression) {
    return call.constructorName.type
        .toSource()
        .split('<')
        .first
        .split('.')
        .last;
  }
  if (call is MethodInvocation) {
    final target = call.target?.toSource();
    if (target != null && target.startsWith(RegExp('_?[A-Z]'))) return target;
    return call.methodName.name;
  }
  return null;
}

/// Whether [node] stands in an argument that goes to a dead handler.
bool _handedToDead(AstNode node, Set<String> dead) {
  for (AstNode? at = node; at != null; at = at.parent) {
    if (at is NamedExpression &&
        dead.contains(
          '${_constructed(at.parent?.parent)}.${at.name.label.name}',
        )) {
      return true;
    }
  }
  return false;
}

List<ClassMember> _members(CompilationUnitMember d) {
  final body = switch (d) {
    ClassDeclaration() => d.body,
    MixinDeclaration() => d.body,
    ExtensionDeclaration() => d.body,
    _ => null,
  };
  return body is BlockClassBody ? body.members : const [];
}

/// The member or top-level declaration [node] is written in.
String? _owner(AstNode node) {
  for (AstNode? at = node; at != null; at = at.parent) {
    if (at is MethodDeclaration) return at.name.lexeme;
    if (at is FunctionDeclaration && at.parent is CompilationUnit) {
      return at.name.lexeme;
    }
  }
  return null;
}

List<String> _declared(CompilationUnitMember d) => switch (d) {
  ClassDeclaration() => [d.namePart.typeName.lexeme],
  EnumDeclaration() => [d.namePart.typeName.lexeme],
  MixinDeclaration() => [d.name.lexeme],
  FunctionDeclaration() => [d.name.lexeme],
  TopLevelVariableDeclaration() => [
    for (final v in d.variables.variables) v.name.lexeme,
  ],
  ExtensionTypeDeclaration() => [d.primaryConstructor.typeName.lexeme],
  TypeAlias() => [d.name.lexeme],
  _ => const [],
};

String? _on(ExtensionDeclaration e) =>
    e.onClause?.extendedType.toSource().split('<').first;

/// The widget classes of [units] that no chain of names from a `main()` or an
/// entry point reaches, as name -> file.
Map<String, String> _unmounted(Map<String, CompilationUnit> units) {
  final names = <String, List<CompilationUnitMember>>{};
  final extensions = <ExtensionDeclaration>[];
  final queue = <CompilationUnitMember>[];
  for (final unit in units.values) {
    for (final d in unit.declarations) {
      for (final name in _declared(d)) {
        (names[name] ??= []).add(d);
      }
      if (d is ExtensionDeclaration) extensions.add(d);
      if (d is FunctionDeclaration && d.name.lexeme == 'main' ||
          d.metadata.any((a) => a.toSource().contains('vm:entry-point'))) {
        queue.add(d);
      }
    }
  }
  // An extension is used through its members, never by its own name.
  queue.addAll(extensions.where((e) => !names.containsKey(_on(e))));
  final reached = <CompilationUnitMember>{...queue};
  final seen = <String>{};
  while (queue.isNotEmpty) {
    final visitor = _Names();
    queue.removeLast().accept(visitor);
    for (final name in visitor.found) {
      if (!seen.add(name)) continue;
      for (final d in [
        ...?names[name],
        ...extensions.where((e) => _on(e) == name),
      ]) {
        if (reached.add(d)) queue.add(d);
      }
    }
  }
  // A widget is what extends one, however many of our own classes between.
  final widgets = <String>{};
  var grew = true;
  while (grew) {
    grew = false;
    for (final unit in units.values) {
      for (final d in unit.declarations.whereType<ClassDeclaration>()) {
        final of =
            d.extendsClause?.superclass.toSource().split('<').first ?? '';
        if (of.endsWith('Widget') || widgets.contains(of)) {
          grew = widgets.add(d.namePart.typeName.lexeme) || grew;
        }
      }
    }
  }
  return {
    for (final MapEntry(key: path, value: unit) in units.entries)
      if (!path.contains('/generated/') && !path.startsWith('lib/l10n/'))
        for (final d in unit.declarations.whereType<ClassDeclaration>())
          if (widgets.contains(d.namePart.typeName.lexeme) &&
              !reached.contains(d))
            d.namePart.typeName.lexeme: path,
  };
}

void main(List<String> args) {
  final root = args.isEmpty ? Directory.current.path : args.first;
  final units = <String, CompilationUnit>{};
  final libraryOf = <String, String>{};
  for (final file in Directory(
    '$root/lib',
  ).listSync(recursive: true).whereType<File>()) {
    final path = file.path.substring(root.length + 1);
    if (!path.endsWith('.dart')) continue;
    final unit = parseString(
      content: file.readAsStringSync(),
      path: file.path,
    ).unit;
    units[path] = unit;
    var library = path;
    for (final part in unit.directives.whereType<PartOfDirective>()) {
      final uri = part.uri?.stringValue;
      if (uri != null) library = Uri.parse(path).resolve(uri).path;
    }
    libraryOf[path] = library;
  }
  final libraries = <String, List<String>>{};
  for (final entry in libraryOf.entries) {
    (libraries[entry.value] ??= []).add(entry.key);
  }

  final findings = <Map<String, String>>[
    for (final MapEntry(key: name, value: path) in _unmounted(units).entries)
      {'kind': 'screen', 'file': path, 'name': name},
  ];
  // Generated code and l10n take part in reachability only.
  units.removeWhere(
    (path, _) => path.contains('/generated/') || path.startsWith('lib/l10n/'),
  );
  libraries.removeWhere((library, _) => !units.containsKey(library));
  for (final files in libraries.values) {
    files.removeWhere((file) => !units.containsKey(file));
  }
  final dead = <String>{};
  final everything = [for (final unit in units.values) ...unit.declarations];
  for (final MapEntry(key: path, value: unit) in units.entries) {
    for (final widget in unit.declarations.whereType<ClassDeclaration>()) {
      final base = widget.extendsClause?.superclass.toSource() ?? '';
      if (!base.split('<').first.endsWith('Widget')) continue;
      final name = widget.namePart.typeName.lexeme;
      // The widget, what extends it, their States, and what is mixed into or
      // extends any of those: a part of it may be what calls the handler.
      final family = <String>{name};
      var grew = true;
      while (grew) {
        grew = false;
        for (final c in everything.whereType<ClassDeclaration>()) {
          final parent = c.extendsClause?.superclass.toSource() ?? '';
          final of = parent.startsWith('State<')
              ? parent.substring(6, parent.length - 1).split('<').first
              : parent.split('<').first;
          if (family.contains(of)) {
            grew = family.add(c.namePart.typeName.lexeme) || grew;
          }
        }
      }
      final scope = <AstNode>[
        for (final d in everything)
          if (d is ClassDeclaration &&
                  family.contains(d.namePart.typeName.lexeme) ||
              d is MixinDeclaration &&
                  family.any(
                    (f) => d.onClause?.toSource().endsWith(f) ?? false,
                  ) ||
              d is ExtensionDeclaration && family.contains(_on(d)))
            d,
      ];
      final used = {
        for (final node in scope)
          for (final id in _identifiers(node))
            if (!_comparedWithNull(id)) id.name,
      };
      for (final field in _members(widget).whereType<FieldDeclaration>()) {
        for (final v in field.fields.variables) {
          final handler = v.name.lexeme;
          if (!handler.startsWith(RegExp('on[A-Z]')) || field.isStatic) {
            continue;
          }
          if (used.contains(handler)) continue;
          dead.add('$name.$handler');
          findings.add({
            'kind': 'handler',
            'file': path,
            'name': '$name.$handler',
          });
        }
      }
    }
  }

  for (final MapEntry(key: library, value: files) in libraries.entries) {
    if (!library.startsWith('lib/barechat/ui/')) continue;
    final private = <String, String>{};
    for (final file in files) {
      for (final d in units[file]!.declarations) {
        if (d is FunctionDeclaration && d.name.lexeme.startsWith('_')) {
          private[d.name.lexeme] = file;
        }
        for (final m in _members(d).whereType<MethodDeclaration>()) {
          if (m.name.lexeme.startsWith('_') &&
              !m.isGetter &&
              !m.isSetter &&
              !m.isOperator) {
            private[m.name.lexeme] = file;
          }
        }
      }
    }
    final from = <String, Set<String?>>{};
    for (final file in files) {
      for (final id in _identifiers(units[file]!)) {
        if (!private.containsKey(id.name) || _handedToDead(id, dead)) continue;
        final owner = _owner(id);
        if (owner != id.name) (from[id.name] ??= {}).add(owner);
      }
    }
    final reached = <String>{};
    var grew = true;
    while (grew) {
      grew = false;
      for (final name in private.keys) {
        if (reached.contains(name)) continue;
        if (from[name]?.any(
              (o) => !private.containsKey(o) || reached.contains(o),
            ) ??
            false) {
          reached.add(name);
          grew = true;
        }
      }
    }
    for (final MapEntry(key: name, value: file) in private.entries) {
      if (!reached.contains(name)) {
        findings.add({'kind': 'method', 'file': file, 'name': name});
      }
    }
  }

  findings.sort(
    (a, b) => '${a['file']}${a['name']}'.compareTo('${b['file']}${b['name']}'),
  );
  stdout.writeln(jsonEncode(findings));
}
