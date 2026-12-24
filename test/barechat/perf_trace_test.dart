// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:barechat/barechat/perf_trace.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// The freeze diagnosis must (a) not change what the wrapped call returns,
/// (b) name a blocking call WHILE it blocks (only a second isolate can: the
/// blocked one writes nothing until it is free), and (c) cost next to nothing.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('wrappers pass arguments and results through, for several arities', () {
    final a0 = PerfTrace.w0<int>('t_a0', () => 7);
    final a1 = PerfTrace.w1<int, int>('t_a1', (x) => x + 1);
    final a3 = PerfTrace.w3<int, String, bool, String>(
      't_a3',
      (x, s, b) => '$x$s$b',
    );
    expect(a0(), 7);
    expect(a1(41), 42);
    expect(a3(1, 'x', true), '1xtrue');
    expect(PerfTrace.statsFor('t_a1')['count'], 1);
  });

  test('an exception inside the call still clears the in-call slot', () {
    final boom = PerfTrace.w0<void>('t_boom', () => throw StateError('x'));
    expect(boom, throwsStateError);
    expect(PerfTrace.snapshot()['inFfi'], isNull);
    expect(PerfTrace.statsFor('t_boom')['count'], 1);
  });

  test('a measuring run logs every gap over its bound, whatever was inside',
      () {
    expect(PerfTrace.stallBoundMicros({'BARECHAT_PERF_STALL_MS': '100'}),
        100000);
    expect(PerfTrace.stallBoundMicros(const {}), 0);
    int? measured(int gap) => PerfTrace.lateBeatMs(gap,
        bound: 100000, beat: 20000, slowCall: true);
    expect(measured(100000), isNull);
    expect(measured(101000), 101);
    int? ordinary(int gap, {bool slow = false}) => PerfTrace.lateBeatMs(gap,
        bound: 0, beat: 100000, slowCall: slow);
    expect(ordinary(400000), isNull);
    expect(ordinary(401000), 301);
    expect(ordinary(900000, slow: true), isNull);
  });

  test('a call over 50 ms is logged with its name and duration', () {
    final slow = PerfTrace.w0<void>(
      't_slow',
      () => sleep(const Duration(milliseconds: 120)),
    );
    slow();
    final lines = PerfTrace.recentLines
        .map((l) => jsonDecode(l) as Map<String, dynamic>)
        .where((m) => m['k'] == 'ffi_slow' && m['call'] == 't_slow')
        .toList();
    expect(lines, hasLength(1));
    expect(lines.single['ms'], inInclusiveRange(100, 400));
    expect(PerfTrace.statsFor('t_slow')['maxUs'], greaterThan(100000));
  });

  test('the watchdog names a blocking call while it is still blocking', () async {
    final dir = Directory.systemTemp.createTempSync('perf_trace_test');
    addTearDown(() => dir.deleteSync(recursive: true));
    PerfTrace.measureProcessorWait = true;
    addTearDown(() => PerfTrace.measureProcessorWait = false);
    await PerfTrace.start(dir.path);
    expect(PerfTrace.snapshot()['watchdog'], isTrue);

    final blocked = PerfTrace.w0<void>(
      't_blocked',
      () => sleep(const Duration(milliseconds: 900)),
    );
    final uiFile = File('${dir.path}/perf-trace.jsonl');
    final wdFile = File('${dir.path}/perf-trace-watchdog.jsonl');
    // While `blocked` runs, this isolate does nothing at all; the lines it
    // leaves can only have come from the watchdog.
    blocked();
    await PerfTrace.stop();

    final rows = [...uiFile.readAsLinesSync(), ...wdFile.readAsLinesSync()]
        .map((l) => jsonDecode(l) as Map<String, dynamic>)
        .toList();
    final fromWatchdog = rows.where(
      (m) => m['src'] == 'watchdog' && m['k'] == 'ffi_blocked',
    );
    expect(fromWatchdog, isNotEmpty, reason: rows.join('\n'));
    expect(fromWatchdog.first['call'], 't_blocked');
    expect(fromWatchdog.first['ms'], inInclusiveRange(200, 800));
    final slow = rows.firstWhere(
      (m) => m['src'] == 'ui' && m['k'] == 'ffi_slow' && m['call'] == 't_blocked',
    );
    // A diagnostic build tells the processor wait apart from the call where
    // the kernel counts it; a sleep is the call's own time.
    if (Platform.isLinux) {
      expect(slow['waitMs'], inInclusiveRange(0, slow['ms']));
    }
    for (final m in rows) {
      // Only names, durations and timestamps: nothing else may leak in.
      expect(
        m.keys.toSet().difference({'t', 'src', 'k', 'call', 'ms', 'pid', 'os', 'ffiNames',
            'waitMs', 'totalMs', 'buildMs', 'rasterMs', 'n', 'over16', 'over100', 'over1000',
            'worstTotalMs', 'worstBuildMs', 'worstRasterMs', 'note', 'error'}),
        isEmpty,
        reason: '$m',
      );
    }
  });

  test('a background call is listed while it runs and counted when it ends', () async {
    final gate = Completer<int>();
    final running = PerfTrace.background<int>('t_bg', () => gate.future);
    // Still running: it must be visible, or a 70 s call would look like nothing.
    final during = (PerfTrace.snapshot()['inBackground']! as List)
        .cast<Map<String, Object?>>()
        .where((m) => m['call'] == 't_bg');
    expect(during, hasLength(1));
    await Future<void>.delayed(const Duration(milliseconds: 250));
    gate.complete(5);
    expect(await running, 5);

    final after = (PerfTrace.snapshot()['inBackground']! as List)
        .cast<Map<String, Object?>>()
        .where((m) => m['call'] == 't_bg');
    expect(after, isEmpty);
    expect(PerfTrace.statsFor('bg:t_bg')['count'], 1);
    final slow = PerfTrace.recentLines
        .map((l) => jsonDecode(l) as Map<String, dynamic>)
        .where((m) => m['k'] == 'bg_slow' && m['call'] == 't_bg');
    expect(slow, hasLength(1));
  });

  test('a background call that throws is still removed from the running list', () async {
    await expectLater(
      PerfTrace.background<void>('t_bg_boom', () async => throw StateError('x')),
      throwsStateError,
    );
    final left = (PerfTrace.snapshot()['inBackground']! as List)
        .cast<Map<String, Object?>>()
        .where((m) => m['call'] == 't_bg_boom');
    expect(left, isEmpty);
  });

  test('an app event carries its name and numbers, and a long error is cut', () {
    PerfTrace.event('t_event', n: 3, ms: 12);
    PerfTrace.event('t_event_failed', error: 'x' * 500);
    final rows = PerfTrace.recentLines
        .map((l) => jsonDecode(l) as Map<String, dynamic>)
        .where((m) => m['k'] == 'app')
        .toList();
    final ok = rows.firstWhere((m) => m['call'] == 't_event');
    expect(ok['n'], 3);
    expect(ok['ms'], 12);
    expect(ok.containsKey('error'), isFalse);
    final failed = rows.firstWhere((m) => m['call'] == 't_event_failed');
    expect((failed['error'] as String).length, 160);
  });

  test('overhead per wrapped call (measured, JIT: an upper bound)', () {
    int plain(int x) => x + 1;
    final wrapped = PerfTrace.w1<int, int>('t_bench', plain);
    const n = 2000000;
    var acc = 0;
    for (var i = 0; i < 200000; i++) {
      acc += wrapped(i) + plain(i); // warm up
    }
    final sw1 = Stopwatch()..start();
    for (var i = 0; i < n; i++) {
      acc += plain(i);
    }
    sw1.stop();
    final sw2 = Stopwatch()..start();
    for (var i = 0; i < n; i++) {
      acc += wrapped(i);
    }
    sw2.stop();
    final plainNs = sw1.elapsedMicroseconds * 1000 / n;
    final wrappedNs = sw2.elapsedMicroseconds * 1000 / n;
    // ignore: avoid_print
    print('PERF plain=${plainNs.toStringAsFixed(1)} ns  '
        'wrapped=${wrappedNs.toStringAsFixed(1)} ns  '
        'overhead=${(wrappedNs - plainNs).toStringAsFixed(1)} ns/call  (acc=$acc)');
    // A synchronous FFI call into the core costs microseconds to seconds, so
    // even a generous 2 µs bound is a rounding error next to it.
    expect(wrappedNs - plainNs, lessThan(2000));
  });

  // ── route_push and tap_slow ──────────────────────────────────────────────
  List<Map<String, dynamic>> linesOf(String k) => PerfTrace.recentLines
      .map((l) => jsonDecode(l) as Map<String, dynamic>)
      .where((m) => m['k'] == k)
      .toList();

  // The probes read this clock, so what a screen "takes" is what the test says
  // and not what the machine under load adds.
  var clockUs = 1000000;
  void spend(int ms) => clockUs += ms * 1000;
  late final int Function() realClock;
  setUpAll(() {
    realClock = PerfTrace.clockUs;
    PerfTrace.clockUs = () => clockUs;
  });
  tearDownAll(() => PerfTrace.clockUs = realClock);

  /// A page whose build takes [ms] on the probes' clock.
  Widget spinPage(int ms) => Builder(builder: (_) {
        spend(ms);
        return const Scaffold(body: Text('page'));
      });

  Future<NavigatorState> pumpApp(WidgetTester tester) async {
    await tester.pumpWidget(MaterialApp(
      navigatorObservers: [PerfTrace.navigatorObserver],
      home: const Scaffold(body: Text('home')),
    ));
    return tester.state<NavigatorState>(find.byType(Navigator));
  }

  testWidgets('a route whose first frame is slow leaves a route_push line',
      (tester) async {
    final nav = await pumpApp(tester);
    nav.push(MaterialPageRoute<void>(
      settings: const RouteSettings(name: '/t_slow_route'),
      builder: (_) => spinPage(90),
    ));
    await tester.pumpAndSettle();
    final rows = linesOf('route_push').where((m) => m['name'] == '/t_slow_route');
    expect(rows, hasLength(1));
    expect(rows.single['ms'], greaterThanOrEqualTo(80));
    expect(rows.single.keys.toSet(), {'t', 'src', 'k', 'name', 'ms'});
    final stats = (PerfTrace.snapshot()['routes']! as List)
        .cast<Map<String, Object?>>()
        .firstWhere((m) => m['name'] == '/t_slow_route');
    expect(stats['count'], 1);
  });

  testWidgets('a fast route leaves no route_push line but is counted',
      (tester) async {
    final nav = await pumpApp(tester);
    nav.push(MaterialPageRoute<void>(
      settings: const RouteSettings(name: '/t_fast_route'),
      builder: (_) => spinPage(0),
    ));
    await tester.pumpAndSettle();
    expect(linesOf('route_push').where((m) => m['name'] == '/t_fast_route'),
        isEmpty);
    final stats = (PerfTrace.snapshot()['routes']! as List)
        .cast<Map<String, Object?>>()
        .firstWhere((m) => m['name'] == '/t_fast_route');
    expect(stats['count'], 1);
  });

  testWidgets('an unnamed route is named by type, never by content',
      (tester) async {
    final nav = await pumpApp(tester);
    nav.push(MaterialPageRoute<void>(builder: (_) => spinPage(90)));
    await tester.pumpAndSettle();
    final names = linesOf('route_push').map((m) => m['name'] as String);
    expect(names.any((n) => n.startsWith('MaterialPageRoute')), isTrue);
  });

  group('tap_slow', () {
    setUp(PerfTrace.startInputProbe);
    tearDown(PerfTrace.stopInputProbe);

    Future<void> pumpTapApp(WidgetTester tester, int spinMs) async {
      await tester.pumpWidget(MaterialApp(
        navigatorObservers: [PerfTrace.navigatorObserver],
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => GestureDetector(
              key: const ValueKey('t_target'),
              behavior: HitTestBehavior.opaque,
              onTap: () => setState(() {}),
              child: Builder(builder: (_) {
                if (_armed) spend(spinMs);
                return const SizedBox.expand();
              }),
            ),
          ),
        ),
      ));
    }

    testWidgets('a tap answered after 150 ms is logged with the route',
        (tester) async {
      await pumpTapApp(tester, 150);
      _armed = true;
      final before = linesOf('tap_slow').length;
      await tester.tap(find.byKey(const ValueKey('t_target')));
      await tester.pump();
      _armed = false;
      final rows = linesOf('tap_slow');
      expect(rows.length, before + 1);
      expect(rows.last['ms'], greaterThanOrEqualTo(120));
      expect(rows.last['route'], isA<String>());
      expect(rows.last.keys.toSet(), {'t', 'src', 'k', 'ms', 'route'});
    });

    testWidgets('a fast tap leaves no line', (tester) async {
      await pumpTapApp(tester, 0);
      _armed = true;
      final before = linesOf('tap_slow').length;
      await tester.tap(find.byKey(const ValueKey('t_target')));
      await tester.pump();
      _armed = false;
      expect(linesOf('tap_slow').length, before);
    });

    testWidgets('a long press and a drag give no sample even when slow',
        (tester) async {
      await pumpTapApp(tester, 150);
      _armed = true;
      final before = linesOf('tap_slow').length;
      final c = tester.getCenter(find.byKey(const ValueKey('t_target')));
      final held = await tester.startGesture(c);
      spend(450);
      await held.up();
      await tester.pump();
      final dragged = await tester.startGesture(c);
      await dragged.moveBy(const Offset(40, 0));
      await dragged.up();
      await tester.pump();
      _armed = false;
      expect(linesOf('tap_slow').length, before);
    });
  });
}

bool _armed = false;
