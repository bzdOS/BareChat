// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_DEV_INSPECT_WIDGETS
/// purpose: Where the schema's elements are on screen, read from the widget
///   tree, so that a measurement can drive the app with real pointer and key
///   input and no semantics tree: a user without a screen reader has none, and
///   building it costs frames of its own.
/// intent: Part of the inspect server, so only a BARECHAT_INSPECT build has it.
// END_DEV_INSPECT_WIDGETS
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

Offset? _pointer;
bool _watching = false;

/// purpose: Every element with a schema id that is on top at its own centre.
/// output: `{dpr, height, semantics, pointer: [x, y] | null, nodes:
///   [{identifier, rect: [l, t, r, b], text}]}` in logical pixels, in tree
///   order. `pointer` is where the last pointer event was, for the caller to
///   find the window on its screen.
/// sideEffects: the first call starts watching the pointer.
Map<String, Object?> dumpWidgets() {
  final binding = WidgetsBinding.instance;
  if (!_watching) {
    _watching = true;
    GestureBinding.instance.pointerRouter.addGlobalRoute(
      (e) => _pointer = e.position,
    );
  }
  final view = binding.platformDispatcher.views.first;
  final nodes = <Map<String, Object?>>[];

  void text(Element e, List<String> out) {
    final w = e.widget;
    if (w is RichText) out.add(w.text.toPlainText());
    if (w is EditableText) out.add(w.controller.text);
    e.visitChildren((c) => text(c, out));
  }

  void visit(Element e) {
    final w = e.widget;
    final id = w is Semantics ? w.properties.identifier : null;
    if (id != null && id.isNotEmpty) {
      final box = e.findRenderObject();
      if (box is RenderBox && box.attached && box.hasSize) {
        final rect = MatrixUtils.transformRect(
          box.getTransformTo(null),
          Offset.zero & box.size,
        );
        final hit = HitTestResult();
        binding.hitTestInView(hit, rect.center, view.viewId);
        if (hit.path.any((h) => identical(h.target, box))) {
          final parts = <String>[];
          text(e, parts);
          nodes.add({
            'identifier': id,
            'rect': [rect.left, rect.top, rect.right, rect.bottom],
            'text': parts.join(' '),
          });
        }
      }
    }
    e.debugVisitOnstageChildren(visit);
  }

  binding.rootElement?.visitChildren(visit);
  return {
    'dpr': view.devicePixelRatio,
    'height': view.physicalSize.height / view.devicePixelRatio,
    'semantics': binding.semanticsEnabled,
    'pointer': _pointer == null ? null : [_pointer!.dx, _pointer!.dy],
    'nodes': nodes,
  };
}
