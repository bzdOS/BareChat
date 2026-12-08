// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_SEMANTICS_TRACE
// purpose: REQ-PLAT-065: opt-in, redacted trace of every semantics update the
//   framework commits, with the verdict of a replay of the desktop engine's
//   accessibility-tree rules, so a release build says which update the engine
//   rejects.
// intent: On Windows the tree read over MSAA collapses to a handful of nodes
//   after a route change. The engine only logs the rejection; this file turns
//   it into a parseable trace without a debugger.
// context: Enabled ONLY when the environment variable BARECHAT_SEMANTICS_TRACE
//   is a non-empty absolute file path (desktop only, never on web). The file is
//   opened once through an IOSink in append mode and flushed after every
//   batch. Redaction is the contract: no label, value, hint, tooltip,
//   increased/decreased value or other user text is ever written, lengths only.
//   The semantics identifier is an app-defined constant and is written with
//   whitespace replaced by `_` (capped at 64 characters).
//   FILE FORMAT (one record per line, fields split on a single space):
//     SEMTRACE v1 start pid=<pid>
//     U <seq> <ms> n=<node count>
//     N <id> ch=<traversal children,comma-separated or -> ht=<hit-test
//       children or -> fl=<flags> ac=<actions int> r=<l>,<t>,<r>,<b>
//       id=<identifier or -> lb=<label length> tt=<tooltip length>
//     V <seq> <code> <detail to end of line>
//     P <ms> <down|up|cancel> <x>,<y> k=<device kind> b=<buttons int>
//       hit=<identifier or -> (one per pointer down/up/cancel reaching the
//       app, written on its own and flushed without waiting for a semantics
//       update; x,y are global logical, one decimal; hit= is only set on
//       down: the identifier of the innermost semantics node holding the
//       point, never any label or other text; no P lines after the cap)
//   <seq> counts batches from 1 per SEMTRACE header; <ms> is milliseconds
//   since the trace started; r= uses one decimal. A U line is followed by
//   exactly n N lines, then the V lines of that batch (if any).
//   Size cap: once the file passes 16 MiB (counting what it held before), the
//   line `SEMTRACE cap bytes=<n>` is written once, U/N lines stop, and up to
//   1000 further V lines are still written.
//   <code> is one of LEFT_PENDING, REPARENT_UNMARKED, DUP_CREATE, NOT_IN_TREE,
//   REPARENTED, DUP_CHILD, MOVED_UNSENT (engine replay, see ax_tree_model.dart)
//   or LOSS, R1, R2, R3, R4, REACH (framework-side rules).
//   fl= is `-` or the `+`-joined tokens, in this order, of the flags that are
//   set: tristates ck (checked: ck1 true, ck0 false, ckm mixed), sl selected,
//   en enabled, tg toggled, ex expanded, rq required, fo focused (each sl1 or
//   sl0, only when not none), then booleans btn button, txt textfield, mex
//   mutually-exclusive group, hdr header, obs obscured, scr scopesRoute, nam
//   namesRoute, hid hidden, img image, live liveRegion, imp implicit
//   scrolling, mul multiline, ro readonly, lnk link, sld slider, key keyboard
//   key, afb accessibility-focus blocked.
// publicApi:
//   - SemanticsTrace.enabled / SemanticsTrace.wrap
//   - SemanticsTraceMixin, SemanticsTraceBinding
//   - SemanticsTrace.installBindingIfEnabled()
// END_SEMANTICS_TRACE
library;

import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/widgets.dart';

import 'ax_tree_model.dart';

/// Switches and the writer of the semantics trace.
class SemanticsTrace {
  SemanticsTrace._();

  /// Test-only trace file path; wins over the environment.
  @visibleForTesting
  static String? pathOverride;

  /// Test-only in-memory sink: when set, the trace writes there instead of a
  /// file (a widget test cannot do real file IO across fake-async pumps).
  @visibleForTesting
  static StringSink? sinkOverride;

  /// Test-only replacement of the process environment.
  @visibleForTesting
  static Map<String, String>? environmentOverride;

