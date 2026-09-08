// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-THEME-014 (issue #1569): "No lag or visual stuttering occurs when
// keyboard shows or hides." A prior audit pass left this VERDICT="unclear"
// (requirements/audit/ui_theme.xml) because actual dropped frames/jank is a
// frame-timing question a widget test's frame pacing can't reproduce — it
// found no custom keyboard-avoid code at all, "obviously" introducing or
// fixing jank. This test goes further: it checks whether the composer does
// unnecessary WORK in response to the keyboard-inset signal, which is
// something a widget test genuinely can measure, and is a real (if smaller)
// contributor to jank independent of whatever a profiler would show.
//
// Finding: `_BCInputBarState.build()` (lib/barechat/ui/widgets/
// chat_input.dart) read `MediaQuery.of(context).padding.bottom`.
// `MediaQuery.of(context)` subscribes to the ENTIRE MediaQueryData object —
// Flutter's own doc on MediaQuery.of: "your widget will be scheduled to be
// rebuilt ... when ANY of that information changes" — so every single frame
// of a keyboard show/hide animation (which changes `viewInsets.bottom`, 60
// times a second for the animation's duration) was rebuilding the WHOLE
// composer subtree (icon buttons, TextField, formatting toolbar, quick-
// reactions row) even though the value it actually wanted, `padding.bottom`,
// never changed. Fixed by switching to `MediaQuery.paddingOf(context)
// .bottom`, which uses MediaQuery's aspect-based InheritedModel and only
// notifies dependents when `padding` itself changes (see
// lib/barechat/ui/widgets/chat_input.dart's `padding:` line for the
// before/after comment).
//
// This test proves the mechanism with Flutter's own `debugOnRebuildDirtyWidget`
// hook (fires for every dirty Element rebuild in debug mode — the same
// mechanism DevTools' "track widget rebuilds" feature uses) against TWO
// widgets under an identical simulated keyboard-animation stimulus: a
// reproduction of the OLD pattern, and the REAL, currently-shipped
// `BCInputBar` (not a mock) now using `MediaQuery.paddingOf`.
//
// Honesty note: this measures REBUILD COUNT, not dropped frames. A widget
// test's frame pacing bears no relation to a real device's, so this cannot
// prove "no jank" outright, and a rebuild that runs (cheaply) 8 extra times
// might never have been the difference between 60fps and a dropped frame on
// any given device — that would require profiling an actual running build.
// What this DOES prove, directly and reproducibly, is that a concrete,
// avoidable inefficiency existed in the exact code path the keyboard's
// viewInsets animation drives, and that it's fixed now. That's why
// REQ-THEME-014 is recorded as VERDICT="partial", not "implemented" — real,
// verified structural improvement; genuine dropped-frame-freedom remains
// unverified without on-device profiling.
import 'package:barechat/barechat/ui/widgets/chat_input.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Reproduces the EXACT pattern BCInputBar used to have (verified via git
/// history / the removed line), so its rebuild behavior can be directly
/// contrasted with the real, fixed widget against an identical stimulus.
class _OldStyleFooter extends StatefulWidget {
  const _OldStyleFooter();
  @override
  State<_OldStyleFooter> createState() => _OldStyleFooterState();
}

class _OldStyleFooterState extends State<_OldStyleFooter> {
  @override
  Widget build(BuildContext context) {
    return Padding(
      // The exact anti-pattern chat_input.dart had: reads one field but
      // depends on the whole MediaQueryData via MediaQuery.of(context).
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).padding.bottom),
      child: const SizedBox(height: 40),
    );
  }
}

/// Holds the MediaQueryData that both footers below sit under, so the test
/// can drive `viewInsets`/`padding` changes independently — exactly like a
/// real keyboard animation changes `viewInsets.bottom` frame-by-frame while
/// `padding.bottom` (safe-area/gesture-nav inset) stays fixed.
class _KeyboardHarness extends StatefulWidget {
  const _KeyboardHarness({required this.old, required this.real});
  final Widget old;
  final Widget real;

  @override
  State<_KeyboardHarness> createState() => _KeyboardHarnessState();
}

