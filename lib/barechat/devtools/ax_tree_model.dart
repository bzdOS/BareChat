// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_AX_TREE_MODEL
// purpose: REQ-PLAT-065: model of the Flutter desktop engine's accessibility
//   tree (AccessibilityBridge::CommitUpdates + ui::AXTree::Unserialize), fed
//   one committed semantics update batch at a time, reporting every condition
//   under which the engine rejects the batch.
// intent: When the engine rejects an update it logs "Failed to update
//   ui::AXTree" and keeps a tree that no longer matches the framework, so a
//   screen reader sees a handful of nodes. The app has to be able to say which
//   batch the engine rejects, in a release build, without the engine's log.
// context: Engine sources this follows (shell/platform/common):
//   accessibility_bridge.cc CommitUpdates, CreateRemoveReparentedNodesUpdate,
//   GetSubTreeList; third_party/accessibility/ax/ax_tree.cc Unserialize,
//   ComputePendingChanges, ComputePendingChangesToNode, UpdateNode,
//   CreateNewChildVector, ValidatePendingChangesComplete.
//   Two groups of output, both kept per batch:
//   - [AxTreeModel.violations]: the structural rules R1-R4, REACH and LOSS of
//     the framework-side model (what a batch must satisfy to be safe).
//   - [AxTreeModel.engineViolations]: what the replayed engine itself reports,
//     with the engine's own error wording as the detail.
//   Known limits of the replay: the order in which the engine walks its
//   unordered pending map is unspecified (insertion order is used; update 1 is
//   also tried in reverse order and a difference is reported); the engine's
//   final "Changes left pending by the update; destroy subtrees" counter check
//   is not replayed; custom actions and node data other than ids and children
//   are irrelevant to rejection and ignored.
// publicApi:
//   - SpiedNode, SemanticsUpdateViolation, AxEngineViolation
//   - AxTreeModel.apply(List<SpiedNode>) -> void
// END_AX_TREE_MODEL
library;

import 'dart:ui' as ui;

/// One updateNode call.
class SpiedNode {
  SpiedNode(
    this.id,
    this.label,
    this.identifier,
    this.rect,
    this.children, {
    this.role = '',
    this.flags = '',
    this.traversalParent = -1,
  });
  final int traversalParent;
  final String role;
  final String flags;
  final int id;
  final String label;
  final String identifier;
  final ui.Rect rect;
  final List<int> children;
}

class SemanticsUpdateViolation {
  SemanticsUpdateViolation(
    this.updateIndex,
    this.node,
    this.reason, {
    this.rule = 'REACH',
  });
  final String rule;
  final int updateIndex;
  final SpiedNode node;
  final String reason;
  @override
  String toString() =>
      '[$rule] update #$updateIndex node ${node.id} label="${node.label}" '
      'identifier="${node.identifier}" role=${node.role} '
      'traversalParent=${node.traversalParent} rect=${node.rect}: '
      '$reason';
}

/// One rejection the replayed engine reports for a batch. [code] is one of
/// LEFT_PENDING, REPARENT_UNMARKED, DUP_CREATE, NOT_IN_TREE, REPARENTED,
/// DUP_CHILD, MOVED_UNSENT. [detail] is the engine's error text (ids only).
class AxEngineViolation {
  AxEngineViolation(this.updateIndex, this.code, this.detail, this.phase);
  final int updateIndex;
  final String code;
  final String detail;

  /// `remove` (the reparent-removal Unserialize), `apply` (the main one) or
  /// `bridge` (a condition the bridge only asserts on).
  final String phase;
  @override
  String toString() => '[$code] update #$updateIndex ($phase): $detail';
}

class _Err {
  _Err(this.code, this.detail);
  final String code;
  final String detail;
}

class _ENode {
  _ENode(this.id, this.parent);
  final int id;
  int? parent;

  /// AXNode::children() as ids.
  List<int> children = [];

  /// AXNode data().child_ids; empty for a node created implicitly as a child.
  List<int> dataChildren = [];
}

class _ETree {
  final Map<int, _ENode> nodes = {};
  int? root;

  _ETree clone() {
    final t = _ETree()..root = root;
    for (final n in nodes.values) {
      t.nodes[n.id] = _ENode(n.id, n.parent)
        ..children = List.of(n.children)
        ..dataChildren = List.of(n.dataChildren);
    }
    return t;
  }

  void destroySubtree(int id, Set<int> pendingNodes) {
    final n = nodes.remove(id);
    if (n == null) return;
    pendingNodes.remove(id);
    for (final c in List.of(n.children)) {
      destroySubtree(c, pendingNodes);
    }
  }
}

