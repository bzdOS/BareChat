// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// Cheap, always-on diagnosis of UI freezes and slow calls.
///
/// Why it exists: a synchronous FFI call into the Rust core runs on the UI
/// isolate, so while it waits for the server nothing is drawn and no click
/// is taken. Without this module the only way to find which call it was is an
/// external `sample` of the process, and nothing remains afterwards.
///
/// What it records, and what each part costs:
///  * every synchronous FFI call (see `PerfTrace.w0`..`w13`, applied to the
///    lookups in rust_sdk_backend.dart): two monotonic clock reads, three
///    stores into native memory and three integer updates (count, total,
///    max per call name). No allocation on this path.
///  * a watchdog isolate reads that native slot every 250 ms. A call that has
///    lasted 200 ms is logged at once, then again at 1 s, 5 s, 15 s, 60 s and
///    every minute, so a freeze is named while it is still going on: a log
///    written by the blocked isolate itself could only appear when it is over.
///  * a 100 ms heartbeat on the UI isolate: a late tick (more than 300 ms)
///    is logged as `loop_late`; the watchdog logs `ui_stalled` when the
///    heartbeat stops for 3 s outside any FFI call. A measuring run sets
///    BARECHAT_PERF_STALL_MS in the environment: the heartbeat then runs five
///    times per that bound and every gap between beats over it is logged.
///  * frame timings from the engine (`addTimingsCallback`): a frame over
///    100 ms is logged, and every 10 s a summary when any frame was over 16 ms.
///  * `route_push`: a NavigatorObserver (`PerfTrace.navigatorObserver`, attached
///    to the app's GoRouter) times each push/replace from `didPush` to the end
///    of the first frame after it; a line `{"k":"route_push","name","ms"}` is
///    written at 50 ms or more, a per-name count/max is kept for /trace. The
///    name is the route's settings name, else the route type plus the page
///    widget type: never a room id, a user id or text from the UI.
///  * `tap_slow`: input-to-response latency. A global pointer route notes a
///    pointer down and, after the up, the end of the next frame; a line
///    `{"k":"tap_slow","ms","route"}` is written at 120 ms or more. Holds over
///    400 ms, moves over 18 px and multi-touch give no sample; no coordinates
///    or widget content are recorded.
///  * core calls that run on another isolate (`PerfTrace.background`): they
///    cannot freeze the UI, so they are not reported by the watchdog; they get
///    `bg:<name>` totals, a `bg_slow` line when one lasted 200 ms or more, and
///    /trace lists the ones still running as `inBackground`.
///
/// Where it goes: a ring of the last 200 lines in memory (served by the
/// inspect server at /trace) and two files in `<Documents>`: `perf-trace.jsonl`
/// (UI isolate, async sink) and `perf-trace-watchdog.jsonl` (the watchdog
/// isolate's own lines, so two writers never share one file), each rotated to
/// `.1` at 5 MiB. Merge the two by the `t` field. A slow event is one short
/// JSON line; nothing is written on the UI isolate while things are fast. Only call names, durations and
/// timestamps are recorded: no arguments, message text, tokens or user ids.
///
/// Off with `--dart-define=BARECHAT_PERF_TRACE=false`.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:developer' show Timeline;
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show FramePhase;

import 'package:barechat/barechat/app/app_output.dart';
import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart' show MaterialPage;
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart' show NavigatorObserver, Page, Route;

class PerfTrace {
  PerfTrace._();

  static const bool enabled = bool.fromEnvironment(
    'BARECHAT_PERF_TRACE',
    defaultValue: true,
  );

  /// A synchronous FFI call at least this long gets its own log line.
  static const int slowFfiMicros = 50 * 1000;

  /// Measuring runs only: the longest gap between heartbeats that goes
  /// unreported, µs; 0 in an ordinary run.
  static int stallBoundMicros(Map<String, String> environment) =>
      (int.tryParse(environment['BARECHAT_PERF_STALL_MS'] ?? '') ?? 0) * 1000;
  static final int _stallBound = stallBoundMicros(Platform.environment);
  static final int _beatMicros = _stallBound > 0
      ? _stallBound ~/ 5
      : 100 * 1000;

  /// What a heartbeat that came [gap] µs after the previous one is worth in the
  /// log, ms; null when nothing. A measuring run reports the whole gap, which
  /// is never shorter than the pause in it and also counts a pause that had a
  /// slow native call inside.
  static int? lateBeatMs(
    int gap, {
    required int bound,
    required int beat,
    required bool slowCall,
  }) {
    if (bound > 0) return gap > bound ? gap ~/ 1000 : null;
    final late = gap - beat;
    return !slowCall && late > 300000 ? late ~/ 1000 : null;
  }

