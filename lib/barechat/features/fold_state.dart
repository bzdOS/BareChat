// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

/// REQ-PLAT-039 ("adapts layout to foldable device state"): real fold/hinge
/// posture, not the width-breakpoint proxy
/// lib/barechat/ui/widgets/adaptive_chat_shell.dart otherwise falls back to
/// everywhere. Android's Jetpack WindowManager library
/// (`androidx.window.layout.WindowInfoTracker`/`FoldingFeature`) is the
/// real, documented API for this — not a heuristic — exposing the current
/// posture (`HALF_OPENED`/`FLAT`) and hinge orientation
/// (`HORIZONTAL`/`VERTICAL`) for the window this Activity occupies. Reached
/// here through android/app/.../MainActivity.kt's "im.barechat/fold_state"
/// channel, following the exact pattern this codebase already uses
/// repeatedly for a native Android signal (screen_security.dart,
/// proximity_wake_lock.dart, long_press_timeout.dart all pair a small
/// Dart-side static class with a MainActivity.kt channel handler) — the one
/// difference here is an `EventChannel`, not a plain `MethodChannel`,
/// because a `FoldingFeature`'s state can change live while the app keeps
/// running (unfolding/folding mid-session), unlike any of those three
/// existing one-shot channels. iOS/desktop/web have no hinge concept at
/// all — this class is inert everywhere except Android, same as its
/// MethodChannel-based siblings.
import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// A `FoldingFeature`'s reported state — mirrors
/// `androidx.window.layout.FoldingFeature.State`. [none] additionally
/// covers "no `FoldingFeature` is present at all" (a non-foldable device,
/// or nothing reported yet), which the underlying Android type itself has
/// no case for — that absence is a value here, not an error.
enum FoldPosture { none, flat, halfOpened }

/// A `FoldingFeature`'s hinge axis — mirrors
/// `androidx.window.layout.FoldingFeature.Orientation`. [none] pairs with
/// [FoldPosture.none].
enum FoldOrientation { none, horizontal, vertical }

/// One reported fold signal: a posture plus the hinge orientation it was
/// reported with. Immutable/value-comparable so a `StreamSubscription`
/// callback can cheaply skip a `setState` when nothing actually changed.
@immutable
class FoldSignal {
  final FoldPosture posture;
  final FoldOrientation orientation;

  const FoldSignal(this.posture, this.orientation);

  static const none = FoldSignal(FoldPosture.none, FoldOrientation.none);

  /// The one signal strong enough to mean "this foldable is physically
  /// unfolded and open like a book right now" — an open book either lies
  /// flat on a table (Android's `FLAT`) or is held up at a reading angle
  /// (`HALF_OPENED`); either way, a VERTICAL hinge splits it into a natural
  /// left/right pair of "pages", exactly the shape `AdaptiveChatShell`'s
  /// master/detail `Row` already assumes. This is deliberately NOT narrowed
  /// to just `HALF_OPENED`: a `FoldingFeature` is only reported at all when
  /// the app's window actually spans a real hinge — a plain tablet or
  /// desktop window never has one — so `FLAT` (fully unfolded) is just as
  /// strong a "this is a foldable's inner screen, unfolded" signal as
  /// `HALF_OPENED`, and is in fact the MORE common way people actually use
  /// an unfolded book-style foldable (fully flat, not held at an angle). It
  /// also matters for the specific gap this exists to close: a foldable
  /// device whose unfolded width happens to fall under
  /// `AdaptiveChatShell.wideBreakpoint` (due to DPI/scale) is at least as
  /// likely to be reporting `FLAT` as `HALF_OPENED` when fully unfolded, so
  /// excluding `FLAT` would have missed the most common case of the exact
  /// scenario this override is for. A HORIZONTAL hinge (propped up
  /// "tabletop"/"tent" style, or a laptop-keyboard-shaped fold) splits the
  /// screen top/bottom instead, which a side-by-side room-list/chat split
  /// wouldn't suit — that case is deliberately NOT treated as this signal,
  /// regardless of state.
  bool get isBookPosture =>
      orientation == FoldOrientation.vertical &&
      (posture == FoldPosture.flat || posture == FoldPosture.halfOpened);

  @override
  bool operator ==(Object other) =>
      other is FoldSignal &&
      other.posture == posture &&
      other.orientation == orientation;