/// PendingStructureChanges of ax_tree.cc, reduced to what decides rejection.
class _Pending {
  _Pending(this.exists, this.last);
  bool exists;
  List<int>? last;
}

class _Unserialize {
  _Unserialize(this.tree);
  final _ETree tree;
  final Map<int, _Pending> pend = {};
  int? pendingRoot;
  bool rootWillBeCreated = false;
  final Set<int> pendingNodes = {};

  _Pending ps(int id) => pend.putIfAbsent(id, () {
    final n = tree.nodes[id];
    return _Pending(n != null, n?.dataChildren);
  });

  bool should(int id) => ps(id).exists;

  bool incCreate(int id) {
    final p = ps(id);
    if (p.exists) return false;
    p.exists = true;
    return true;
  }

  void markSubtree(int id) {
    final p = ps(id);
    if (!p.exists) return;
    final last = p.last ?? const <int>[];
    p.exists = false;
    p.last = null;
    if (pendingRoot == id) pendingRoot = null;
    for (final c in last) {
      markSubtree(c);
    }
  }

  _Err? compute(List<_UpNode> update, int rootId) {
    rootWillBeCreated = !tree.nodes.containsKey(rootId) || !should(rootId);
    for (final nd in update) {
      final isNewRoot = rootWillBeCreated && nd.id == rootId;
      if (!should(nd.id)) {
        if (!isNewRoot) {
          return _Err(
            'NOT_IN_TREE',
            '${nd.id} will not be in the tree and is not the new root',
          );
        }
        incCreate(nd.id);
        final pr = pendingRoot;
        if (pr != null) markSubtree(pr);
        pendingRoot = nd.id;
      }
      final newSet = <int>{};
      for (final c in nd.children) {
        if (!newSet.add(c)) {
          return _Err('DUP_CHILD', 'Node ${nd.id} has duplicate child id $c');
        }
      }
      final p = ps(nd.id);
      if (p.exists && p.last == null) {
        for (final c in newSet) {
          if (!incCreate(c)) {
            return _Err(
              'DUP_CREATE',
              'Node $c is already pending for creation, cannot be a new child',
            );
          }
        }
        p.last = nd.children;
        continue;
      }
      final oldSet = (p.last ?? const <int>[]).toSet();
      final diff = <int>[
        ...oldSet.difference(newSet),
        ...newSet.difference(oldSet),
      ]..sort();
      for (final c in diff) {
        if (newSet.contains(c)) {
          if (should(c)) {
            return _Err(
              'REPARENT_UNMARKED',
              'Node $c is not marked for destruction, would be reparented '
                  'to ${nd.id}',
            );
          }
          if (!incCreate(c)) {
            return _Err(
              'DUP_CREATE',
              'Node $c is already pending for creation, cannot be a new child',
            );
          }
        } else {
          markSubtree(c);
        }
      }
      p.last = nd.children;
    }
    return null;
  }

  _Err? applyNodes(List<_UpNode> update, int rootId) {
    for (final nd in update) {
      final isNewRoot = rootWillBeCreated && nd.id == rootId;
      var node = tree.nodes[nd.id];
      if (node != null) {
        pendingNodes.remove(node.id);
      } else {
        if (!isNewRoot) {
          return _Err(
            'NOT_IN_TREE',
            '${nd.id} is not in the tree and not the new root',
          );
        }
        node = _ENode(nd.id, null);
        tree.nodes[nd.id] = node;
      }
      node.dataChildren = List.of(nd.children);
      final keep = nd.children.toSet();
      for (final c in List.of(node.children)) {
        if (!keep.contains(c)) tree.destroySubtree(c, pendingNodes);
      }
      final fresh = <int>[];
      _Err? err;
      for (final c in nd.children) {
        final child = tree.nodes[c];
        if (child != null) {
          if (child.parent != node.id) {
            err = _Err(
              'REPARENTED',
              'Node $c reparented from ${child.parent ?? 0} to ${node.id}',
            );
            continue;
          }
        } else {
          tree.nodes[c] = _ENode(c, node.id);
          pendingNodes.add(c);
        }
        fresh.add(c);
      }
      node.children = fresh;
      if (isNewRoot) {
        final old = tree.root;
        tree.root = node.id;
        if (old != null && old != node.id) {
          tree.destroySubtree(old, pendingNodes);
        }
      }
      if (err != null) return err;
    }
    if (tree.root == null) return _Err('NOT_IN_TREE', 'Tree has no root.');
    if (pendingNodes.isNotEmpty) {
      return _Err(
        'LEFT_PENDING',
        'Nodes left pending by the update: ${pendingNodes.toList().join(' ')}',
      );
    }
    return null;
  }

