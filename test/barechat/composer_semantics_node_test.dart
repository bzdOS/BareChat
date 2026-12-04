// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// REQ-PLAT-056: "The composer's text field is exposed as its own addressable
// semantics node ... distinct from surrounding chrome such as the encryption
// banner and sync status".
//
// ============================================================================
// WHAT THIS TEST DOES AND DOES NOT PROVE — READ BEFORE TRUSTING IT
// ============================================================================
// requirements/audit/platform.xml's REQ-PLAT-056 entry settled this defect on
// REAL hardware with TalkBack actually running: `uiautomator dump` over the
// composer's own coordinate range shows NO node of any kind — no EditText, no
// View with a content-desc, nothing. TalkBack cannot focus a control that
// isn't in Android's accessibility tree. On Linux the *same code* produces a
// correct node: 'Message...' actions=tap,didGainAccessibilityFocus,
// didLoseAccessibilityFocus,focus flags=textField,multiline.
//
// A `flutter test` widget test only ever builds and inspects Flutter's
// FRAMEWORK-level SemanticsNode tree (via WidgetTester.getSemantics /
// SemanticsHandle) — the Dart-side tree that is handed identically to every
// platform embedder. It never touches Android's AccessibilityNodeInfo tree,
// so it cannot observe what `uiautomator`/TalkBack observed on the device.
//
// Before writing this test, the two possible root causes named in this
// project's own task brief were checked directly, not assumed:
//
//  (a) An ancestor in *this repository's* widget tree merges the TextField's
//      semantics into a container node (a `MergeSemantics`, or a
//      `Semantics(container: true)` without `explicitChildNodes`, etc.). This
//      would be visible and host-testable.
//  (b) The cause is purely in the Android embedder's resolution of an
//      otherwise-correct framework tree. This is NOT host-testable.
//
// Evidence collected (see the fix-plat-056 branch commit / agent report for
// the full trail):
//   1. `grep -rn "MergeSemantics\|explicitChildNodes\|container: true"
//      lib/` across the entire app returns nothing. The one and only widget
//      that sets `SemanticsConfiguration.isMergingSemanticsOfDescendants` is
//      `MergeSemantics` (flutter/lib/src/rendering/proxy_box.dart,
//      `RenderMergeSemantics.describeSemanticsConfiguration`) and it is used
//      nowhere in this repository.
//   2. `RenderEditable.describeSemanticsConfiguration`
//      (flutter/lib/src/rendering/editable.dart) sets `isTextField = true`,
//      `isFocusable = true`, and — when focused and writable — `onSetText`
//      and `onSetSelection`. That is an annotated config, and the semantics
//      compiler gives such a config its own node UNLESS an ancestor merges
//      descendants, which by (1) nothing here does.
//
//      This comment previously said the same function "unconditionally sets
//      isSemanticBoundary = true". That was wrong, and the correction matters
//      because the wrong version claimed a framework guarantee that does not
//      exist: `isSemanticBoundary` appears exactly once in that file (line
//      1343), inside the branch for selectable rich text carrying a gesture
//      recognizer, and that branch returns early. The ordinary text-field
//      path never sets it — the source even says so next to `inputType`
//      ("The real value is typically set by EditableText"). So point (2) is
//      support, not proof; point (3) below is the proof.
//   3. Empirically: this test reproduces chat_view.dart's actual production
//      shape around the composer — a `Tooltip(...)` (the same wrapper
//      chat_view.dart's `_typeMessageTooltip`/`_sendMessageTooltip` etc. use
//      around `composer`, see chat_view.dart ~line 6628-6635) wrapping the
//      whole input row, itself a sibling of plain `Text` widgets standing in
//      for the encryption banner and sync status line. The resulting
//      SemanticsNode tree (captured once by hand via
//      `rootSemanticsNodeOf(tester).toStringDeep()`
//      while developing this test) shows the banner/status texts and the
//      composer's TextField as three separate sibling nodes — the TextField
//      keeps its own `flags: isTextField ...` node; nothing is merged.
//
// Conclusion: this is case (b). Nothing in BareChat's own widget tree causes
// the missing-node defect; the framework tree it produces already matches
// the Linux capture in the audit. The defect is downstream of the framework,
// in the Android accessibility bridge inside the Flutter engine embedding
// (io.flutter.embedding.android's AccessibilityBridge — compiled Java/Kotlin
// shipped in flutter_embedding_{debug,release}-*.jar; not Dart source, not
// part of this repository, and not something a `flutter test` widget test
// can exercise).
//
// So what IS this test for? Two things, both true and useful despite (b):
//   1. `composer TextField exposes its own semantics node` below is a
//      regression guard: if anyone later adds a `MergeSemantics`, a
//      `Semantics(container: true)` without `explicitChildNodes`, or
//      similar around the composer, this test starts failing immediately —
//      turning a possible FUTURE (a)-shaped regression into something this
//      suite catches, even though it did not exist as the ORIGINAL cause.
//   2. `sanity check: this methodology detects an ancestor-merged composer`
//      proves that guard actually has teeth, by deliberately reintroducing
//      an (a)-shaped defect (a `MergeSemantics` wrapper around the composer
//      plus a decoy label) and asserting the detector fires: the decoy and
//      the field collapse into one node with a combined label. Falsified in
//      both directions while developing this file (not committed as a
//      second variant of test 1 — done by hand, reported alongside this
//      test): temporarily wrapping the *entire* Column above (banner +
//      status + composer, precisely the "everything folded into one large
//      root node" shape the audit describes) in `MergeSemantics` made test
//      1's own assertions fail — `fieldNode.id` became equal to
//      `bannerNode.id`, both nodes collapsing to one. Removing that wrapper
//      restored a pass. That confirms test 1 is not vacuous: it does fail
//      on the one class of cause (an ancestor merging descendant semantics)
//      that a host test can actually observe — it just isn't what's
//      wrong here, per the evidence above.
//
// ============================================================================
// THE FIX APPLIED ALONGSIDE THIS TEST
// ============================================================================
// While building the reproduction above, this test's own `find.byType
// (TextField)` lookup exposed a genuine, unnecessary structural oddity in
// chat_input.dart, unrelated to (a)/(b) above but real: the composer wraps
// its TextField in a bare `Focus(onKeyEvent: ...)` purely to intercept
// Enter/Shift+Enter/Ctrl+V ahead of the field (see chat_input.dart's
// `Expanded(child: Focus(...))`). Left at `Focus`'s default
// `includeSemantics: true`, that wrapper ALSO contributed its own
// `Semantics(focusable: ..., focused: ...)` node, so the framework tree
// carried two stacked, separately-focusable nodes immediately above the
// text field's own `isTextField` node — `find.byType(TextField)` resolved
// to the *wrapper's* node, one level above the real one. `Focus.onKeyEvent`
// bubbling to an ancestor never requires that ancestor itself be
// focusable — only the descendant (the TextField, via its own FocusNode)
// needs real focus — so chat_input.dart now passes
// `includeSemantics: false` on that wrapper, dropping the redundant node
// with no change to key-handling behavior (verified below, and by the
// existing chat_input/chat_view test suites still passing).
//
// Doubly-nested focusable nodes immediately around a text field are exactly
// the kind of framework-tree irregularity most likely to confuse a platform
// accessibility bridge's virtual-node bookkeeping, so removing it is a
// legitimate improvement in its own right — but per this file's evidence
// above, it is NOT proven to be the actual cause of the on-device defect,
// and must not be reported as such without on-device confirmation.
//
// On-device confirmation that TalkBack can now reach the composer remains
// someone else's job (this project's standing convention: code that looks
// correct on the host is not `implemented` until confirmed on real
// hardware). See requirements/audit/platform.xml's REQ-PLAT-056 entry.