  /// A core call that runs off the UI isolate is only worth a line when it is
  /// slow enough for a user to wait on the answer; it never freezes a frame.
  static const int slowBackgroundMicros = 200 * 1000;

  /// Background calls that have not returned yet, by serial number.
  static final Map<int, ({String name, int start})> _pending =
      <int, ({String name, int start})>{};
  static int _pendingSeq = 0;

  static const int _maxIds = 512;
  static const int _overflow = _maxIds - 1;
  static const int _ringSize = 200;
  static const int _rotateBytes = 5 * 1024 * 1024;

  // Shared with the watchdog isolate by address:
  //   [0] id of the FFI call in progress   [1] its start (µs, 0 = none)
  //   [2] heartbeat of the UI isolate (µs)
  static final Pointer<Int64> _slot = calloc<Int64>(8);

  static final List<String> _names = <String>[''];
  static final Map<String, int> _ids = <String, int>{};
  static final Int64List _count = Int64List(_maxIds);
  static final Int64List _total = Int64List(_maxIds);
  static final Int64List _max = Int64List(_maxIds);

  static final List<String?> _ring = List<String?>.filled(_ringSize, null);
  static int _ringPos = 0;

  static IOSink? _sink;
  static String? _path;
  static String? _watchdogPath;
  static SendPort? _watchdog;
  static Timer? _beat;
  static int _lastBeat = 0;
  static int _beats = 0;
  static bool _slowSinceBeat = false;

  static int _frames = 0, _f16 = 0, _f100 = 0, _f1000 = 0;
  static int _worstTotal = 0, _worstBuild = 0, _worstRaster = 0;
  static int _framesAll = 0, _f16All = 0, _f100All = 0, _f1000All = 0;

  static int _register(String name) {
    final known = _ids[name];
    if (known != null) return known;
    if (_names.length >= _overflow) return _overflow;
    final id = _names.length;
    _names.add(name);
    _ids[name] = id;
    _watchdog?.send(<Object>[id, name]);
    return id;
  }

  static String _nameOf(int id) => id > 0 && id < _names.length
      ? _names[id]
      : (id == _overflow ? 'other' : '#$id');

  // START_PROCESSOR_WAIT
  // purpose: How long the calling thread has stood in the processor queue, ns,
  //   so a slow call can say how much of its time the machine kept from it.
  // output: the kernel's counter for this thread; null where there is none.
  //   Reading it costs a file open and read, ~26 us per call against a budget
  //   of 2 us, so only a diagnostic build (the one the soak runs) reads it.
  // END_PROCESSOR_WAIT
  static bool measureProcessorWait = const bool.fromEnvironment(
    'BARECHAT_INSPECT',
  );
  static final File? _schedstat = Platform.isLinux || Platform.isAndroid
      ? File('/proc/thread-self/schedstat')
      : null;
  static int? _waitAtEnter;
  // The window thread's counter, kept open by [start]: opening a file of
  // /proc can wait for the kernel for a long time (120 ms measured), reading
  // an open one does not. Other isolates have none: they change threads.
  static RandomAccessFile? _ownSchedstat;

  static int? _processorWaitNs() {
    if (!measureProcessorWait) return null;
    try {
      final kept = _ownSchedstat;
      final String? text;
      if (kept == null) {
        text = _schedstat?.readAsStringSync();
      } else {
        kept.setPositionSync(0);
        text = String.fromCharCodes(kept.readSync(128));
      }
      final fields = text?.split(' ');
      return fields == null ? null : int.tryParse(fields[1]);
    } on Object {
      return null;
    }
  }

  @pragma('vm:prefer-inline')
  static int _enter(int id) {
    _waitAtEnter = _processorWaitNs();
    final t = Timeline.now;
    _slot[0] = id;
    _slot[1] = t;
    return t;
  }

  @pragma('vm:prefer-inline')
  static void _leave(int id, int t) {
    _slot[1] = 0;
    final d = Timeline.now - t;
    _count[id]++;
    _total[id] += d;
    if (d > _max[id]) _max[id] = d;
    if (d >= slowFfiMicros) {
      _slowSinceBeat = true;
      final before = _waitAtEnter;
      final after = before == null ? null : _processorWaitNs();
      _emit(<String, Object?>{
        'k': 'ffi_slow',
        'call': _nameOf(id),
        'ms': d ~/ 1000,
        if (before != null && after != null)
          'waitMs': (after - before) ~/ 1000000,
      });
    }
  }

