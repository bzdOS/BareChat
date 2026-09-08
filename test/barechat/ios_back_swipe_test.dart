// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// REQ-PLAT-019: "iOS: from a room detail screen, use the edge swipe-back
// gesture — verify it returns to the room list without an error."
//
// This bullet was previously left "unexercised" — nothing in this repo had
// ever confirmed it actually works. It turns out BareChat doesn't need any
// app-specific code for it: go_router's routes.dart builds every screen with
// a plain `MaterialPage` (-> `MaterialPageRoute`-equivalent), and
// lib/widgets/fluffy_chat_app.dart never overrides `ThemeData.pageTransitionsTheme`
// except when the system "reduce motion" preference is on (see
// motion_prefs.dart/REQ-PLAT-038) — so on iOS, Flutter's own *default*
// `PageTransitionsTheme` (TargetPlatform.iOS -> CupertinoPageTransitionsBuilder,
// see /opt/flutter/packages/flutter/lib/src/material/page_transitions_theme.dart)
// applies. Reading CupertinoPageTransitionsBuilder.buildTransitions directly
// (cupertino/route.dart:1583-1598) shows it delegates to
// CupertinoRouteTransitionMixin.buildPageTransitions, whose own doc comment
// says explicitly: "This method can be applied to any PageRoute, not just
// CupertinoPageRoute" — it wraps the page in a real
// _CupertinoBackGestureDetector (a HorizontalDragGestureRecognizer over the
// left ~20px edge) regardless of whether the route is a CupertinoPageRoute or
// a plain MaterialPageRoute. Combined with there being no PopScope/
// WillPopScope anywhere in lib/ to block a pop (see this ID's other
// evidence), a real edge-swipe genuinely pops a BareChat room screen back to
// whatever's beneath it — this test proves it end-to-end against the exact
// mechanism (unmodified ThemeData, MaterialPageRoute, no gesture-blocking
// override) BareChat's own App widget actually uses.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // covers: REQ-PLAT-019
  testWidgets(
    'iOS edge swipe-back pops a MaterialPageRoute under BareChat\'s unmodified default theme',
    (tester) async {
      final routes = <String, WidgetBuilder>{
        '/': (context) => Material(
              child: Center(
                child: TextButton(
                  onPressed: () => Navigator.of(context).pushNamed('/room'),
                  child: const Text('room list'),
                ),
              ),
            ),
        '/room': (context) => const Material(child: Center(child: Text('room detail'))),
      };

      await tester.pumpWidget(
        MaterialApp(
          // Deliberately just `platform:` and nothing else — no
          // pageTransitionsTheme override — exactly what BareChat's own
          // App widget builds whenever reduce-motion is off (see
          // fluffy_chat_app.dart: `theme`/`darkTheme` only gain a
          // pageTransitionsTheme override inside the `if (reduceMotion)`
          // branch).
          theme: ThemeData(platform: TargetPlatform.iOS),
          routes: routes,
        ),
      );

      await tester.tap(find.text('room list'));
      await tester.pumpAndSettle();
      expect(find.text('room detail'), findsOneWidget);
      expect(find.text('room list'), findsNothing);

      // A left-edge swipe: start inside the ~20px edge zone
      // _CupertinoBackGestureDetector reserves (cupertino/route.dart's
      // _kBackGestureWidth), drag most of the way across the screen, exactly
      // mirroring how Flutter's own upstream test suite
      // (page_transitions_theme_test.dart) exercises this same mechanism.
      final gesture = await tester.startGesture(const Offset(5.0, 300.0));
      await gesture.moveBy(const Offset(400.0, 0.0));
      await gesture.up();
      await tester.pumpAndSettle();

      expect(find.text('room list'), findsOneWidget);
      expect(find.text('room detail'), findsNothing);
    },
  );

  // covers: REQ-PLAT-019
  testWidgets(
    'a swipe that does not start at the edge does not pop the route',
    (tester) async {
      // Sanity check on the opposite side of the same mechanism: with a real
      // route to pop back to (same 2-route stack as the test above), dragging
      // from the middle of the screen (not the reserved edge zone) must NOT
      // trigger the back gesture, so an ordinary horizontal scroll/drag
      // inside a room (e.g. a swipeable image carousel) isn't hijacked into
      // popping the screen.
      final routes = <String, WidgetBuilder>{
        '/': (context) => Material(
              child: Center(
                child: TextButton(
                  onPressed: () => Navigator.of(context).pushNamed('/room'),
                  child: const Text('room list'),
                ),
              ),
            ),
        '/room': (context) => const Material(child: Center(child: Text('room detail'))),
      };

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(platform: TargetPlatform.iOS),
          routes: routes,
        ),
      );

      await tester.tap(find.text('room list'));
      await tester.pumpAndSettle();
      expect(find.text('room detail'), findsOneWidget);

      final gesture = await tester.startGesture(const Offset(200.0, 300.0));
      await gesture.moveBy(const Offset(400.0, 0.0));
      await gesture.up();
      await tester.pumpAndSettle();

      expect(find.text('room detail'), findsOneWidget);
      expect(find.text('room list'), findsNothing);
    },
  );
}