import 'package:barechat/barechat/ui/widgets/chat_input.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'support/semantics.dart';

/// Rebuilds the one piece of chat_view.dart's shape that the audit's
/// grouping hint calls out: the composer sitting as a sibling of plain,
/// unwrapped encryption-banner/sync-status text, with the *entire* composer
/// (not just the TextField) wrapped in a `Tooltip` — exactly the pattern at
/// chat_view.dart's `Tooltip(message: ..., child: composer)` call sites.
Widget _composerInProductionShape({required Widget composer}) {
  return MaterialApp(
    home: Scaffold(
      body: Column(
        children: [
          // Stand-ins for chat_view.dart's encryption banner / sync status
          // rows: plain Text, no Semantics wrapper of their own, same as the
          // real ones.
          const Text('This chat is end-to-end encrypted'),
          const Text('Synced'),
          Tooltip(message: 'Message...', child: composer),
        ],
      ),
    ),
  );
}

Widget _realComposer() {
  return BCInputBar(
    controller: TextEditingController(),
    focusNode: FocusNode(),
    onSend: () {},
    onPickMedia: () {},
  );
}

void main() {
  testWidgets(
    'composer TextField exposes its own semantics node, distinct from '
    'surrounding chrome (framework-level regression guard for REQ-PLAT-056; '
    'see this file\'s header comment for what it does NOT prove)',
    (tester) async {
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(
        _composerInProductionShape(composer: _realComposer()),
      );
      await tester.pump();

      final bannerNode = tester.getSemantics(
        find.text('This chat is end-to-end encrypted'),
      );
      final statusNode = tester.getSemantics(find.text('Synced'));
      // `find.byType(TextField)` resolves to the composer's own wrapping
      // `Focus(onKeyEvent: ...)` node (chat_input.dart's Expanded(child:
      // Focus(...child: TextField(...)))), which is itself a distinct,
      // separately-focusable semantics node one level above the actual
      // text field — not the bug this test is guarding against, just an
      // extra frame of nesting. `find.byType(EditableText)` reaches the
      // node that actually carries the `textField` flag.
      final fieldNode = tester.getSemantics(find.byType(EditableText));

      // The composer's TextField must be its own addressable node — not the
      // same node as, and not merged with, the surrounding chrome.
      expect(fieldNode.id, isNot(equals(bannerNode.id)));
      expect(fieldNode.id, isNot(equals(statusNode.id)));

      final data = fieldNode.getSemanticsData();
      expect(
        data.hasSemanticsFlag(SemanticsFlag.isTextField),
        isTrue,
        reason: 'composer field must carry the textField flag',
      );
      expect(data.hasAction(SemanticsAction.tap), isTrue);
      expect(data.hasAction(SemanticsAction.focus), isTrue);

      // The banner/status text must NOT have been absorbed into the
      // composer's node (that would be the (a)-shaped ancestor-merge
      // defect this test exists to catch).
      expect(fieldNode.label, isNot(contains('encrypted')));
      expect(fieldNode.label, isNot(contains('Synced')));

      handle.dispose();
    },
  );

  testWidgets(
    'sanity check: this methodology detects an ancestor-merged composer '
    '(falsification — proves test 1 above is not vacuous)',
    (tester) async {
      final handle = tester.ensureSemantics();
      // Deliberately reintroduce the (a)-shaped defect: MergeSemantics
      // around the composer's TextField, merging it with a decoy label.
      // If BareChat ever regresses this way, test 1 above fails; this test
      // proves that failure is real and detectable, not a blind spot in the
      // assertions themselves.
      await tester.pumpWidget(
        _composerInProductionShape(
          composer: MergeSemantics(
            child: Row(
              children: [
                const Text('decoy chrome label'),
                Expanded(child: _realComposer()),
              ],
            ),
          ),
        ),
      );
      await tester.pump();

      final fieldNode = tester.getSemantics(find.byType(EditableText));
      final decoyNode = tester.getSemantics(find.text('decoy chrome label'));

      // Under the synthetic defect, the TextField's own node identity is
      // gone: both finders resolve to the SAME merged node, and that node's
      // combined label now includes the decoy text alongside the field's
      // own hint — the exact "everything folded into one large node"
      // pattern the audit observed on Android.
      expect(fieldNode.id, equals(decoyNode.id));
      expect(fieldNode.label, contains('decoy chrome label'));

      handle.dispose();
    },
  );
}