  /// Times a core call that runs on another isolate. It does not touch the
  /// in-call slot — the UI isolate is not inside the core, so the watchdog
  /// must not report a freeze — but its duration (queue and isolate start
  /// included) lands in the per-name totals as `bg:<name>`, and one over
  /// [slowBackgroundMicros] leaves a `bg_slow` line: names and durations only.
  static Future<T> background<T>(String name, Future<T> Function() run) async {
    if (!enabled) return run();
    final id = _register('bg:$name');
    final t = Timeline.now;
    // A call that is still running leaves no totals line until it ends, so a
    // 70-second one would look like nothing happened: keep the running ones
    // where /trace can list them.
    final seq = _pendingSeq++;
    _pending[seq] = (name: name, start: t);
    try {
      return await run();
    } finally {
      _pending.remove(seq);
      final d = Timeline.now - t;
      _count[id]++;
      _total[id] += d;
      if (d > _max[id]) _max[id] = d;
      if (d >= slowBackgroundMicros) {
        _emit(<String, Object?>{'k': 'bg_slow', 'call': name, 'ms': d ~/ 1000});
      }
    }
  }

  /// Count-only auth diagnosis lines: one event name plus one enum param,
  /// never tokens, ids or message text. `event` is `auth_lost`,
  /// `signin_shown` or `logout_done`; `param` is the call (`sync`/`send`/
  /// `media`) for `auth_lost` or the reason (`user`/`401`/`key_change`) for
  /// `logout_done`.
  static void authEvent(String event, {String? param}) {
    if (!enabled) return;
    final e = <String, Object?>{'k': 'auth', 'call': event};
    if (param != null) e['p'] = param;
    _emit(e);
  }

  /// One line the app reports about itself: a name and, optionally, a count,
  /// a duration or the failure that stopped it. For the few spots where a
  /// `catch` would otherwise swallow the only evidence (e.g. the cold-start
  /// room read) — names and numbers, never room or message content.
  // START_STALL_WATCH
  static const Duration _stallTick = Duration(milliseconds: 8);
  static final Map<String, void Function()> _stalls =
      <String, void Function()>{};

  /// Lets a test without a started trace measure too.
  @visibleForTesting
  static bool watchStallsUnstarted = false;

  /// purpose: measure the longest stretch in which the UI isolate ran nothing
  /// (what the user sees as a hang) from now until the returned closer's window
  /// ends; reports it as the app event `<name>_stall` with `ms`.
  /// input: name of the action. output: closer taking how long to keep watching.
  /// sideEffects: an 8 ms timer while the window is open; nothing when the
  /// trace is not running. A second window of the same name closes the first.
  static void Function(Duration settle) watchStall(String name) {
    if (!enabled || (_beat == null && !watchStallsUnstarted)) return (_) {};
    _stalls.remove(name)?.call();
    var last = Timeline.now;
    var worst = 0;
    void tick() {
      final now = Timeline.now;
      worst = math.max(worst, now - last);
      last = now;
    }

    final timer = Timer.periodic(_stallTick, (_) => tick());
    late final void Function() close;
    close = () {
      if (!timer.isActive) return;
      tick();
      timer.cancel();
      if (identical(_stalls[name], close)) _stalls.remove(name);
      event('${name}_stall', ms: worst ~/ 1000);
    };
    _stalls[name] = close;
    return (settle) => Timer(settle, close);
  }
  // END_STALL_WATCH

  static void event(String name, {int? n, int? ms, Object? error}) {
    if (!enabled) return;
    final e = error == null ? null : '$error';
    _emit(<String, Object?>{
      'k': 'app',
      'call': name,
      'n': ?n,
      'ms': ?ms,
      if (e != null) 'error': e.length > 160 ? e.substring(0, 160) : e,
    });
  }

  /// A route push whose first frame took this long gets a `route_push` line.
  static const int slowRoutePushMs = 50;

  /// A tap whose answer took this long gets a `tap_slow` line.
  static const int slowTapMs = 120;

  /// Longer than this a press is a long press, not a tap: no sample.
  static const int _tapMaxHoldMs = 400;

  /// Moved further than this (logical px) it is a drag: no sample.
  static const double _tapMaxMovePx = 18;

  static const int _maxRouteNames = 128;

  /// The clock behind `route_push` and `tap_slow`, in microseconds. A test
  /// moves its own clock: with the real one, a loaded machine makes any
  /// screen slow.
  @visibleForTesting
  static int Function() clockUs = _timelineUs;

  static int _timelineUs() => Timeline.now;

  /// The observer to hand to the router's `observers`.
  static final NavigatorObserver navigatorObserver = _PerfRouteObserver();

  // route_push: per route name [count, max ms], and the current top route.
  static final Map<String, List<int>> _routeStats = <String, List<int>>{};
  static Route<dynamic>? _topRoute;