  /// Size after which U/N lines stop (a `SEMTRACE cap bytes=<n>` line is
  /// written once); at most [capViolationLines] more V lines follow.
  @visibleForTesting
  static int capBytes = 16 * 1024 * 1024;

  /// V lines still written after the cap.
  @visibleForTesting
  static int capViolationLines = 1000;

  static const String envName = 'BARECHAT_SEMANTICS_TRACE';

  // START_SEMANTICS_TRACE_PATH
  /// purpose: The trace file path, or null when the trace is off.
  /// input: none (reads the override or BARECHAT_SEMANTICS_TRACE).
  /// output: String? - a non-empty absolute path, else null.
  /// sideEffects: none.
  static String? get path {
    if (sinkOverride != null) return '<sink>';
    final o = pathOverride;
    if (o != null) return o.isEmpty ? null : o;
    if (kIsWeb) return null;
    try {
      final v = (environmentOverride ?? Platform.environment)[envName];
      if (v == null || v.isEmpty) return null;
      return File(v).isAbsolute ? v : null;
    } catch (_) {
      return null;
    }
  }
  // END_SEMANTICS_TRACE_PATH

  static bool get enabled => path != null;

  static _Session? _session;

  /// Constructs [SemanticsTraceBinding] when the trace is on and no binding
  /// exists yet. Returns whether it did; with the trace off nothing happens.
  static bool installBindingIfEnabled() {
    if (!enabled) return false;
    try {
      WidgetsBinding.instance;
      return false;
    } catch (_) {}
    SemanticsTraceBinding();
    return true;
  }

  // START_SEMANTICS_TRACE_WRAP
  /// purpose: Wrap a builder so its batches are traced.
  /// input: inner: the builder the binding made.
  /// output: [inner] itself when the trace is off, else a recording builder.
  /// sideEffects: opens the trace file on first use.
  static ui.SemanticsUpdateBuilder wrap(ui.SemanticsUpdateBuilder inner) {
    final p = path;
    if (p == null) return inner;
    final s = _session ??= sinkOverride != null
        ? _Session.memory(sinkOverride!)
        : _Session.open(p);
    if (s == null) return inner;
    return _TraceBuilder(inner, s);
  }
  // END_SEMANTICS_TRACE_WRAP

  /// Waits until everything written so far reached the file.
  @visibleForTesting
  static Future<void> flushForTesting() async => _session?.flush();

  /// Closes the file and forgets the session (next batch starts a new one).
  @visibleForTesting
  static Future<void> resetForTesting() async {
    final s = _session;
    _session = null;
    await s?.close();
  }
}

class _Session {
  _Session._(this._sink, this._ms, this._bytes, [this._out]);

  /// Writes straight to [out]; used by tests only.
  factory _Session.memory(StringSink out) {
    final s = _Session._(null, Stopwatch()..start(), 0, out);
    s._write('SEMTRACE v1 start pid=$pid\n');
    s._pump();
    s._addRoute();
    return s;
  }

  final IOSink? _sink;
  final StringSink? _out;
  final Stopwatch _ms;
  final AxTreeModel _model = AxTreeModel();
  int _seq = 0;
  bool _dead = false;
  int _bytes;
  bool _capped = false;
  int _vAfterCap = 0;

  // An IOSink cannot be written to while a flush is in flight, so text that
  // arrives meanwhile waits here and goes out in the next flush.
  final StringBuffer _queued = StringBuffer();
  Future<void>? _inflight;

  void _write(String t) {
    _bytes += t.length;
    _queued.write(t);
  }

  void _pump() {
    if (_dead || _inflight != null || _queued.isEmpty) return;
    final out = _out;
    if (out != null) {
      out.write(_queued.toString());
      _queued.clear();
      return;
    }
    final sink = _sink!;
    final text = _queued.toString();
    _queued.clear();
    // Root zone: the flush must not depend on the caller's zone (a test's fake
    // async zone would never run its completion).
    Zone.root.run(() {
      try {
        sink.write(text);
        _inflight = sink
            .flush()
            .then<void>(
              (_) {},
              onError: (Object _) {
                _dead = true;
              },
            )
            .whenComplete(() {
              _inflight = null;
              // Not inline: the sink is still marked bound for the rest of
              // this turn and a write now would throw.
              Timer.run(_pump);
            });
      } catch (_) {
        _dead = true;
      }
    });
  }

