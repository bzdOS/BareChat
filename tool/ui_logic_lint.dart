// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// "Logic in UI" lint (owner order 08.12: decisions belong in the core; the guard stands in the gate).
// A real Dart AST walk (package:analyzer parseString, syntactic only, like tool/static_ui_lint.dart), never a
// regex over source. Prints ONE JSON document on stdout; scripts/check_ui_logic.py compares it with
// tool/ui_logic_baseline.json (a frozen baseline that may only shrink).
//
// Usage: dart run tool/ui_logic_lint.dart [--root DIR]     (DIR default: the current directory)
//
// SCOPE: <root>/lib/barechat/**/*.dart except
//   - generated files: *.g.dart, *.freezed.dart, anything under a generated/ directory;
//   - the FFI glue: lib/barechat/backend/rust_sdk_backend.dart, ffi_overrides*.dart (none today), *_bindings.dart.
//
// FINDING CLASSES (decision sites that belong in the core):
//   matrix-error  a string literal whose whole value matches ^M_[A-Z_]+$ (Dart deciding on a homeserver error
//                 code). needle = the literal.
//   retry-timer   Future.delayed(..), Timer(..), Timer.periodic(..) with a for/while/do loop or a catch clause as
//                 an AST ancestor (up to the enclosing named function/method), or inside a function/method whose
//                 name starts with retry/resend/reconnect/backoff (case-insensitive). needle = Future.delayed |
//                 Timer | Timer.periodic.
//   list-order    .sort(..) / .sorted(..) invoked on a target, only in the room-list / timeline files
//                 (chat_list.dart, room_store.dart, spaces_sidebar.dart, chat_view.dart, chat_controller.dart,
//                 thread_view.dart). needle = sort | sorted.
//   resend        inside a catch clause or a retry*/resend* function, an invocation of a backend send/upload
//                 method. The method list is DERIVED from the AST of lib/barechat/domain/matrix_backend.dart
//                 (abstract MatrixBackend) and lib/barechat/barechat_backend.dart (the app-facing facade): every
//                 method/function there whose name starts with send or upload. A new send method is covered
//                 without touching this file. needle = the callee name.
//
// Each finding: {file, function, class, needle}; function = Class.method / top-level name / "<top>"; no line
// numbers (the baseline is keyed by those four fields plus a repeat count). The "line" key is informational.
library;

import 'dart:convert';
import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';

const _backendFiles = [
  'lib/barechat/domain/matrix_backend.dart',
  'lib/barechat/barechat_backend.dart',
];
const _listOrderFiles = {
  'chat_list.dart',
  'room_store.dart',
  'spaces_sidebar.dart',
  'chat_view.dart',
  'chat_controller.dart',
  'thread_view.dart',
};
final _matrixError = RegExp(r'^M_[A-Z_]+$');
final _retryName = RegExp(r'^(retry|resend|reconnect|backoff)', caseSensitive: false);
final _sendName = RegExp(r'^(send|upload)');

bool _excluded(String rel) {
  final base = rel.split('/').last;
  return base.endsWith('.g.dart') ||
      base.endsWith('.freezed.dart') ||
      base.endsWith('_bindings.dart') ||
      base.startsWith('ffi_overrides') ||
      rel.contains('/generated/') ||
      rel == 'lib/barechat/backend/rust_sdk_backend.dart';
}

String? _declName(AstNode n) {
  if (n is MethodDeclaration) return n.name.lexeme;
  if (n is FunctionDeclaration) return n.name.lexeme;
  if (n is ConstructorDeclaration) return n.name?.lexeme ?? 'new';
  return null;
}

String? _className(AstNode n) {
  if (n is ClassDeclaration) return n.name.lexeme;
  if (n is MixinDeclaration) return n.name.lexeme;
  if (n is EnumDeclaration) return n.name.lexeme;
  if (n is ExtensionDeclaration) return n.name?.lexeme ?? '<extension>';
  if (n is ExtensionTypeDeclaration) return n.name.lexeme;
  return null;
}

class _Ctx {
  String function = '<top>';
  String cls = '';
  bool retryFn = false; // some enclosing named function is retry*/resend*/...
  bool inLoopOrCatch = false; // loop/catch ancestor below the nearest named declaration
  bool inCatch = false; // catch ancestor below the nearest named declaration
}

_Ctx _context(AstNode node) {
  final c = _Ctx();
  String? outerFn;
  var sawNamed = false;
  for (AstNode? p = node.parent; p != null; p = p.parent) {
    final dn = _declName(p);
    if (dn != null) {
      sawNamed = true;
      outerFn = dn; // keep overwriting: the OUTERMOST named declaration names the context
      if (_retryName.hasMatch(dn)) c.retryFn = true;
      continue;
    }
    final cn = _className(p);
    if (cn != null) {
      c.cls = cn;
      continue;
    }
    if (!sawNamed) {
      if (p is ForStatement || p is WhileStatement || p is DoStatement) c.inLoopOrCatch = true;
      if (p is CatchClause) {
        c.inLoopOrCatch = true;
        c.inCatch = true;
      }
    }
  }
  if (outerFn != null) {
    c.function = c.cls.isEmpty ? outerFn : '${c.cls}.$outerFn';
  } else if (c.cls.isNotEmpty) {
    c.function = '${c.cls}.<decl>';
  }
  return c;
}