  // tap_slow: the pointer being tracked (-1 = none) and its state.
  static bool _inputProbe = false;
  static int _tapPointer = -1;
  static bool _tapValid = false;
  static int _tapStartUs = 0; // when the input happened (best estimate)
  static int _tapDownHandledUs = 0; // when the down was handled here
  static double _tapX = 0, _tapY = 0;
  static bool _tapFramePending = false;
  static int _tapPendingStartUs = 0;

  /// A route name that cannot carry an id or text: the settings name when it
  /// looks like a path pattern, else the route type and the page widget type.
  static String _routeName(Route<dynamic>? route) {
    if (route == null) return '';
    final settings = route.settings;
    final n = settings.name;
    if (n != null &&
        n.isNotEmpty &&
        !n.contains('!') &&
        !n.contains('@') &&
        !n.contains('%') &&
        !n.contains('?')) {
      return n.length > 64 ? n.substring(0, 64) : n;
    }
    var name = '${route.runtimeType}';
    if (settings is MaterialPage) {
      name = '$name/${settings.child.runtimeType}';
    } else if (settings is Page) {
      name = '$name/${settings.runtimeType}';
    }
    return name.length > 96 ? name.substring(0, 96) : name;
  }

  static void _routePushed(Route<dynamic> route) {
    final start = clockUs();
    final name = _routeName(route);
    SchedulerBinding.instance.addPostFrameCallback((_) {
      final ms = (clockUs() - start) ~/ 1000;
      var st = _routeStats[name];
      if (st == null && _routeStats.length < _maxRouteNames) {
        st = _routeStats[name] = <int>[0, 0];
      }
      if (st != null) {
        st[0]++;
        if (ms > st[1]) st[1] = ms;
      }
      if (ms >= slowRoutePushMs) {
        _emit(<String, Object?>{'k': 'route_push', 'name': name, 'ms': ms});
      }
    });
    SchedulerBinding.instance.ensureVisualUpdate();
  }

  /// Registers the global pointer route behind `tap_slow`. Called by [start];
  /// safe to call twice.
  @visibleForTesting
  static void startInputProbe() {
    if (!enabled || _inputProbe) return;
    try {
      GestureBinding.instance.pointerRouter.addGlobalRoute(_onPointer);
      _inputProbe = true;
    } catch (_) {}
  }

  @visibleForTesting
  static void stopInputProbe() {
    if (!_inputProbe) return;
    try {
      GestureBinding.instance.pointerRouter.removeGlobalRoute(_onPointer);
    } catch (_) {}
    _inputProbe = false;
    _tapPointer = -1;
    _tapValid = false;
    _tapFramePending = false;
  }

  static void _onPointer(PointerEvent e) {
    if (e is PointerMoveEvent) {
      if (_tapValid && e.pointer == _tapPointer) {
        final dx = e.position.dx - _tapX, dy = e.position.dy - _tapY;
        if (dx * dx + dy * dy > _tapMaxMovePx * _tapMaxMovePx) {
          _tapValid = false;
        }
      }
    } else if (e is PointerDownEvent) {
      final now = clockUs();
      if (_tapPointer != -1 && e.pointer != _tapPointer) {
        _tapValid = false; // a second finger: not a tap
        return;
      }
      _tapPointer = e.pointer;
      _tapValid = true;
      _tapDownHandledUs = now;
      // The event's own time stamp also counts the wait in the queue while the
      // UI isolate was busy; it is only trusted when on the same clock as
      // Timeline.now (never in the future, at most 10 s old).
      final stamp = e.timeStamp.inMicroseconds;
      _tapStartUs = (stamp > 0 && stamp <= now && now - stamp < 10000000)
          ? stamp
          : now;
      _tapX = e.position.dx;
      _tapY = e.position.dy;
    } else if (e is PointerUpEvent) {
      if (e.pointer != _tapPointer) return;
      final ok =
          _tapValid && (clockUs() - _tapDownHandledUs) <= _tapMaxHoldMs * 1000;
      _tapPointer = -1;
      _tapValid = false;
      if (!ok || _tapFramePending) return;
      _tapFramePending = true;
      _tapPendingStartUs = _tapStartUs;
      SchedulerBinding.instance.addPostFrameCallback(_afterTapFrame);
      SchedulerBinding.instance.ensureVisualUpdate();
    } else if (e is PointerCancelEvent) {
      if (e.pointer == _tapPointer) {
        _tapPointer = -1;
        _tapValid = false;
      }
    }
  }

  static void _afterTapFrame(Duration _) {
    _tapFramePending = false;
    final ms = (clockUs() - _tapPendingStartUs) ~/ 1000;
    if (ms >= slowTapMs) {
      _emit(<String, Object?>{
        'k': 'tap_slow',
        'ms': ms,
        'route': _routeName(_topRoute),
      });
    }
  }

