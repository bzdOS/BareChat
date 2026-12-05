// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Records every semantics update the framework sends to the engine and applies
// it to a model tree with the rule the engine's ui::AXTree enforces
// (third_party/accessibility/ax/ax_tree.cc, ComputePendingChangesToNode):
// every node that is in an update must exist in the tree afterwards, i.e. be
// reachable from the root or be the new root. A violation on a real engine is
// "<id> will not be in the tree and is not the new root"; the bridge then keeps
// the OLD tree and rejects every later update (accessibility_bridge.cc:112).
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';

/// One updateNode call.
class SpiedNode {
  SpiedNode(this.id, this.label, this.identifier, this.rect, this.children);
  final int id;
  final String label;
  final String identifier;
  final ui.Rect rect;
  final List<int> children;
}

class SemanticsUpdateViolation {
  SemanticsUpdateViolation(this.updateIndex, this.node, this.reason);
  final int updateIndex;
  final SpiedNode node;
  final String reason;
  @override
  String toString() =>
      'update #$updateIndex node ${node.id} label="${node.label}" '
      'identifier="${node.identifier}" rect=${node.rect}: $reason';
}

/// Model of the engine's tree. Feed it one update at a time.
class AxTreeModel {
  final Map<int, SpiedNode> nodes = {};
  final List<SemanticsUpdateViolation> violations = [];
  int updates = 0;

  void apply(List<SpiedNode> update) {
    final idx = updates++;
    final before = Set<int>.of(nodes.keys);
    for (final n in update) {
      nodes[n.id] = n;
    }
    final reachable = <int>{};
    void walk(int id) {
      if (!reachable.add(id)) return;
      final n = nodes[id];
      if (n == null) return;
      n.children.forEach(walk);
    }

    if (nodes.containsKey(0)) walk(0);
    for (final n in update) {
      if (n.id == 0) continue;
      if (!reachable.contains(n.id)) {
        violations.add(
          SemanticsUpdateViolation(
            idx,
            n,
            before.contains(n.id)
                ? 'was in the tree but its parent no longer lists it'
                : 'sent without any parent listing it (orphan)',
          ),
        );
      }
    }
    // Forget nodes that left the tree, like AXTree does.
    nodes.removeWhere((id, _) => !reachable.contains(id));
  }
}

class _SpyBuilder implements ui.SemanticsUpdateBuilder {
  _SpyBuilder(this._inner, this._sink);
  final ui.SemanticsUpdateBuilder _inner;
  final void Function(List<SpiedNode>) _sink;
  final List<SpiedNode> _batch = [];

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
    _batch.add(
      SpiedNode(id, label, identifier, rect, childrenInTraversalOrder.toList()),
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
    _sink(List.of(_batch));
    return _inner.build();
  }
}

/// Test binding that spies on every SemanticsUpdateBuilder. It must be the
/// first binding created in the test isolate: call
/// [SpyTestBinding.ensureInitialized] at the top of main().
class SpyTestBinding extends AutomatedTestWidgetsFlutterBinding {
  static SpyTestBinding ensureInitialized() {
    if (_instance == null) SpyTestBinding();
    return _instance!;
  }

  static SpyTestBinding? _instance;

  SpyTestBinding() {
    _instance = this;
  }

  final AxTreeModel model = AxTreeModel();
  final List<List<SpiedNode>> recorded = [];

  @override
  ui.SemanticsUpdateBuilder createSemanticsUpdateBuilder() =>
      _SpyBuilder(super.createSemanticsUpdateBuilder(), (batch) {
        recorded.add(batch);
        model.apply(batch);
      });
}
