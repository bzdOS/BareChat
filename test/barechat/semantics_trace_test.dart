// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-PLAT-065: the opt-in semantics trace and the engine replay model.
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:barechat/barechat/devtools/ax_tree_model.dart';
import 'package:barechat/barechat/devtools/semantics_trace.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class TraceTestBinding extends AutomatedTestWidgetsFlutterBinding
    with SemanticsTraceMixin {
  static TraceTestBinding ensureInitialized() {
    return _i ??= TraceTestBinding();
  }

  static TraceTestBinding? _i;
}

SpiedNode n(int id, [List<int> children = const []]) =>
    SpiedNode(id, '', '', const ui.Rect.fromLTWH(0, 0, 10, 10), children);

class TraceParsed {
  final List<String> headers = [];
  final List<List<String>> u = [];
  final List<int> nLinesAfterU = [];
  final List<List<String>> v = [];
}

TraceParsed parse(String text) {
  final p = TraceParsed();
  for (final line in text.split('\n')) {
    if (line.isEmpty) continue;
    final f = line.split(' ');
    switch (f[0]) {
      case 'SEMTRACE':
        p.headers.add(line);
      case 'U':
        p.u.add(f);
        p.nLinesAfterU.add(0);
      case 'N':
        expect(p.u, isNotEmpty, reason: 'N before any U: $line');
        p.nLinesAfterU[p.nLinesAfterU.length - 1]++;
        expect(f.length, 10, reason: 'N line must split in 10 fields: $line');
      case 'V':
        p.v.add(f);
      default:
        fail('unknown record: $line');
    }
  }
  return p;
}

void sendNode(ui.SemanticsUpdateBuilder b, int id, List<int> children) {
  b.updateNode(
    id: id,
    flags: ui.SemanticsFlags(),
    actions: 0,
    maxValueLength: 0,
    currentValueLength: 0,
    textSelectionBase: 0,
    textSelectionExtent: 0,
    platformViewId: 0,
    scrollChildren: 0,
    scrollIndex: 0,
    traversalParent: 0,
    scrollPosition: 0,
    scrollExtentMax: 0,
    scrollExtentMin: 0,
    rect: const ui.Rect.fromLTWH(0, 0, 10, 10),
    identifier: '',
    label: 'zqx-cap-label',
    labelAttributes: const [],
    value: '',
    valueAttributes: const [],
    increasedValue: '',
    increasedValueAttributes: const [],
    decreasedValue: '',
    decreasedValueAttributes: const [],
    hint: '',
    hintAttributes: const [],
    tooltip: '',
    textDirection: ui.TextDirection.ltr,
    transform: Float64List.fromList(List.filled(16, 0)),
    hitTestTransform: Float64List.fromList(List.filled(16, 0)),
    childrenInTraversalOrder: Int32List.fromList(children),
    childrenInHitTestOrder: Int32List.fromList(children),
    additionalActions: Int32List(0),
    controlsNodes: null,
    inputType: ui.SemanticsInputType.none,
    locale: null,
    minValue: '',
    maxValue: '',
  );
}

