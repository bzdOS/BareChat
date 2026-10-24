// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-PLAT-030 (issues #2144, #2165, #2375): a prior audit pass found
// android/app/src/main/AndroidManifest.xml and lib/ contained no
// `DisplayCutout`, `layoutInDisplayCutoutMode`, `WindowInsets`, or
// `SystemChrome`/`setSystemUIOverlayStyle` code at all — nothing addressing
// phantom cutout padding on Android 16 (#2165), navigation buttons covering
// pages (#2144), or landscape usability (#2375) beyond the generic SafeArea
// calls already present app-wide.
//
// This pass adds `android:windowLayoutInDisplayCutoutMode="shortEdges"` to
// AndroidManifest.xml's `<activity>` tag (not testable from `flutter test` —
// it has no runtime Dart-visible effect; verified instead by an XML
// well-formedness check and by API-level reasoning documented in the
// manifest's own comment: it's a manifest-level activity attribute since API
// 28, this app's minSdk is 24 [android/app/build.gradle.kts's
// `flutter.minSdkVersion`, which resolves to flutter_tools'
// FlutterExtension.kt default of 24], and Android's own docs describe an
// unrecognized/inapplicable manifest attribute on pre-28 devices as simply
// ignored, not a crash — so no API-level gating is needed) plus three
// concrete Dart-side SafeArea/MediaQuery gaps this file verifies directly:
//
// 1. chat_list.dart's Scaffold `body:` (its whole ternary covering the
//    sync-error, loading, and room-list states) previously had no SafeArea
//    at all. Per Flutter's own Scaffold.body doc comment, the body is NOT
//    automatically inset by system padding — only the AppBar's own content
//    is. On a phone rotated to landscape, a display cutout or a 3-button nav
//    bar relocated to a side edge (#2375, and per Android's own behavior a
//    3-button nav bar visually moves to a side edge in landscape rather than
//    staying at the physical bottom) could sit flush against, or clip, room-
//    list content. Fixed by wrapping the body in
//    `SafeArea(top: false, child: ...)` — `top: false` because the AppBar
//    already consumes the top inset (confirmed by reading Scaffold's own
//    source: `_ScaffoldSlot.body` is built with
//    `removeTopPadding: widget.appBar != null`).
// 2. chat_view.dart's Scaffold body content (the message-list Center/
//    ConstrainedBox/Column) had the identical gap. The wallpaper/background
//    `Container` behind it deliberately still bleeds edge-to-edge — that's
//    the desired look, matching Android's own edge-to-edge guidance — only
//    the actual message content is wrapped in `SafeArea(top: false, ...)`.
// 3. chat_view.dart's pinned-messages bar (`bottomNavigationBar:`) is a
//    plain `Material`, not the real `BottomNavigationBar`/`NavigationBar`
//    widgets Scaffold auto-insets. Scaffold hands this slot's child the
//    full, un-stripped bottom `MediaQueryData.padding` deliberately
//    (confirmed by reading scaffold.dart:
//    `_addIfNonNull(..., removeBottomPadding: false)` for
//    `_ScaffoldSlot.bottomNavigationBar`), expecting the child to self-pad —
//    exactly the pattern Scaffold's own `persistentFooterButtons` uses
//    internally (`SafeArea(top: false, ...)`, scaffold.dart:3137-3138).
//    Without this the pinned-messages bar sat flush against the very bottom
//    edge of the screen, right where a 3-button nav bar lives (#2144).
//    Fixed the same way.
//
// Honesty note (matching this audit's own framing, and the identical scope
// notes in test/barechat/chat_list_layout_lifecycle_test.dart and
// account_switcher_orientation_test.dart): the harnesses below are faithful
// extractions of the exact production widget nesting (Scaffold > body /
// bottomNavigationBar > SafeArea > content), not the full `BCChatList`/
// `BCChatView` widgets themselves — both need a live BareChatBackend/native
// Matrix Rust-SDK FFI session to construct, which a hermetic widget test
// can't supply. Each pair below contrasts an "old" reproduction of the
// pre-fix code against the real, current, fixed nesting, using flutter_test's
// real `TestFlutterView.padding` fake-inset API — proving both that the gap
// was real (the old pattern's content ignores a simulated display-cutout/
// gesture-nav inset entirely) and that the fix resolves it. What this can
// NOT verify: actual on-device rendering on a real Android 16 cutout/
// gesture-nav device — that confirmation is a separate, later pass, per the
// audit gap text.
//
// REQ-THEME-028 (#56) addendum: re-auditing bottom-anchored content while
// wiring up edge-to-edge SystemUiMode for the "Transparent navigation bar"
// setting found exactly the class of gap this file's own honesty note
// above says the original sweep didn't rule out elsewhere: lib/barechat/ui/
// widgets/location_map_view.dart's `_infoBar` (a `Positioned(left: 0,
// right: 0, bottom: 0, ...)` inside the Scaffold body's `Stack`, no
// `bottomNavigationBar`/`persistentFooterButtons` on that Scaffold either)
// had the identical no-SafeArea gap — fixed the same way. The third group
// below covers it with the same before/after technique.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Pre-fix reproduction of chat_list.dart's `body:` — no SafeArea at all.
class _OldChatListBody extends StatelessWidget {
  const _OldChatListBody();
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Chats')),
      body: Container(key: const Key('list-content'), color: Colors.blue),
    );
  }
}