  static _Session? open(String path) {
    try {
      final file = File(path);
      final had = file.existsSync() ? file.lengthSync() : 0;
      final sink = file.openWrite(mode: FileMode.append);
      final s = _Session._(sink, Stopwatch()..start(), had);
      sink.done.catchError((Object _) {
        s._dead = true;
      });
      s._write('SEMTRACE v1 start pid=$pid\n');
      s._pump();
      s._addRoute();
      return s;
    } catch (_) {
      return null;
    }
  }

  Future<void> flush() async {
    _pump();
    // Polling, not `await _inflight`: that future belongs to the root zone.
    for (var i = 0; i < 400; i++) {
      if (_dead || (_inflight == null && _queued.isEmpty)) return;
      await Future<void>.delayed(const Duration(milliseconds: 5));
      _pump();
    }
  }

  bool _routed = false;

  void _addRoute() {
    try {
      GestureBinding.instance.pointerRouter.addGlobalRoute(_onPointer);
      _routed = true;
    } catch (_) {}
  }

  void _onPointer(PointerEvent e) {
    if (_dead || _capped) return;
    final String kind;
    if (e is PointerDownEvent) {
      kind = 'down';
    } else if (e is PointerUpEvent) {
      kind = 'up';
    } else if (e is PointerCancelEvent) {
      kind = 'cancel';
    } else {
      return;
    }
    try {
      var hit = '-';
      if (kind == 'down') hit = _hitIdentifier(e.position);
      String f(double d) => d.toStringAsFixed(1);
      _write(
        'P ${_ms.elapsedMilliseconds} $kind '
        '${f(e.position.dx)},${f(e.position.dy)} k=${e.kind.name} '
        'b=${e.buttons} hit=$hit\n',
      );
      if (_bytes > SemanticsTrace.capBytes) {
        _capped = true;
        _write('SEMTRACE cap bytes=$_bytes\n');
      }
      _pump();
    } catch (_) {}
  }

  /// Identifier of the innermost node with one that holds [p] (logical,
  /// global); '-' when none.
  static String _hitIdentifier(Offset p) {
    try {
      final view = RendererBinding.instance.renderViews.first;
      final root = view.owner?.semanticsOwner?.rootSemanticsNode;
      if (root == null) return '-';
      String walk(SemanticsNode node, Offset local, bool isRoot) {
        if (!isRoot && !node.rect.contains(local)) return '';
        final kids = <SemanticsNode>[];
        node.visitChildren((c) {
          kids.add(c);
          return true;
        });
        for (final c in kids.reversed) {
          final m = c.transform;
          Offset q = local;
          if (m != null) {
            final inv = Matrix4.tryInvert(m);
            if (inv == null) continue;
            q = MatrixUtils.transformPoint(inv, local);
          }
          final r = walk(c, q, false);
          if (r.isNotEmpty) return r;
        }
        return node.identifier;
      }

      // The root is in device pixels; its first child carries the scale.
      final id = walk(root, p * view.flutterView.devicePixelRatio, true);
      return _identifier(id);
    } catch (_) {
      return '-';
    }
  }

  Future<void> close() async {
    if (_routed) {
      _routed = false;
      try {
        GestureBinding.instance.pointerRouter.removeGlobalRoute(_onPointer);
      } catch (_) {}
    }
    await flush();
    try {
      await _sink?.close();
    } catch (_) {}
  }

