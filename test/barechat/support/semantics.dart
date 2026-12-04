// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// Shared access to the semantics tree for widget tests, on the non-deprecated
// Flutter APIs:
//   * `WidgetTester.binding.pipelineOwner` is deprecated; the owner of the
//     semantics tree is the one of the (single) render view's pipeline owner,
//     `binding.renderViews.single.owner!.semanticsOwner`.
//   * `SemanticsData.hasFlag` / `SemanticsNode.hasFlag` are deprecated; the
//     flags are read from `flagsCollection`.
//
// This is a measuring instrument: a wrong answer here would hide a missing
// label or flag in every test that uses it. `hasSemanticsFlag` therefore
// throws for a flag it does not know instead of answering `false`.

import 'dart:ui' show Tristate;

import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';

/// The semantics owner of the test binding. Requires semantics to be enabled
/// (`tester.ensureSemantics()`), as before; fails loudly otherwise.
SemanticsOwner semanticsOwnerOf(WidgetTester tester) {
  // The semantics tree hangs off the render view's pipeline owner, which is
  // what flutter_test's own semantics finders read. `rootPipelineOwner` itself
  // has no tree of its own.
  final owner = tester.binding.renderViews.single.owner!.semanticsOwner;
  if (owner == null) {
    throw StateError(
      'semantics are not enabled: call tester.ensureSemantics() first',
    );
  }
  return owner;
}

/// The root node of the semantics tree.
SemanticsNode rootSemanticsNodeOf(WidgetTester tester) {
  final root = semanticsOwnerOf(tester).rootSemanticsNode;
  if (root == null) {
    throw StateError('the semantics tree has no root node yet');
  }
  return root;
}

/// Whether [flags] has [flag] set. The meaning matches the old
/// `SemanticsData.hasFlag`: tri-state flags count as set when true, and
/// `isFocusable` / `hasEnabledState` are "the state exists at all".
bool semanticsFlagSet(SemanticsFlags flags, SemanticsFlag flag) {
  if (flag == SemanticsFlag.isTextField) return flags.isTextField;
  if (flag == SemanticsFlag.isButton) return flags.isButton;
  if (flag == SemanticsFlag.isHidden) return flags.isHidden;
  if (flag == SemanticsFlag.isFocused) {
    return flags.isFocused == Tristate.isTrue;
  }
  if (flag == SemanticsFlag.isFocusable) {
    return flags.isFocused != Tristate.none;
  }
  if (flag == SemanticsFlag.isSelected) {
    return flags.isSelected == Tristate.isTrue;
  }
  if (flag == SemanticsFlag.isEnabled) {
    return flags.isEnabled == Tristate.isTrue;
  }
  if (flag == SemanticsFlag.hasEnabledState) {
    return flags.isEnabled != Tristate.none;
  }
  throw ArgumentError.value(flag, 'flag', 'not supported by semantics.dart');
}

extension SemanticsDataFlags on SemanticsData {
  bool hasSemanticsFlag(SemanticsFlag flag) =>
      semanticsFlagSet(flagsCollection, flag);
}

extension SemanticsNodeFlags on SemanticsNode {
  bool hasSemanticsFlag(SemanticsFlag flag) =>
      semanticsFlagSet(flagsCollection, flag);
}