/// Faithful extraction of chat_list.dart's current, fixed `body:` wrapping.
class _FixedChatListBody extends StatelessWidget {
  const _FixedChatListBody();
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Chats')),
      body: SafeArea(
        top: false,
        child: Container(key: const Key('list-content'), color: Colors.blue),
      ),
    );
  }
}

/// Pre-fix reproduction of chat_view.dart's pinned-messages
/// `bottomNavigationBar:` — a plain `Material`, no SafeArea.
class _OldPinnedBar extends StatelessWidget {
  const _OldPinnedBar();
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Room')),
      body: const Center(child: Text('messages')),
      bottomNavigationBar: Material(
        key: const Key('pinned-bar'),
        color: Colors.orange,
        child: const SizedBox(height: 40, width: double.infinity),
      ),
    );
  }
}

/// Faithful extraction of chat_view.dart's current, fixed
/// `bottomNavigationBar:` wrapping.
class _FixedPinnedBar extends StatelessWidget {
  const _FixedPinnedBar();
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Room')),
      body: const Center(child: Text('messages')),
      bottomNavigationBar: SafeArea(
        top: false,
        child: Material(
          key: const Key('pinned-bar'),
          color: Colors.orange,
          child: const SizedBox(height: 40, width: double.infinity),
        ),
      ),
    );
  }
}

/// Pre-fix reproduction of location_map_view.dart's bottom info-bar overlay
/// (`_infoBar`, a `Positioned(left: 0, right: 0, bottom: 0)` inside the
/// Scaffold body's `Stack`) — no SafeArea at all.
class _OldMapInfoBar extends StatelessWidget {
  const _OldMapInfoBar();
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Location')),
      body: Stack(
        children: [
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: Container(
              key: const Key('map-info-bar'),
              color: Colors.black54,
              height: 32,
            ),
          ),
        ],
      ),
    );
  }
}