  // ── wrappers for the typed FFI function fields ─────────────────────────
  static R Function() w0<R>(String name, R Function() f) {
    final id = _register(name);
    if (!enabled) return f;
    return () {
      final t = _enter(id);
      try {
        return f();
      } finally {
        _leave(id, t);
      }
    };
  }

  static R Function(A) w1<A, R>(String name, R Function(A) f) {
    final id = _register(name);
    if (!enabled) return f;
    return (A a0) {
      final t = _enter(id);
      try {
        return f(a0);
      } finally {
        _leave(id, t);
      }
    };
  }

  static R Function(A, B) w2<A, B, R>(String name, R Function(A, B) f) {
    final id = _register(name);
    if (!enabled) return f;
    return (A a0, B a1) {
      final t = _enter(id);
      try {
        return f(a0, a1);
      } finally {
        _leave(id, t);
      }
    };
  }

  static R Function(A, B, C) w3<A, B, C, R>(
    String name,
    R Function(A, B, C) f,
  ) {
    final id = _register(name);
    if (!enabled) return f;
    return (A a0, B a1, C a2) {
      final t = _enter(id);
      try {
        return f(a0, a1, a2);
      } finally {
        _leave(id, t);
      }
    };
  }

  static R Function(A, B, C, D) w4<A, B, C, D, R>(
    String name,
    R Function(A, B, C, D) f,
  ) {
    final id = _register(name);
    if (!enabled) return f;
    return (A a0, B a1, C a2, D a3) {
      final t = _enter(id);
      try {
        return f(a0, a1, a2, a3);
      } finally {
        _leave(id, t);
      }
    };
  }

  static R Function(A, B, C, D, E) w5<A, B, C, D, E, R>(
    String name,
    R Function(A, B, C, D, E) f,
  ) {
    final id = _register(name);
    if (!enabled) return f;
    return (A a0, B a1, C a2, D a3, E a4) {
      final t = _enter(id);
      try {
        return f(a0, a1, a2, a3, a4);
      } finally {
        _leave(id, t);
      }
    };
  }

  static R Function(A, B, C, D, E, F) w6<A, B, C, D, E, F, R>(
    String name,
    R Function(A, B, C, D, E, F) f,
  ) {
    final id = _register(name);
    if (!enabled) return f;
    return (A a0, B a1, C a2, D a3, E a4, F a5) {
      final t = _enter(id);
      try {
        return f(a0, a1, a2, a3, a4, a5);
      } finally {
        _leave(id, t);
      }
    };
  }

  static R Function(A, B, C, D, E, F, G) w7<A, B, C, D, E, F, G, R>(
    String name,
    R Function(A, B, C, D, E, F, G) f,
  ) {
    final id = _register(name);
    if (!enabled) return f;
    return (A a0, B a1, C a2, D a3, E a4, F a5, G a6) {
      final t = _enter(id);
      try {
        return f(a0, a1, a2, a3, a4, a5, a6);
      } finally {
        _leave(id, t);
      }
    };
  }

  static R Function(A, B, C, D, E, F, G, H) w8<A, B, C, D, E, F, G, H, R>(
    String name,
    R Function(A, B, C, D, E, F, G, H) f,
  ) {
    final id = _register(name);
    if (!enabled) return f;
    return (A a0, B a1, C a2, D a3, E a4, F a5, G a6, H a7) {
      final t = _enter(id);
      try {
        return f(a0, a1, a2, a3, a4, a5, a6, a7);
      } finally {
        _leave(id, t);
      }
    };
  }

  static R Function(A, B, C, D, E, F, G, H, I) w9<A, B, C, D, E, F, G, H, I, R>(
    String name,
    R Function(A, B, C, D, E, F, G, H, I) f,
  ) {
    final id = _register(name);
    if (!enabled) return f;
    return (A a0, B a1, C a2, D a3, E a4, F a5, G a6, H a7, I a8) {
      final t = _enter(id);
      try {
        return f(a0, a1, a2, a3, a4, a5, a6, a7, a8);
      } finally {
        _leave(id, t);
      }
    };
  }

  static R Function(A, B, C, D, E, F, G, H, I, J) w10<
    A,
    B,
    C,
    D,
    E,
    F,
    G,
    H,
    I,
    J,
    R
  >(String name, R Function(A, B, C, D, E, F, G, H, I, J) f) {
    final id = _register(name);
    if (!enabled) return f;
    return (A a0, B a1, C a2, D a3, E a4, F a5, G a6, H a7, I a8, J a9) {
      final t = _enter(id);
      try {
        return f(a0, a1, a2, a3, a4, a5, a6, a7, a8, a9);
      } finally {
        _leave(id, t);
      }
    };
  }