  void batch(List<_TraceNode> nodes) {
    if (_dead) return;
    try {
      final seq = ++_seq;
      final model = _model;
      final v0 = model.violations.length;
      final e0 = model.engineViolations.length;
      model.apply([for (final n in nodes) n.model]);
      final b = StringBuffer();
      if (!_capped) {
        b.write('U $seq ${_ms.elapsedMilliseconds} n=${nodes.length}\n');
        for (final n in nodes) {
          b.write('${n.line}\n');
        }
      }
      void v(String code, String detail) {
        if (_capped) {
          if (_vAfterCap >= SemanticsTrace.capViolationLines) return;
          _vAfterCap++;
        }
        b.write('V $seq $code ${_oneLine(detail)}\n');
      }

      for (final e in model.engineViolations.skip(e0)) {
        v(e.code, e.detail);
      }
      for (final e in model.violations.skip(v0)) {
        v(e.rule, e.reason);
      }
      _write(b.toString());
      if (!_capped && _bytes > SemanticsTrace.capBytes) {
        _capped = true;
        _write('SEMTRACE cap bytes=$_bytes\n');
      }
      model.violations.clear();
      model.engineViolations.clear();
      _pump();
    } catch (e, st) {
      debugPrint('SEMTRACE disabled after error: $e\n$st');
      _dead = true;
    }
  }
}

String _oneLine(String s) => s.replaceAll(RegExp(r'[\r\n]+'), ' ');

String _ids(Int32List l) => l.isEmpty ? '-' : l.join(',');

String _identifier(String s) {
  if (s.isEmpty) return '-';
  final t = s.replaceAll(RegExp(r'\s'), '_');
  return t.length > 64 ? t.substring(0, 64) : t;
}

String _tri(String name, ui.Tristate v) =>
    v == ui.Tristate.none ? '' : '$name${v == ui.Tristate.isTrue ? 1 : 0}';

/// Documented compact flag string, see the file header.
@visibleForTesting
String semanticsFlagsToken(ui.SemanticsFlags f) {
  final parts = <String>[
    switch (f.isChecked) {
      ui.CheckedState.none => '',
      ui.CheckedState.isTrue => 'ck1',
      ui.CheckedState.isFalse => 'ck0',
      ui.CheckedState.mixed => 'ckm',
    },
    _tri('sl', f.isSelected),
    _tri('en', f.isEnabled),
    _tri('tg', f.isToggled),
    _tri('ex', f.isExpanded),
    _tri('rq', f.isRequired),
    _tri('fo', f.isFocused),
    if (f.isButton) 'btn',
    if (f.isTextField) 'txt',
    if (f.isInMutuallyExclusiveGroup) 'mex',
    if (f.isHeader) 'hdr',
    if (f.isObscured) 'obs',
    if (f.scopesRoute) 'scr',
    if (f.namesRoute) 'nam',
    if (f.isHidden) 'hid',
    if (f.isImage) 'img',
    if (f.isLiveRegion) 'live',
    if (f.hasImplicitScrolling) 'imp',
    if (f.isMultiline) 'mul',
    if (f.isReadOnly) 'ro',
    if (f.isLink) 'lnk',
    if (f.isSlider) 'sld',
    if (f.isKeyboardKey) 'key',
    if (f.isAccessibilityFocusBlocked) 'afb',
  ].where((e) => e.isNotEmpty).toList();
  return parts.isEmpty ? '-' : parts.join('+');
}

class _TraceNode {
  _TraceNode(this.line, this.model);
  final String line;

  /// Ids and children only: the label is deliberately empty here.
  final SpiedNode model;
}

class _TraceBuilder implements ui.SemanticsUpdateBuilder {
  _TraceBuilder(this._inner, this._session);
  final ui.SemanticsUpdateBuilder _inner;
  final _Session _session;
  final List<_TraceNode> _batch = [];