class _Visitor extends RecursiveAstVisitor<void> {
  final String rel;
  final Set<String> sendNames;
  final List<Map<String, Object>> out;
  _Visitor(this.rel, this.sendNames, this.out);

  void _add(AstNode n, String cls, String needle, _Ctx c) {
    out.add({
      'file': rel,
      'function': c.function,
      'class': cls,
      'needle': needle,
      'line': (n.root is CompilationUnit) ? (n.root as CompilationUnit).lineInfo.getLocation(n.offset).lineNumber : 0,
    });
  }

  @override
  void visitSimpleStringLiteral(SimpleStringLiteral node) {
    if (_matrixError.hasMatch(node.value)) _add(node, 'matrix-error', node.value, _context(node));
    super.visitSimpleStringLiteral(node);
  }

  void _timer(AstNode node, String needle) {
    final c = _context(node);
    if (c.inLoopOrCatch || c.retryFn) _add(node, 'retry-timer', needle, c);
  }

  @override
  void visitInstanceCreationExpression(InstanceCreationExpression node) {
    final t = node.constructorName.type.name.lexeme;
    final n = node.constructorName.name?.name;
    if (t == 'Future' && n == 'delayed') _timer(node, 'Future.delayed');
    if (t == 'Timer' && n == null) _timer(node, 'Timer');
    if (t == 'Timer' && n == 'periodic') _timer(node, 'Timer.periodic');
    super.visitInstanceCreationExpression(node);
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    final name = node.methodName.name;
    final target = node.target;
    final tname = target is SimpleIdentifier ? target.name : null;
    if (tname == 'Future' && name == 'delayed') _timer(node, 'Future.delayed');
    if (tname == 'Timer' && name == 'periodic') _timer(node, 'Timer.periodic');
    if (target == null && !node.isCascaded && name == 'Timer') _timer(node, 'Timer');
    if ((name == 'sort' || name == 'sorted') &&
        node.realTarget != null &&
        _listOrderFiles.contains(rel.split('/').last)) {
      _add(node, 'list-order', name, _context(node));
    }
    if (sendNames.contains(name)) {
      final c = _context(node);
      if (c.inCatch || c.retryFn) _add(node, 'resend', name, c);
    }
    super.visitMethodInvocation(node);
  }
}

class _NameCollector extends RecursiveAstVisitor<void> {
  final Set<String> names;
  _NameCollector(this.names);
  @override
  void visitMethodDeclaration(MethodDeclaration node) {
    final n = node.name.lexeme;
    if (_sendName.hasMatch(n)) names.add(n);
    super.visitMethodDeclaration(node);
  }

  @override
  void visitFunctionDeclaration(FunctionDeclaration node) {
    final n = node.name.lexeme;
    if (_sendName.hasMatch(n)) names.add(n);
    super.visitFunctionDeclaration(node);
  }
}

void main(List<String> args) {
  var root = Directory.current.path;
  final i = args.indexOf('--root');
  if (i >= 0 && i + 1 < args.length) root = Directory(args[i + 1]).absolute.path;
  root = root.replaceAll(RegExp(r'/+$'), '');
  final dir = Directory('$root/lib/barechat');
  if (!dir.existsSync()) {
    stderr.writeln('ui_logic_lint: no lib/barechat under $root');
    exit(2);
  }

  final sendNames = <String>{};
  for (final rel in _backendFiles) {
    final f = File('$root/$rel');
    if (!f.existsSync()) continue;
    final r = parseString(content: f.readAsStringSync(), path: f.path, throwIfDiagnostics: false);
    r.unit.visitChildren(_NameCollector(sendNames));
  }

  final files = dir
      .listSync(recursive: true)
      .whereType<File>()
      .where((f) => f.path.endsWith('.dart'))
      .map((f) => f.path.substring(root.length + 1).replaceAll('\\', '/'))
      .where((rel) => !_excluded(rel))
      .toList()
    ..sort();

  final findings = <Map<String, Object>>[];
  var parseFailures = 0;
  for (final rel in files) {
    try {
      final src = File('$root/$rel').readAsStringSync();
      final r = parseString(content: src, path: '$root/$rel', throwIfDiagnostics: false);
      r.unit.visitChildren(_Visitor(rel, sendNames, findings));
    } catch (e) {
      parseFailures++;
      stderr.writeln('ui_logic_lint: FAILED TO PARSE $rel: $e');
    }
  }
  stdout.writeln(jsonEncode({
    'files_scanned': files.length,
    'parse_failures': parseFailures,
    'backend_send_methods': (sendNames.toList()..sort()),
    'findings': findings,
  }));
}