  static R Function(A, B, C, D, E, F, G, H, I, J, K) w11<
    A,
    B,
    C,
    D,
    E,
    F,
    G,
    H,
    I,
    J,
    K,
    R
  >(String name, R Function(A, B, C, D, E, F, G, H, I, J, K) f) {
    final id = _register(name);
    if (!enabled) return f;
    return (A a0, B a1, C a2, D a3, E a4, F a5, G a6, H a7, I a8, J a9, K a10) {
      final t = _enter(id);
      try {
        return f(a0, a1, a2, a3, a4, a5, a6, a7, a8, a9, a10);
      } finally {
        _leave(id, t);
      }
    };
  }

  static R Function(A, B, C, D, E, F, G, H, I, J, K, L) w12<
    A,
    B,
    C,
    D,
    E,
    F,
    G,
    H,
    I,
    J,
    K,
    L,
    R
  >(String name, R Function(A, B, C, D, E, F, G, H, I, J, K, L) f) {
    final id = _register(name);
    if (!enabled) return f;
    return (
      A a0,
      B a1,
      C a2,
      D a3,
      E a4,
      F a5,
      G a6,
      H a7,
      I a8,
      J a9,
      K a10,
      L a11,
    ) {
      final t = _enter(id);
      try {
        return f(a0, a1, a2, a3, a4, a5, a6, a7, a8, a9, a10, a11);
      } finally {
        _leave(id, t);
      }
    };
  }

  static R Function(A, B, C, D, E, F, G, H, I, J, K, L, M) w13<
    A,
    B,
    C,
    D,
    E,
    F,
    G,
    H,
    I,
    J,
    K,
    L,
    M,
    R
  >(String name, R Function(A, B, C, D, E, F, G, H, I, J, K, L, M) f) {
    final id = _register(name);
    if (!enabled) return f;
    return (
      A a0,
      B a1,
      C a2,
      D a3,
      E a4,
      F a5,
      G a6,
      H a7,
      I a8,
      J a9,
      K a10,
      L a11,
      M a12,
    ) {
      final t = _enter(id);
      try {
        return f(a0, a1, a2, a3, a4, a5, a6, a7, a8, a9, a10, a11, a12);
      } finally {
        _leave(id, t);
      }
    };
  }

  /// Starts the file log, the heartbeat, the frame listener and the watchdog.
  /// [dir] is where `perf-trace.jsonl` and `perf-trace-watchdog.jsonl` go. Safe to call twice.
  static Future<void> start(String dir) async {
    if (!enabled || _path != null) return;
    final path = '$dir/perf-trace.jsonl';
    _path = path;
    _watchdogPath = '$dir/perf-trace-watchdog.jsonl';
    if (measureProcessorWait) {
      try {
        _ownSchedstat = _schedstat?.openSync();
      } on Object {
        // No such counter here: the calls go on without it.
      }
    }
    try {
      for (final p in <String>[path, _watchdogPath!]) {
        final f = File(p);
        if (f.existsSync() && f.lengthSync() > _rotateBytes) {
          f.renameSync('$p.1');
        }
      }
      // One writer per file: Dart's append mode only seeks to the end once at
      // open (no O_APPEND), so the UI isolate's sink and the watchdog isolate
      // appending to the same file overwrote each other's lines.
      final sink = File(path).openWrite(mode: FileMode.writeOnlyAppend);
      sink.done.catchError((Object _) {
        _sink = null;
        return null;
      });
      _sink = sink;
    } catch (_) {}
    _emit(<String, Object?>{
      'k': 'start',
      'pid': pid,
      'os': Platform.operatingSystem,
      'ffiNames': _names.length - 1,
    });
    _lastBeat = Timeline.now;
    _slot[2] = _lastBeat;
    _beat = Timer.periodic(Duration(microseconds: _beatMicros), _onBeat);
    try {
      SchedulerBinding.instance.addTimingsCallback(_onFrames);
    } catch (_) {}
    startInputProbe();
    await _spawnWatchdog();
  }

  static Future<void> _spawnWatchdog() async {
    try {
      final rp = ReceivePort();
      final ready = Completer<SendPort>();
      rp.listen((Object? m) {
        if (m is SendPort && !ready.isCompleted) ready.complete(m);
      });
      await Isolate.spawn(_watchdogMain, <Object?>[
        rp.sendPort,
        _slot.address,
        _watchdogPath,
      ], debugName: 'perf-watchdog');
      final sp = await ready.future.timeout(const Duration(seconds: 3));
      for (var i = 1; i < _names.length; i++) {
        sp.send(<Object>[i, _names[i]]);
      }
      _watchdog = sp;
    } catch (e) {
      _emit(<String, Object?>{'k': 'watchdog_failed', 'error': '$e'});
    }
  }