  @override
  int get hashCode => Object.hash(posture, orientation);

  @override
  String toString() => 'FoldSignal($posture, $orientation)';
}

/// Process-wide latest fold signal, warmed by [init] at startup (mirrors
/// [SystemLongPress]'s own "warmed once, read synchronously thereafter"
/// shape) — except this one keeps updating live for as long as the app
/// runs, via a broadcast stream, rather than resolving once.
class FoldState {
  FoldState._();

  static const EventChannel _channel = EventChannel('im.barechat/fold_state');
  static StreamSubscription<dynamic>? _sub;
  static FoldSignal _last = FoldSignal.none;
  static final StreamController<FoldSignal> _controller =
      StreamController<FoldSignal>.broadcast();

  /// The most recently observed signal — [FoldSignal.none] before Android
  /// has reported anything yet, and permanently on any other platform.
  static FoldSignal get current => _last;

  /// Broadcast so more than one listener (in principle) can react to a live
  /// posture change — stream-shaped rather than [AppState]'s
  /// ChangeNotifier, since this has no single natural owner widget the way
  /// AppState's settings do.
  static Stream<FoldSignal> get onChange => _controller.stream;

  /// Starts listening on Android; a no-op everywhere else (mirrors
  /// [SystemLongPress.init]/[ScreenSecurity]'s own platform guard). Safe to
  /// call more than once — a second call is a no-op while already
  /// listening.
  static void init() {
    if (!Platform.isAndroid) return;
    _startListening();
  }

  /// The actual channel subscription, split out from [init] so a test can
  /// exercise the real `EventChannel`/parsing wiring directly without
  /// needing to fake `Platform.isAndroid` (a real OS check, not overridable
  /// from Dart) — mirrors exactly why
  /// [SystemLongPress.fetchAndApply]/[SystemLongPress.init] are split the
  /// same way. [init] itself is exercised for real on Android by every app
  /// run; this covers the subscription/parsing logic on any host, e.g. via
  /// a mocked `EventChannel` (`MockStreamHandler`) in tests.
  @visibleForTesting
  static void startListeningForTest() => _startListening();

  static void _startListening() {
    _sub ??= _channel.receiveBroadcastStream().listen(
      _handleEvent,
      onError: (_) {
        // No native handler (e.g. running under `flutter test`, or a
        // pre-this-change engine), or the stream itself errored — leave
        // `current` at its last-known value rather than crash startup over
        // a best-effort layout hint.
      },
    );
  }

  static void _handleEvent(dynamic event) {
    _last = _parse(event);
    _controller.add(_last);
  }

  static FoldSignal _parse(dynamic event) {
    if (event is! Map) return FoldSignal.none;
    final posture = switch (event['state']) {
      'half_opened' => FoldPosture.halfOpened,
      'flat' => FoldPosture.flat,
      _ => FoldPosture.none,
    };
    final orientation = switch (event['orientation']) {
      'vertical' => FoldOrientation.vertical,
      'horizontal' => FoldOrientation.horizontal,
      _ => FoldOrientation.none,
    };
    return FoldSignal(posture, orientation);
  }

  /// Test-only: feeds a synthetic native-channel event through the exact
  /// same parsing path [init]'s real subscription uses, and fans it out to
  /// [onChange] — without needing a mocked `EventChannel`/native engine.
  /// Mirrors why [SystemLongPress.fetchAndApply] is split out from
  /// [SystemLongPress.init] for the same reason.
  @visibleForTesting
  static void injectForTest(dynamic event) => _handleEvent(event);

  /// Test-only: resets the cached signal AND tears down any subscription
  /// [startListeningForTest] started, so tests don't leak state — or a
  /// stale subscription tied to a previous test's now-torn-down mock
  /// `EventChannel` handler — into each other through these static fields.
  /// Mirrors [ScreenSecurity.resetForTest]/[ProximityWakeLock.resetForTest];
  /// `.ignore()` on the cancel Future (rather than awaiting it, which would
  /// make every test's `setUp` async for no other reason) is the standard
  /// way to silence Dart's "unhandled Future" reporting for a fire-and-
  /// forget cleanup call whose result nothing needs to react to.
  @visibleForTesting
  static void resetForTest() {
    _sub?.cancel().ignore();
    _sub = null;
    _last = FoldSignal.none;
  }
}