  /// AXTree::Unserialize: nothing is touched when the pending-changes pass
  /// fails; a failure after that leaves the tree half updated, like the
  /// engine.
  _Err? run(List<_UpNode> update, int rootId) {
    final e = compute(update, rootId);
    if (e != null) return e;
    return applyNodes(update, rootId);
  }
}

class _UpNode {
  _UpNode(this.id, this.children);
  final int id;
  final List<int> children;
}

/// Model of the engine's tree. Feed it one update at a time with [apply].
///  R1   a child id listed by an updated node that is neither in the update
///       nor in the committed tree.
///  R2   a committed node listed as a child of an updated node other than its
///       old parent, while its old parent is NOT in the update ("stolen").
///  R3   a node that changes parent but whose own data is NOT in the update.
///  R4   a duplicate child id inside one parent, or one child under two
///       parents after the update.
///  REACH every node of the update is reachable from the root afterwards.
///  LOSS  engine behaviour of AccessibilityBridge::CommitUpdates
///       (CreateRemoveReparentedNodesUpdate) + AXTree::DeleteOldChildren: a
///       node C that changes parent is first removed from its old parent,
///       which DESTROYS C and its whole committed subtree; C is then created
///       afresh. Every committed descendant of C that is not itself in the
///       same update but is still listed as a child by a node of the update
///       stays "pending", Unserialize fails and the whole tree stays as the
///       first step left it (the moved subtree is gone). A destroyed
///       descendant that no updated node lists any more is just deleted and
///       is not a violation. One LOSS is flagged per moved C; all destroyed
///       descendants are removed from [nodes] exactly like the engine does.
/// [engineViolations] is the separate replay of the engine itself.
class AxTreeModel {
  final Map<int, SpiedNode> nodes = {};
  final List<SemanticsUpdateViolation> violations = [];

  /// What the replayed engine rejected, per batch (see [AxEngineViolation]).
  final List<AxEngineViolation> engineViolations = [];
  int updates = 0;

  final _ETree _engine = _ETree();
  // The engine's pending map survives a failed first Unserialize.
  final Map<int, _UpNode> _enginePending = {};

  List<SemanticsUpdateViolation> byRule(String rule) =>
      violations.where((v) => v.rule == rule).toList();

  List<AxEngineViolation> byCode(String code) =>
      engineViolations.where((v) => v.code == code).toList();

  // START_AX_TREE_MODEL_ENGINE
  // purpose: Replay AccessibilityBridge::CommitUpdates for one batch.
  // input: idx: int - batch index; update: the batch.
  // output: void.
  // sideEffects: advances the replayed engine tree and pending map; appends
  //   to [engineViolations].
  void _commitEngine(int idx, List<SpiedNode> update) {
    void report(_Err e, String phase) =>
        engineViolations.add(AxEngineViolation(idx, e.code, e.detail, phase));
    for (final n in update) {
      _enginePending[n.id] = _UpNode(n.id, List.of(n.children));
    }
    // CreateRemoveReparentedNodesUpdate
    final removal = <int, List<int>>{};
    for (final p in _enginePending.values) {
      for (final c in p.children) {
        final child = _engine.nodes[c];
        if (child == null) continue;
        final parent = child.parent;
        if (parent == null || parent == p.id) continue;
        if (!_enginePending.containsKey(c)) {
          report(
            _Err(
              'MOVED_UNSENT',
              'Node $c moved from $parent to ${p.id} has no pending update',
            ),
            'bridge',
          );
        }
        final data = removal.putIfAbsent(
          parent,
          () => List.of(_engine.nodes[parent]!.dataChildren),
        );
        data.remove(c);
      }
    }
    if (removal.isNotEmpty) {
      final first = [for (final e in removal.entries) _UpNode(e.key, e.value)];
      final alt = _engine.clone();
      final err = _Unserialize(_engine).run(first, -1);
      if (err != null) {
        report(err, 'remove');
        return; // pending updates are NOT cleared
      }
      final altErr = _Unserialize(alt).run(first.reversed.toList(), -1);
      if (altErr != null) {
        report(
          _Err(altErr.code, '${altErr.detail} (only in another node order)'),
          'remove',
        );
      }
    }
    // GetSubTreeList ordering
    final pending = Map<int, _UpNode>.of(_enginePending);
    final results = <List<_UpNode>>[];
    void sub(_UpNode t, List<_UpNode> out) {
      out.add(t);
      for (final c in t.children) {
        final p = pending.remove(c);
        if (p != null) sub(p, out);
      }
    }

    while (pending.isNotEmpty) {
      final k = pending.keys.first;
      final t = pending.remove(k)!;
      final list = <_UpNode>[];
      sub(t, list);
      results.add(list);
    }
    final ordered = [for (final l in results.reversed) ...l];
    final rootId = (results.isNotEmpty && _engine.root == null)
        ? results.last.first.id
        : -1;
    final err = _Unserialize(_engine).run(ordered, rootId);
    _enginePending.clear();
    if (err != null) report(err, 'apply');
  }
  // END_AX_TREE_MODEL_ENGINE