  static void _onBeat(Timer _) {
    final n = Timeline.now;
    final prev = _lastBeat;
    _lastBeat = n;
    _slot[2] = n;
    if (prev != 0) {
      final ms = lateBeatMs(
        n - prev,
        bound: _stallBound,
        beat: _beatMicros,
        slowCall: _slowSinceBeat,
      );
      if (ms != null) _emit(<String, Object?>{'k': 'loop_late', 'ms': ms});
    }
    _slowSinceBeat = false;
    if (++_beats % (10 * 1000 * 1000 ~/ _beatMicros) == 0) _frameSummary();
  }

  static void _onFrames(List<FrameTiming> timings) {
    for (final t in timings) {
      final b = t.buildDuration.inMicroseconds;
      final r = t.rasterDuration.inMicroseconds;
      final tot = t.totalSpan.inMicroseconds;
      _frames++;
      _framesAll++;
      if (b > 16000 || r > 16000) {
        _f16++;
        _f16All++;
      }
      if (tot > 100000) {
        _f100++;
        _f100All++;
        _emit(<String, Object?>{
          'k': 'frame_slow',
          'totalMs': tot ~/ 1000,
          'buildMs': b ~/ 1000,
          'rasterMs': r ~/ 1000,
          // What is neither build nor raster: the vsync signal reaching the
          // UI thread late, and the built frame waiting for the raster thread.
          'waitMs': t.vsyncOverhead.inMicroseconds ~/ 1000,
          'queueMs':
              (t.timestampInMicroseconds(FramePhase.rasterStart) -
                  t.timestampInMicroseconds(FramePhase.buildFinish)) ~/
              1000,
          // Monotonic clock: the engine reports frames in batches, so the
          // line's own time is not the frame's.
          'startUs': t.timestampInMicroseconds(FramePhase.vsyncStart),
        });
      }
      if (tot > 1000000) {
        _f1000++;
        _f1000All++;
      }
      if (tot > _worstTotal) _worstTotal = tot;
      if (b > _worstBuild) _worstBuild = b;
      if (r > _worstRaster) _worstRaster = r;
    }
  }

  static void _frameSummary() {
    if (_f16 > 0 || _f100 > 0) {
      _emit(<String, Object?>{
        'k': 'frames',
        'n': _frames,
        'over16': _f16,
        'over100': _f100,
        'over1000': _f1000,
        'worstTotalMs': _worstTotal ~/ 1000,
        'worstBuildMs': _worstBuild ~/ 1000,
        'worstRasterMs': _worstRaster ~/ 1000,
      });
    }
    _frames = _f16 = _f100 = _f1000 = 0;
    _worstTotal = _worstBuild = _worstRaster = 0;
  }

  static void _emit(Map<String, Object?> e) {
    final line = jsonEncode(<String, Object?>{
      't': DateTime.now().toIso8601String(),
      'src': 'ui',
      ...e,
    });
    _ring[_ringPos % _ringSize] = line;
    _ringPos++;
    final s = _sink;
    if (s != null) {
      try {
        s.writeln(line);
      } catch (_) {}
    }
  }

  /// State for the inspect server's /trace: totals per FFI call name (the
  /// longest total first), the call in progress, frame counters and the last
  /// events. Runs on the UI isolate, so it cannot answer during a freeze:
  /// read `perf-trace.jsonl` from disk then.
  static Map<String, Object?> snapshot() {
    final rows = <Map<String, Object?>>[];
    for (var i = 1; i < _names.length; i++) {
      if (_count[i] == 0) continue;
      rows.add(<String, Object?>{
        'call': _names[i],
        'count': _count[i],
        'totalMs': _total[i] / 1000,
        'maxMs': _max[i] / 1000,
      });
    }
    rows.sort(
      (a, b) => (b['totalMs']! as double).compareTo(a['totalMs']! as double),
    );
    final recent = <Object?>[];
    final n = math.min(_ringPos, _ringSize);
    for (var k = _ringPos - n; k < _ringPos; k++) {
      final line = _ring[k % _ringSize];
      if (line != null) recent.add(jsonDecode(line));
    }
    final s = _slot[1];
    return <String, Object?>{
      'enabled': enabled,
      'log': keptOutput,
      'file': _path,
      'watchdogFile': _watchdogPath,
      'watchdog': _watchdog != null,
      'inFfi': s == 0
          ? null
          : <String, Object?>{
              'call': _nameOf(_slot[0]),
              'ms': (Timeline.now - s) ~/ 1000,
            },
      'inBackground': <Object?>[
        for (final p in _pending.values)
          <String, Object?>{
            'call': p.name,
            'ms': (Timeline.now - p.start) ~/ 1000,
          },
      ],
      'frames': <String, Object?>{
        'n': _framesAll,
        'over16': _f16All,
        'over100': _f100All,
        'over1000': _f1000All,
      },
      'ffi': rows.take(30).toList(),
      'routes': <Object?>[
        for (final e in _routeStats.entries)
          <String, Object?>{
            'name': e.key,
            'count': e.value[0],
            'maxMs': e.value[1],
          },
      ],
      'recent': recent,
    };
  }

