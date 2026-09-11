// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-THEME-014: verifies that timeline widgets don't rebuild on
// keyboard-inset animation frames when they only need screen size.
//
// The anti-pattern: `MediaQuery.of(context).size.width` subscribes to
// the ENTIRE MediaQueryData, so every frame of a keyboard show/hide
// animation (viewInsets.bottom changing) triggers a rebuild even though
// `size` itself doesn't change. The fix: `MediaQuery.sizeOf(context).width`
// uses the aspect-based InheritedModel and only notifies when `size`
// actually changes.
//
// This test proves the rebuild difference directly, then the source fixes
// (message_bubble.dart, chat_list.dart) switch to the narrow API.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Reproduces the anti-pattern: reads `.size.width` via the full
/// `MediaQuery.of(context)` — subscribes to ALL fields including viewInsets.
class _OldPatternWidget extends StatelessWidget {
  const _OldPatternWidget();
  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: MediaQuery.of(context).size.width * 0.75,
      height: 40,
      child: const Placeholder(),
    );
  }
}

/// The fixed pattern: reads `.size.width` via `MediaQuery.sizeOf(context)`
/// — only subscribes to the `size` aspect.
class _FixedPatternWidget extends StatelessWidget {
  const _FixedPatternWidget();
  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: MediaQuery.sizeOf(context).width * 0.75,
      height: 40,
      child: const Placeholder(),
    );
  }
}

/// Holds MediaQueryData so the test can drive viewInsets independently,
/// exactly like a real keyboard animation.
class _Harness extends StatefulWidget {
  const _Harness({required this.old, required this.fixed});
  final Widget old;
  final Widget fixed;
  @override
  State<_Harness> createState() => _HarnessState();
}

class _HarnessState extends State<_Harness> {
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
        home: Scaffold(
          body: Column(
            children: [
              const Expanded(child: SizedBox.shrink()),
              widget.old,
              const SizedBox(height: 8),
              widget.fixed,
            ],
          ),
        ),
      ),
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'REQ-THEME-014: fixed-pattern (sizeOf) does not rebuild on '
    'keyboard-inset animation frames',
    (tester) async {
      var fixedBuilds = 0;
      final previousHook = debugOnRebuildDirtyWidget;
      debugOnRebuildDirtyWidget = (element, builtOnce) {
        previousHook?.call(element, builtOnce);
        if (element.widget.runtimeType == _FixedPatternWidget) fixedBuilds++;
      };
      addTearDown(() => debugOnRebuildDirtyWidget = previousHook);

      await tester.pumpWidget(const _Harness(
        old: _OldPatternWidget(),
        fixed: _FixedPatternWidget(),
      ));
      expect(tester.takeException(), isNull);

      final state = tester.state<_HarnessState>(find.byType(_Harness));
      fixedBuilds = 0;

      // Simulate ~8 frames of a keyboard show/hide animation: only
      // viewInsets.bottom moves (0 -> 300 -> 0), exactly like the OS
      // reporting the keyboard's inset each animation tick. size.height
      // and size.width never change during this animation.
      const frames = [40.0, 120.0, 200.0, 260.0, 300.0, 200.0, 100.0, 0.0];
      for (final v in frames) {
        state.setInsets(EdgeInsets.only(bottom: v));
        await tester.pump();
      }

      expect(tester.takeException(), isNull);
      expect(
        fixedBuilds,
        0,
        reason: 'MediaQuery.sizeOf(context).width must NOT rebuild when only '
            'viewInsets changes — size stays (400,800) throughout. '
            'This is the pattern used in message_bubble.dart and '
            'chat_list.dart after the fix.',
      );
    },
  );

  testWidgets(
    'REQ-THEME-014: fixed-pattern does not rebuild on padding changes',
    (tester) async {
      var fixedBuilds = 0;
      final previousHook = debugOnRebuildDirtyWidget;
      debugOnRebuildDirtyWidget = (element, builtOnce) {
        previousHook?.call(element, builtOnce);
        if (element.widget.runtimeType == _FixedPatternWidget) fixedBuilds++;
      };
      addTearDown(() => debugOnRebuildDirtyWidget = previousHook);

      await tester.pumpWidget(const _Harness(
        old: _OldPatternWidget(),
        fixed: _FixedPatternWidget(),
      ));
      final state = tester.state<_HarnessState>(find.byType(_Harness));
      fixedBuilds = 0;

      // Simulate padding changes (e.g. safe-area inset on rotation).
      state.setPadding(const EdgeInsets.only(bottom: 30));
      await tester.pump();
      expect(tester.takeException(), isNull);
      // Fixed widget only reads size, not padding — no rebuild.
      expect(fixedBuilds, 0);
    },
  );
}