  void apply(List<SpiedNode> update) {
    final idx = updates++;
    _commitEngine(idx, update);
    final before = Set<int>.of(nodes.keys);
    final inUpdate = {for (final n in update) n.id: n};
    final oldParent = <int, int>{};
    for (final n in nodes.values) {
      for (final c in n.children) {
        oldParent[c] = n.id;
      }
    }
    void flag(String rule, SpiedNode n, String reason) =>
        violations.add(SemanticsUpdateViolation(idx, n, reason, rule: rule));
    final newParentOf = <int, int>{};
    for (final n in update) {
      final seen = <int>{};
      for (final c in n.children) {
        if (!seen.add(c)) {
          flag('R4', n, 'child $c listed twice in one parent');
        }
        if (!inUpdate.containsKey(c) && !nodes.containsKey(c)) {
          flag('R1', n, 'child $c is neither in the update nor in the tree');
        }
        final prevOwner = newParentOf[c];
        if (prevOwner != null && prevOwner != n.id) {
          flag('R4', n, 'child $c listed by parents $prevOwner and ${n.id}');
        }
        newParentOf[c] = n.id;
        final old = oldParent[c];
        if (old != null && old != n.id) {
          final child = inUpdate[c] ?? nodes[c]!;
          if (!inUpdate.containsKey(old)) {
            flag(
              'R2',
              child,
              'node $c taken from parent $old (not in update) by ${n.id}',
            );
          }
          if (!inUpdate.containsKey(c)) {
            flag(
              'R3',
              child,
              'node $c reparented $old -> ${n.id} without its own data',
            );
          }
        }
      }
    }
    // A committed (not updated) parent that still lists a child now claimed by
    // an updated parent is a second parent for it.
    for (final e in newParentOf.entries) {
      for (final o in nodes.values) {
        if (inUpdate.containsKey(o.id)) continue;
        if (o.id != e.value && o.children.contains(e.key)) {
          flag(
            'R4',
            inUpdate[e.key] ?? nodes[e.key] ?? o,
            'child ${e.key} under ${e.value} and still under ${o.id}',
          );
        }
      }
    }
    // LOSS: moved committed nodes lose every committed descendant not re-sent.
    final lost = <int>{};
    for (final e in newParentOf.entries) {
      final c = e.key;
      final old = oldParent[c];
      if (old == null || old == e.value || !nodes.containsKey(c)) continue;
      final gone = <int>{};
      void sub(int id) {
        final n = nodes[id];
        if (n == null) return;
        for (final d in n.children) {
          if (gone.add(d)) sub(d);
        }
      }

      sub(c);
      gone.remove(c);
      gone.removeAll(inUpdate.keys);
      // Only a destroyed node that the update still LISTS as a child stays
      // pending and fails Unserialize; one that no node lists any more is
      // simply deleted (a hidden tooltip, a removed row) and is harmless.
      final listed = <int>{for (final u in update) ...u.children};
      lost.addAll(gone);
      gone.retainAll(listed);
      if (gone.isEmpty) continue;
      flag(
        'LOSS',
        inUpdate[c] ?? nodes[c]!,
        'node $c moved from parent $old to ${e.value}: ${gone.length} '
            'committed descendant(s) not in the update are destroyed '
            '(${(gone.toList()..sort()).take(8).join(',')}'
            '${gone.length > 8 ? ',...' : ''})',
      );
    }
    for (final n in update) {
      nodes[n.id] = n;
    }
    lost.forEach(nodes.remove);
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
        flag(
          'REACH',
          n,
          before.contains(n.id)
              ? 'was in the tree but its parent no longer lists it'
              : 'sent without any parent listing it (orphan)',
        );
      }
    }
    // Forget nodes that left the tree, like AXTree does.
    nodes.removeWhere((id, _) => !reachable.contains(id));
  }
}