  @visibleForTesting
  static List<String> get recentLines {
    final n = math.min(_ringPos, _ringSize);
    return <String>[
      for (var k = _ringPos - n; k < _ringPos; k++) _ring[k % _ringSize]!,
    ];
  }

  @visibleForTesting
  static Map<String, int> statsFor(String name) {
    final id = _ids[name];
    if (id == null) return const <String, int>{};
    return <String, int>{
      'count': _count[id],
      'totalUs': _total[id],
      'maxUs': _max[id],
    };
  }

  @visibleForTesting
  static Future<void> stop() async {
    _ownSchedstat?.closeSync();
    _ownSchedstat = null;
    _beat?.cancel();
    _beat = null;
    try {
      SchedulerBinding.instance.removeTimingsCallback(_onFrames);
    } catch (_) {}
    stopInputProbe();
    _watchdog?.send('stop');
    _watchdog = null;
    final s = _sink;
    _sink = null;
    _path = null;
    _watchdogPath = null;
    try {
      await s?.flush();
      await s?.close();
    } catch (_) {}
  }
}

/// Feeds `route_push` (see [PerfTrace.slowRoutePushMs]) and keeps the top
/// route for `tap_slow`. Does nothing when the trace is off.
class _PerfRouteObserver extends NavigatorObserver {
  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (!PerfTrace.enabled) return;
    PerfTrace._topRoute = route;
    PerfTrace._routePushed(route);
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    if (!PerfTrace.enabled || newRoute == null) return;
    PerfTrace._topRoute = newRoute;
    PerfTrace._routePushed(newRoute);
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (!PerfTrace.enabled) return;
    PerfTrace._topRoute = previousRoute;
  }

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (!PerfTrace.enabled) return;
    if (identical(route, PerfTrace._topRoute))
      PerfTrace._topRoute = previousRoute;
  }
}

/// Isolate body: samples the native slot every 250 ms and writes the
/// "still blocked" lines itself, because the blocked UI isolate cannot.
void _watchdogMain(List<Object?> init) {
  final toMain = init[0]! as SendPort;
  final slot = Pointer<Int64>.fromAddress(init[1]! as int);
  final path = init[2]! as String;
  final names = <int, String>{};
  final rp = ReceivePort();
  Timer? timer;
  rp.listen((Object? m) {
    if (m is List && m.length == 2) {
      names[m[0]! as int] = m[1]! as String;
    } else if (m == 'stop') {
      timer?.cancel();
      rp.close();
    }
  });
  toMain.send(rp.sendPort);

  void write(Map<String, Object?> e) {
    try {
      File(path).writeAsStringSync(
        '${jsonEncode(<String, Object?>{'t': DateTime.now().toIso8601String(), 'src': 'watchdog', ...e})}\n',
        mode: FileMode.writeOnlyAppend,
      );
    } catch (_) {}
  }

  const ladder = <int>[200000, 1000000, 5000000, 15000000, 60000000];
  int nextAfter(int elapsed) {
    for (final l in ladder) {
      if (l > elapsed) return l;
    }
    return elapsed + 60000000;
  }

  var reportedStart = 0;
  var nextAt = ladder.first;
  var lastBeat = 0;
  var beatNextAt = 3000000;

  timer = Timer.periodic(const Duration(milliseconds: 250), (_) {
    final now = Timeline.now;
    final s1 = slot[1];
    final id = slot[0];
    final s2 = slot[1];
    if (s1 != 0 && s1 == s2) {
      if (s1 != reportedStart) {
        reportedStart = s1;
        nextAt = ladder.first;
      }
      final el = now - s1;
      if (el >= nextAt) {
        write(<String, Object?>{
          'k': 'ffi_blocked',
          'call': names[id] ?? '#$id',
          'ms': el ~/ 1000,
        });
        nextAt = nextAfter(el);
      }
      return;
    }
    reportedStart = 0;
    final hb = slot[2];
    if (hb == 0) return;
    if (hb != lastBeat) {
      lastBeat = hb;
      beatNextAt = 3000000;
      return;
    }
    final age = now - hb;
    if (age >= beatNextAt) {
      write(<String, Object?>{
        'k': 'ui_stalled',
        'ms': age ~/ 1000,
        'note': 'no heartbeat outside FFI (or the app is napping while hidden)',
      });
      beatNextAt = age + 10000000;
    }
  });
}