void main() {
  TraceTestBinding.ensureInitialized();

  group('trace output', () {
    late StringBuffer out;
    setUp(() {
      out = StringBuffer();
      SemanticsTrace.sinkOverride = out;
    });
    tearDown(() async {
      await SemanticsTrace.resetForTesting();
      SemanticsTrace.sinkOverride = null;
    });

    testWidgets('route push and pop writes redacted U/N blocks', (t) async {
      final handle = t.ensureSemantics();
      const labels = ['zqx-secret-label', 'zqx-secret-tooltip'];
      await t.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (c) => Scaffold(
              body: Column(
                children: [
                  Semantics(
                    label: labels[0],
                    value: 'zqx-secret-value',
                    hint: 'zqx-secret-hint',
                    identifier: 'my ident',
                    child: const SizedBox(width: 50, height: 50),
                  ),
                  Tooltip(
                    message: labels[1],
                    child: TextButton(
                      onPressed: () => Navigator.of(c).push(
                        MaterialPageRoute<void>(
                          builder: (_) => Scaffold(
                            appBar: AppBar(
                              title: const Text('zqx-secret-title'),
                            ),
                            body: const Text('zqx-secret-body'),
                          ),
                        ),
                      ),
                      child: const Text('zqx-secret-button'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await t.tap(find.text('zqx-secret-button'));
      await t.pumpAndSettle();
      Navigator.of(t.element(find.text('zqx-secret-body'))).pop();
      await t.pumpAndSettle();
      final text = out.toString();
      handle.dispose();

      expect(text, startsWith('SEMTRACE v1 start pid=$pid\n'));
      expect(text, isNot(contains('zqx-')));
      final p = parse(text);
      expect(p.u.length, greaterThanOrEqualTo(3));
      for (var i = 0; i < p.u.length; i++) {
        expect(p.u[i][1], '${i + 1}');
        expect(p.u[i][3], 'n=${p.nLinesAfterU[i]}');
      }
      expect(text, contains(' id=my_ident '));
      expect(RegExp(r' lb=16 ').hasMatch(text), isTrue); // length only
      // Print one real block for the report.
      final lines = text.split('\n');
      final at = lines.indexWhere((l) => l.startsWith('U 1 '));
      debugPrint(lines.skip(at).take(1 + p.nLinesAfterU[0]).join('\n'));
    });
  });

  test('size cap: one cap line, then only up to N more V lines', () async {
    final dir = Directory.systemTemp.createTempSync('semcap');
    final path = '${dir.path}/trace.log';
    SemanticsTrace.pathOverride = path;
    SemanticsTrace.capBytes = 300;
    SemanticsTrace.capViolationLines = 2;
    addTearDown(() async {
      await SemanticsTrace.resetForTesting();
      SemanticsTrace.pathOverride = null;
      SemanticsTrace.capBytes = 16 * 1024 * 1024;
      SemanticsTrace.capViolationLines = 1000;
      dir.deleteSync(recursive: true);
    });
    void batch(List<(int, List<int>)> nodes) {
      final b = SemanticsTrace.wrap(ui.SemanticsUpdateBuilder());
      for (final (id, ch) in nodes) {
        sendNode(b, id, ch);
      }
      b.build();
    }

    batch([
      (0, [1]),
      (1, [2]),
      (2, []),
    ]);
    batch([
      (0, [1]),
    ]);
    batch([
      (0, [1]),
      (1, [2]),
      (2, []),
      (3, []),
    ]);
    // Past the cap now. Each of these is a rejected batch (V lines).
    for (var i = 0; i < 4; i++) {
      batch([
        (0, [9 + i, 9 + i]),
      ]);
    }
    await SemanticsTrace.flushForTesting();
    final text = File(path).readAsStringSync();
    expect(text, isNot(contains('zqx-')));
    final lines = text.trim().split('\n');
    final capAt = lines.indexWhere((l) => l.startsWith('SEMTRACE cap bytes='));
    expect(capAt, greaterThan(0));
    expect(lines.where((l) => l.startsWith('SEMTRACE cap')), hasLength(1));
    final n = int.parse(lines[capAt].split('=')[1]);
    expect(n, greaterThan(300));
    expect(
      lines.skip(capAt + 1).every((l) => l.startsWith('V ')),
      isTrue,
      reason: text,
    );
    expect(lines.skip(capAt + 1), hasLength(2));
  });

  test('(b) moving a node and not re-sending its child is rejected', () {
    final m = AxTreeModel()
      ..apply([
        n(0, [1]),
        n(1, [2]),
        n(2),
      ]);
    expect(m.engineViolations, isEmpty);
    m.apply([
      n(0, [3]),
      n(3, [1]),
      n(1, [2]), // 2 is not re-sent
    ]);
    final pend = m.byCode('LEFT_PENDING');
    expect(pend, hasLength(1), reason: '${m.engineViolations}');
    expect(pend.single.detail, 'Nodes left pending by the update: 2');
    expect(m.byRule('LOSS'), isNotEmpty);
  });

  test('(c) a reparent with the whole subtree re-sent is accepted', () {
    final m = AxTreeModel()
      ..apply([
        n(0, [1]),
        n(1, [2]),
        n(2),
      ]);
    m.apply([
      n(0, [3]),
      n(3, [1]),
      n(1, [2]),
      n(2),
    ]);
    expect(m.engineViolations, isEmpty);
    expect(m.violations, isEmpty);
  });

  test('engine wording for the other rejections', () {
    final dup = AxTreeModel()
      ..apply([
        n(0, [1, 1]),
        n(1),
      ]);
    expect(
      dup.byCode('DUP_CHILD').single.detail,
      'Node 0 has duplicate child id 1',
    );
    final stolen = AxTreeModel()
      ..apply([
        n(0, [1, 2]),
        n(1),
        n(2),
      ])
      ..apply([
        n(2, [1]),
      ]);
    expect(stolen.engineViolations, isNotEmpty);
    final unsent = AxTreeModel()
      ..apply([
        n(0, [1, 2]),
        n(1),
        n(2),
      ])
      ..apply([
        n(1, [2]),
      ]);
    expect(
      unsent.byCode('MOVED_UNSENT').single.detail,
      contains('Node 2 moved from 0 to 1'),
    );
  });

  test('(d) with the variable unset nothing is written', () async {
    SemanticsTrace.pathOverride = null;
    SemanticsTrace.environmentOverride = const {};
    addTearDown(() => SemanticsTrace.environmentOverride = null);
    expect(SemanticsTrace.enabled, isFalse);
    expect(SemanticsTrace.installBindingIfEnabled(), isFalse);
    final inner = ui.SemanticsUpdateBuilder();
    expect(identical(SemanticsTrace.wrap(inner), inner), isTrue);
    SemanticsTrace.environmentOverride = const {SemanticsTrace.envName: ''};
    expect(SemanticsTrace.enabled, isFalse);
    SemanticsTrace.environmentOverride = const {
      SemanticsTrace.envName: 'relative/trace.log',
    };
    expect(SemanticsTrace.enabled, isFalse);
    SemanticsTrace.environmentOverride = const {
      SemanticsTrace.envName: '/tmp/x.log',
    };
    expect(SemanticsTrace.enabled, isTrue);
  });
}
