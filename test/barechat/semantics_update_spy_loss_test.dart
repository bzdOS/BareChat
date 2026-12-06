// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Unit test of the LOSS rule of AxTreeModel (support/semantics_update_spy.dart):
// reparenting a node destroys its committed subtree in the engine's AXTree.
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';

import 'support/semantics_update_spy.dart';

SpiedNode n(int id, [List<int> children = const []]) =>
    SpiedNode(id, 'n$id', '', const ui.Rect.fromLTWH(0, 0, 10, 10), children);

AxTreeModel base() => AxTreeModel()
  ..apply([
    n(0, [1, 2]),
    n(1, [3]),
    n(2),
    n(3, [4]),
    n(4),
  ]);

void main() {
  test('moving a node with unsent descendants is a LOSS', () {
    final m = base();
    m.apply([
      n(0, [1]),
      n(1),
      n(2, [3]),
      n(3, [4]),
    ]);
    // 3 moves 1 -> 2 and 4 (its child) is not re-sent.
    final loss = m.byRule('LOSS');
    expect(loss, hasLength(1));
    expect(loss.single.node.id, 3);
    expect(loss.single.reason, contains('1 committed descendant'));
    expect(m.nodes.containsKey(4), isFalse);
  });

  test('moving a node whose unsent descendant is no longer listed is no LOSS',
      () {
    final m = base();
    // 3 moves 1 -> 2 and now has no children: 4 is just deleted.
    m.apply([
      n(1),
      n(2, [3]),
      n(3),
    ]);
    expect(m.byRule('LOSS'), isEmpty);
    expect(m.nodes.containsKey(4), isFalse);
  });

  test('moving a leaf is no LOSS', () {
    final m = base();
    m.apply([
      n(1),
      n(2, [4]),
      n(3),
      n(4),
    ]);
    // 4 moves 3 -> 2 and has no descendants.
    expect(m.byRule('LOSS'), isEmpty);
  });

  test('moving a node whose descendants are all re-sent is no LOSS', () {
    final m = base();
    m.apply([
      n(1),
      n(2, [3]),
      n(3, [4]),
      n(4),
    ]);
    expect(m.byRule('LOSS'), isEmpty);
    expect(m.nodes.containsKey(4), isTrue);
  });

  test('no reparent is no LOSS', () {
    final m = base();
    m.apply([
      n(3, [4]),
    ]);
    m.apply([
      n(2, [5]),
      n(5),
    ]);
    expect(m.byRule('LOSS'), isEmpty);
  });
}