class _KeyboardHarnessState extends State<_KeyboardHarness> {
  EdgeInsets _viewInsets = EdgeInsets.zero;
  EdgeInsets _padding = const EdgeInsets.only(bottom: 24);

  void setInsets(EdgeInsets v) => setState(() => _viewInsets = v);
  void setPadding(EdgeInsets p) => setState(() => _padding = p);

  @override
  Widget build(BuildContext context) {
    return MediaQuery(
      data: MediaQueryData(
        size: const Size(400, 800),
        viewInsets: _viewInsets,
        padding: _padding,
      ),
      child: MaterialApp(
        // Material instead of Scaffold on purpose: Scaffold's
        // resizeToAvoidBottomInset would shrink the available height as
        // viewInsets.bottom grows, which is an unrelated confound for what
        // this test measures (rebuild count, not Scaffold's own keyboard
        // resize behavior). No Expanded around `real` either — this
        // mirrors how chat_view.dart actually places BCInputBar: a plain,
        // non-flex Column child sized to its own intrinsic height.
        home: Material(
          child: Column(mainAxisAlignment: MainAxisAlignment.end, children: [widget.old, widget.real]),
        ),
      ),
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'REQ-THEME-014: MediaQuery.of(context) over-rebuilds on every '
    'keyboard-inset animation frame; the real BCInputBar (fixed to use '
    'MediaQuery.paddingOf) does not',
    (tester) async {
      final controller = TextEditingController();
      final focusNode = FocusNode();
      addTearDown(controller.dispose);
      addTearDown(focusNode.dispose);

      var oldBuilds = 0;
      var realBuilds = 0;
      final previousHook = debugOnRebuildDirtyWidget;
      debugOnRebuildDirtyWidget = (element, builtOnce) {
        previousHook?.call(element, builtOnce);
        if (element.widget.runtimeType == _OldStyleFooter) oldBuilds++;
        if (element.widget.runtimeType == BCInputBar) realBuilds++;
      };
      addTearDown(() => debugOnRebuildDirtyWidget = previousHook);

      await tester.pumpWidget(_KeyboardHarness(
        old: const _OldStyleFooter(),
        // The REAL, currently-shipped composer — not a mock.
        real: BCInputBar(
          controller: controller,
          focusNode: focusNode,
          onSend: () {},
          onPickMedia: () {},
        ),
      ));
      expect(tester.takeException(), isNull);

      final state = tester.state<_KeyboardHarnessState>(find.byType(_KeyboardHarness));
      // Both widgets necessarily build once on mount — that's not the
      // over-rebuild bug, so start counting fresh from here.
      oldBuilds = 0;
      realBuilds = 0;

      // Simulate ~8 frames of a keyboard show/hide animation curve: only
      // viewInsets.bottom moves (0 -> 300 -> 0), exactly like the OS
      // reporting the keyboard's inset each animation tick. padding.bottom
      // — what both widgets actually want — never changes.
      const frames = [40.0, 120.0, 200.0, 260.0, 300.0, 200.0, 100.0, 0.0];
      for (final v in frames) {
        state.setInsets(EdgeInsets.only(bottom: v));
        await tester.pump();
      }

      expect(tester.takeException(), isNull);
      expect(
        oldBuilds,
        frames.length,
        reason: 'MediaQuery.of(context) should rebuild on every single '
            'viewInsets-only change — this reproduces the over-rebuild bug '
            'chat_input.dart used to have',
      );
      expect(
        realBuilds,
        0,
        reason: 'BCInputBar (now using MediaQuery.paddingOf) must NOT '
            'rebuild when only viewInsets changes during a keyboard '
            'animation — verified against the actual shipped widget, not a '
            'mock',
      );

      // Sanity check the fix isn't "never rebuilds at all": BCInputBar
      // SHOULD still rebuild when padding.bottom itself changes (e.g. a
      // gesture-nav safe-area inset changing on rotation).
      state.setPadding(const EdgeInsets.only(bottom: 30));
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(
        realBuilds,
        1,
        reason: 'BCInputBar must still rebuild when padding actually '
            'changes — the fix narrows the dependency, it does not remove '
            'reactivity',
      );
    },
  );
}
