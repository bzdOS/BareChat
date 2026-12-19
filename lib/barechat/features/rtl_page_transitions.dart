// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
// START_RTL_PAGE_TRANSITIONS
/// purpose: Make Android's default push/pop route transition mirror its
/// slide direction under a right-to-left [Directionality] (REQ-L10N-002).
/// intent: Flutter's `CupertinoPageTransitionsBuilder` (iOS/macOS,
/// flutter/src/cupertino/route.dart) already reads `Directionality.of(context)`
/// and negates its slide offset under RTL, so a pushed route enters from the
/// physical left (mirroring the reading direction) instead of always from
/// the physical right. Android's default builder
/// (`PredictiveBackPageTransitionsBuilder`) has no such logic for a normal
/// push/pop: it falls back to `FadeForwardsPageTransitionsBuilder`
/// (flutter/src/material/page_transitions_theme.dart's private
/// `_FadeForwardsPageTransition`) for every transition that isn't a live
/// predictive-back drag gesture, and that class's `SlideTransition`s never
/// set `textDirection` — so the offset is always applied in raw canvas
/// coordinates regardless of ambient Directionality. Proven real (not
/// merely assumed) by test/barechat/rtl_framework_defaults_test.dart, which
/// measures the actual on-screen position of a pushed route under both
/// TargetPlatform.iOS (mirrors correctly) and TargetPlatform.android
/// (identical position under LTR and RTL — the bug); see REQ-L10N-002 for the full history.
/// [RtlAwarePageTransitionsBuilder] reimplements
/// `FadeForwardsPageTransitionsBuilder`'s look for the normal push/pop case
/// — identical tween shapes, curve and duration, all copied straight from
/// the Flutter SDK source named above — but passes
/// `textDirection: Directionality.of(context)` to every `SlideTransition`,
/// the same fix `CupertinoPageTransitionsBuilder` already applies. A live
/// predictive-back drag gesture (`route.popGestureInProgress`) is left
/// completely untouched, delegated straight to the real
/// `PredictiveBackPageTransitionsBuilder`: that gesture's slide direction
/// already tracks the finger's actual physical swipe edge
/// (`PredictiveBackEvent.swipeEdge`), which has nothing to do with text
/// direction and was already correct — mirroring it would be wrong, not a
/// fix.
/// Wired into `FluffyThemes.buildTheme` (lib/config/themes.dart) for
/// [TargetPlatform.android] only, inside an explicit `builders` map that
/// otherwise reproduces Flutter's own defaults for every other platform
/// unchanged (iOS/macOS keep `CupertinoPageTransitionsBuilder`, which is
/// already correct; Windows/Linux keep `ZoomPageTransitionsBuilder`, which
/// has no horizontal slide component to mirror in the first place) — not
/// part of this fix's scope.
/// END_RTL_PAGE_TRANSITIONS
import 'package:barechat/barechat/generated/design_tokens.g.dart' show BCPalette;
import 'package:flutter/material.dart';

/// A [PageTransitionsBuilder] for [TargetPlatform.android] that mirrors
/// [FadeForwardsPageTransitionsBuilder]'s push/pop slide direction under a
/// right-to-left [Directionality], the same correctness
/// [CupertinoPageTransitionsBuilder] already has. See this file's header
/// comment for why a reimplementation (rather than wrapping Flutter's own
/// private transition widgets, which aren't accessible from outside the
/// SDK) was necessary.
class RtlAwarePageTransitionsBuilder extends PageTransitionsBuilder {
  const RtlAwarePageTransitionsBuilder({this.backgroundColor});

  /// The background color shown behind the transition. Threaded through to
  /// the direction-aware fade-forwards transition below, and to the real
  /// [PredictiveBackPageTransitionsBuilder] (as its `fallbackColor`) for the
  /// live predictive-back-gesture case.
  final Color? backgroundColor;

  @override
  Duration get transitionDuration => const Duration(
    milliseconds: FadeForwardsPageTransitionsBuilder.kTransitionMilliseconds,
  );

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    // A live predictive-back drag is driven by the real physical swipe edge
    // reported by the platform, not by text direction — leave it exactly as
    // Flutter's own default already renders it.
    if (route.popGestureInProgress) {
      return PredictiveBackPageTransitionsBuilder(
        fallbackColor: backgroundColor,
      ).buildTransitions<T>(
        route,
        context,
        animation,
        secondaryAnimation,
        child,
      );
    }
    return _RtlAwareFadeForwardsTransition(
      animation: animation,
      secondaryAnimation: secondaryAnimation,
      backgroundColor: backgroundColor,
      child: child,
    );
  }
}

// A direction-aware reimplementation of Flutter's private
// `_FadeForwardsPageTransition` (flutter/src/material/page_transitions_theme.dart):
// identical tween shapes/curve/duration, but every `SlideTransition` is
// given `textDirection: Directionality.of(context)` so the offset mirrors
// under RTL instead of always applying in raw canvas coordinates.
class _RtlAwareFadeForwardsTransition extends StatelessWidget {
  const _RtlAwareFadeForwardsTransition({
    required this.animation,
    required this.secondaryAnimation,
    this.backgroundColor,
    this.child,
  });