/// Faithful extraction of location_map_view.dart's current, fixed info-bar
/// `Positioned` wrapping.
class _FixedMapInfoBar extends StatelessWidget {
  const _FixedMapInfoBar();
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Location')),
      body: Stack(
        children: [
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: SafeArea(
              top: false,
              child: Container(
                key: const Key('map-info-bar'),
                color: Colors.black54,
                height: 32,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // Simulates a landscape phone with a display cutout on the left, a
  // 3-button nav bar relocated to the right edge, and a small bottom inset —
  // a plausible combination for a rotated Android 16 phone (#2144, #2375).
  const cutout = FakeViewPadding(left: 24, right: 40, bottom: 30);

  Future<void> pumpWithCutout(WidgetTester tester, Widget home) async {
    tester.view.physicalSize = const Size(800, 400);
    tester.view.devicePixelRatio = 1.0;
    tester.view.padding = cutout;
    tester.view.viewPadding = cutout;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPadding);
    addTearDown(tester.view.resetViewPadding);
    await tester.pumpWidget(MaterialApp(home: home));
    await tester.pump();
  }

  // covers: REQ-PLAT-030
  group('REQ-PLAT-030: chat_list.dart Scaffold body respects a simulated '
      'display-cutout/gesture-nav inset', () {
    testWidgets(
      'old (pre-fix) body ignores the inset — content sits flush against '
      'the cutout/nav-bar edges',
      (tester) async {
        await pumpWithCutout(tester, const _OldChatListBody());
        final rect = tester.getRect(find.byKey(const Key('list-content')));
        expect(
          rect.left,
          0,
          reason: 'no SafeArea: left edge ignores the 24px cutout',
        );
        expect(
          rect.right,
          800,
          reason: 'no SafeArea: right edge ignores the 40px cutout',
        );
        expect(
          rect.bottom,
          400,
          reason: 'no SafeArea: bottom edge ignores the 30px nav-bar inset',
        );
      },
    );

    testWidgets('fixed body insets its content by exactly the simulated cutout/'
        'nav-bar padding on left/right/bottom', (tester) async {
      await pumpWithCutout(tester, const _FixedChatListBody());
      final rect = tester.getRect(find.byKey(const Key('list-content')));
      expect(rect.left, 24, reason: 'SafeArea must inset the left cutout');
      expect(
        rect.right,
        760,
        reason: 'SafeArea must inset the right cutout (800-40)',
      );
      expect(
        rect.bottom,
        370,
        reason: 'SafeArea must inset the bottom nav-bar padding (400-30)',
      );
    });
  });

  // covers: REQ-PLAT-030
  group('REQ-PLAT-030: chat_view.dart pinned-messages bottomNavigationBar '
      'respects a simulated display-cutout/gesture-nav inset (#2144)', () {
    testWidgets('old (pre-fix) bar ignores the inset — sits flush against the '
        'screen edges', (tester) async {
      await pumpWithCutout(tester, const _OldPinnedBar());
      final rect = tester.getRect(find.byKey(const Key('pinned-bar')));
      expect(rect.left, 0);
      expect(rect.right, 800);
      expect(
        rect.bottom,
        400,
        reason:
            'no SafeArea: sits flush against the bottom nav-bar area '
            '(#2144)',
      );
    });

    testWidgets(
      'fixed bar insets by exactly the simulated cutout/nav-bar padding',
      (tester) async {
        await pumpWithCutout(tester, const _FixedPinnedBar());
        final rect = tester.getRect(find.byKey(const Key('pinned-bar')));
        expect(rect.left, 24);
        expect(rect.right, 760);
        expect(
          rect.bottom,
          370,
          reason:
              'SafeArea must keep the pinned bar clear of the bottom '
              'nav-bar area (#2144)',
        );
      },
    );
  });

  // covers: REQ-THEME-028
  group('REQ-THEME-028: location_map_view.dart info-bar Positioned respects '
      'a simulated display-cutout/gesture-nav inset', () {
    testWidgets(
      'old (pre-fix) info bar ignores the inset — sits flush against the '
      'screen edges',
      (tester) async {
        await pumpWithCutout(tester, const _OldMapInfoBar());
        final rect = tester.getRect(find.byKey(const Key('map-info-bar')));
        expect(
          rect.left,
          0,
          reason: 'no SafeArea: left edge ignores the 24px cutout',
        );
        expect(
          rect.right,
          800,
          reason: 'no SafeArea: right edge ignores the 40px cutout',
        );
        expect(
          rect.bottom,
          400,
          reason: 'no SafeArea: sits flush against the bottom nav-bar area',
        );
      },
    );

    testWidgets('fixed info bar insets by exactly the simulated cutout/nav-bar '
        'padding', (tester) async {
      await pumpWithCutout(tester, const _FixedMapInfoBar());
      final rect = tester.getRect(find.byKey(const Key('map-info-bar')));
      expect(rect.left, 24, reason: 'SafeArea must inset the left cutout');
      expect(
        rect.right,
        760,
        reason: 'SafeArea must inset the right cutout (800-40)',
      );
      expect(
        rect.bottom,
        370,
        reason:
            'SafeArea must keep the info bar clear of the bottom '
            'nav-bar area (400-30)',
      );
    });
  });
}