  @override
  void updateNode({
    required int id,
    required ui.SemanticsFlags flags,
    required int actions,
    required int maxValueLength,
    required int currentValueLength,
    required int textSelectionBase,
    required int textSelectionExtent,
    required int platformViewId,
    required int scrollChildren,
    required int scrollIndex,
    required int traversalParent,
    required double scrollPosition,
    required double scrollExtentMax,
    required double scrollExtentMin,
    required ui.Rect rect,
    required String identifier,
    required String label,
    required List<ui.StringAttribute> labelAttributes,
    required String value,
    required List<ui.StringAttribute> valueAttributes,
    required String increasedValue,
    required List<ui.StringAttribute> increasedValueAttributes,
    required String decreasedValue,
    required List<ui.StringAttribute> decreasedValueAttributes,
    required String hint,
    required List<ui.StringAttribute> hintAttributes,
    required String tooltip,
    required ui.TextDirection? textDirection,
    required Float64List transform,
    required Float64List hitTestTransform,
    required Int32List childrenInTraversalOrder,
    required Int32List childrenInHitTestOrder,
    required Int32List additionalActions,
    int headingLevel = 0,
    String linkUrl = '',
    ui.SemanticsRole role = ui.SemanticsRole.none,
    required List<String>? controlsNodes,
    ui.SemanticsValidationResult validationResult =
        ui.SemanticsValidationResult.none,
    ui.SemanticsHitTestBehavior hitTestBehavior =
        ui.SemanticsHitTestBehavior.defer,
    required ui.SemanticsInputType inputType,
    required ui.Locale? locale,
    required String minValue,
    required String maxValue,
  }) {
    // Only ids, numbers and the two lengths leave this method; label, value,
    // hint, tooltip and the rest are never copied anywhere.
    String f(double d) => d.toStringAsFixed(1);
    final line =
        'N $id ch=${_ids(childrenInTraversalOrder)} '
        'ht=${_ids(childrenInHitTestOrder)} '
        'fl=${semanticsFlagsToken(flags)} ac=$actions '
        'r=${f(rect.left)},${f(rect.top)},${f(rect.right)},${f(rect.bottom)} '
        'id=${_identifier(identifier)} lb=${label.length} tt=${tooltip.length}';
    _batch.add(
      _TraceNode(
        line,
        SpiedNode(
          id,
          '',
          '',
          rect,
          childrenInTraversalOrder.toList(),
          traversalParent: traversalParent,
        ),
      ),
    );
    _inner.updateNode(
      id: id,
      flags: flags,
      actions: actions,
      maxValueLength: maxValueLength,
      currentValueLength: currentValueLength,
      textSelectionBase: textSelectionBase,
      textSelectionExtent: textSelectionExtent,
      platformViewId: platformViewId,
      scrollChildren: scrollChildren,
      scrollIndex: scrollIndex,
      traversalParent: traversalParent,
      scrollPosition: scrollPosition,
      scrollExtentMax: scrollExtentMax,
      scrollExtentMin: scrollExtentMin,
      rect: rect,
      identifier: identifier,
      label: label,
      labelAttributes: labelAttributes,
      value: value,
      valueAttributes: valueAttributes,
      increasedValue: increasedValue,
      increasedValueAttributes: increasedValueAttributes,
      decreasedValue: decreasedValue,
      decreasedValueAttributes: decreasedValueAttributes,
      hint: hint,
      hintAttributes: hintAttributes,
      tooltip: tooltip,
      textDirection: textDirection,
      transform: transform,
      hitTestTransform: hitTestTransform,
      childrenInTraversalOrder: childrenInTraversalOrder,
      childrenInHitTestOrder: childrenInHitTestOrder,
      additionalActions: additionalActions,
      headingLevel: headingLevel,
      linkUrl: linkUrl,
      role: role,
      controlsNodes: controlsNodes,
      validationResult: validationResult,
      hitTestBehavior: hitTestBehavior,
      inputType: inputType,
      locale: locale,
      minValue: minValue,
      maxValue: maxValue,
    );
  }

  @override
  void updateCustomAction({
    required int id,
    String? label,
    String? hint,
    int overrideId = -1,
  }) => _inner.updateCustomAction(
    id: id,
    label: label,
    hint: hint,
    overrideId: overrideId,
  );

  @override
  ui.SemanticsUpdate build() {
    _session.batch(_batch);
    return _inner.build();
  }
}

/// Makes any binding that mixes it in trace its semantics updates.
mixin SemanticsTraceMixin on SemanticsBinding {
  @override
  ui.SemanticsUpdateBuilder createSemanticsUpdateBuilder() =>
      SemanticsTrace.wrap(super.createSemanticsUpdateBuilder());
}

/// The app binding when the trace is on (see lib/main.dart).
class SemanticsTraceBinding extends WidgetsFlutterBinding
    with SemanticsTraceMixin {}