  final Animation<double> animation;
  final Animation<double> secondaryAnimation;
  final Color? backgroundColor;
  final Widget? child;

  // Matches FadeForwardsPageTransitionsBuilder's private curve/tweens
  // exactly (Curves.easeInOutCubicEmphasized is public; the tween shapes
  // are copied verbatim from the SDK source named in this file's header).
  static const Curve _transitionCurve = Curves.easeInOutCubicEmphasized;

  // The new page slides in from the reading-direction "end" edge (physical
  // right under LTR, physical left under RTL via the `textDirection`
  // passed to SlideTransition below).
  static final Animatable<Offset> _forwardTranslationTween = Tween<Offset>(
    begin: const Offset(0.25, 0.0),
    end: Offset.zero,
  ).chain(CurveTween(curve: _transitionCurve));

  // The old page slides back towards the reading-direction "end" edge as it
  // is popped.
  static final Animatable<Offset> _backwardTranslationTween = Tween<Offset>(
    begin: Offset.zero,
    end: const Offset(0.25, 0.0),
  ).chain(CurveTween(curve: _transitionCurve));

  static final Animatable<double> _fadeInTransition = Tween<double>(
    begin: 0.0,
    end: 1.0,
  ).chain(CurveTween(curve: const Interval(0.0, 0.75)));

  static final Animatable<double> _fadeOutTransition = Tween<double>(
    begin: 1.0,
    end: 0.0,
  ).chain(CurveTween(curve: const Interval(0.0, 0.25)));

  @override
  Widget build(BuildContext context) {
    final textDirection = Directionality.of(context);
    return DualTransitionBuilder(
      animation: animation,
      forwardBuilder:
          (BuildContext context, Animation<double> animation, Widget? child) {
            return FadeTransition(
              opacity: _fadeInTransition.animate(animation),
              child: SlideTransition(
                position: _forwardTranslationTween.animate(animation),
                textDirection: textDirection,
                child: child,
              ),
            );
          },
      reverseBuilder:
          (BuildContext context, Animation<double> animation, Widget? child) {
            return IgnorePointer(
              ignoring: animation.status == AnimationStatus.forward,
              child: FadeTransition(
                opacity: _fadeOutTransition.animate(animation),
                child: SlideTransition(
                  position: _backwardTranslationTween.animate(animation),
                  textDirection: textDirection,
                  child: child,
                ),
              ),
            );
          },
      // The covered route (this same route, while a new route is pushed on
      // top of it, or while returning from a pop) plays its own slide+fade
      // via `secondaryAnimation` — reimplemented below with the same
      // direction-aware fix.
      child: _secondaryRouteTransition(
        context,
        secondaryAnimation,
        backgroundColor,
        child,
      ),
    );
  }
}

// A direction-aware reimplementation of
// `FadeForwardsPageTransitionsBuilder._delegatedTransition`'s local usage
// inside `_FadeForwardsPageTransition.build`: same tween shapes/curve, but
// with `textDirection` wired into each `SlideTransition` so the *covered*
// route's own slide mirrors under RTL too.
Widget _secondaryRouteTransition(
  BuildContext context,
  Animation<double> secondaryAnimation,
  Color? backgroundColor,
  Widget? child,
) {
  final textDirection = Directionality.of(context);

  final secondaryBackwardTranslationTween = Tween<Offset>(
    begin: Offset.zero,
    end: const Offset(-0.25, 0.0),
  ).chain(CurveTween(curve: _RtlAwareFadeForwardsTransition._transitionCurve));

  final secondaryForwardTranslationTween = Tween<Offset>(
    begin: const Offset(-0.25, 0.0),
    end: Offset.zero,
  ).chain(CurveTween(curve: _RtlAwareFadeForwardsTransition._transitionCurve));

  final Widget builder = DualTransitionBuilder(
    animation: ReverseAnimation(secondaryAnimation),
    forwardBuilder:
        (BuildContext context, Animation<double> animation, Widget? child) {
          return FadeTransition(
            opacity: _RtlAwareFadeForwardsTransition._fadeInTransition.animate(
              animation,
            ),
            child: SlideTransition(
              position: secondaryForwardTranslationTween.animate(animation),
              textDirection: textDirection,
              child: child,
            ),
          );
        },
    reverseBuilder:
        (BuildContext context, Animation<double> animation, Widget? child) {
          return FadeTransition(
            opacity: _RtlAwareFadeForwardsTransition._fadeOutTransition.animate(
              animation,
            ),
            child: SlideTransition(
              position: secondaryBackwardTranslationTween.animate(animation),
              textDirection: textDirection,
              child: child,
            ),
          );
        },
    child: child,
  );

  final isOpaque = ModalRoute.opaqueOf(context) ?? true;
  if (!isOpaque) {
    return builder;
  }
  return ColoredBox(
    color: secondaryAnimation.isAnimating
        ? backgroundColor ?? Theme.of(context).colorScheme.surface
        : BCPalette.of(context).transparent,
    child: builder,
  );
}
