// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-PLAT-024 (FC #959, "iOS - Huge battery usage and performance
// degradation"): "Playing media does not leave the app consuming CPU/battery
// after playback stops." A prior static-code audit pass left this VERDICT=
// "partial" on the premise that BareChat had no in-app video decoder at all
// (video played via `launchUrl` in the OS's own player), so the requirement
// was moot rather than satisfied. That premise is now stale: lib/barechat/
// ui/video_preview.dart (BCVideoPreview, added for REQ-MEDIA-009/010/011/
// 018/019, a separate requirement block) is a real in-app `video_player`-
// backed fullscreen player reachable from a message bubble's video tap
// (message_bubble.dart's `_openVideoFullscreen`), so the battery-drain
// question is now actually live and testable.
//
// This test drives the real `BCVideoPreview` widget (not a reimplementation)
// against a fake `VideoPlayerPlatform` — the same seam the `video_player`
// package's own test suite uses (see video_player-2.13.0/test/
// video_player_test.dart's `FakeVideoPlayerPlatform`) — and proves two
// concrete, previously-unverified claims:
//
//  1. Stopping playback by leaving the screen (popping the route, which
//     Flutter's normal widget-disposal calls BCVideoPreview.dispose() for)
//     actually releases the native player: `VideoPlayerController.dispose()`
//     is called, which reaches `VideoPlayerPlatform.dispose(playerId)`.
//  2. Backgrounding the app while a video is playing pauses it rather than
//     leaving it decoding off-screen. BareChat's own code doesn't implement
//     this itself — it relies on `video_player`'s built-in
//     `_VideoAppLifeCycleObserver`, which is active by default and only
//     disabled if the app passes `VideoPlayerOptions(allowBackgroundPlayback:
//     true)` (grepped lib/ for `allowBackgroundPlayback`/`VideoPlayerOptions(`:
//     zero hits — BareChat never opts out). This test verifies that reliance
//     is actually true of the pinned `video_player: ^2.13.0` version, rather
//     than assumed from reading the dependency's source.
import 'dart:async';

import 'package:barechat/barechat/ui/video_preview.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';
import 'support/fake_attachments.dart';

/// Minimal fake covering exactly the platform calls BCVideoPreview's flow
/// makes (create -> initialize -> play -> [pause on background] -> dispose),
/// mirroring the shape of video_player's own `FakeVideoPlayerPlatform` test
/// double without depending on that package's test-only sources.
class _FakeVideoPlayerPlatform extends VideoPlayerPlatform {
  final calls = <String>[];
  final _streams = <int, StreamController<VideoEvent>>{};
  int _nextId = 0;

  @override
  Future<void> init() async {}

  @override
  Future<int?> createWithOptions(VideoCreationOptions options) async {
    calls.add('create');
    final id = _nextId++;
    final stream = StreamController<VideoEvent>();
    _streams[id] = stream;
    // Fire the "initialized" event on the next microtask, same as a real
    // platform would asynchronously report readiness.
    scheduleMicrotask(() {
      stream.add(
        VideoEvent(
          eventType: VideoEventType.initialized,
          size: const Size(320, 240),
          duration: const Duration(seconds: 30),
        ),
      );
    });
    return id;
  }

  @override
  Stream<VideoEvent> videoEventsFor(int playerId) => _streams[playerId]!.stream;

  @override
  Future<void> setPreventsDisplaySleepDuringVideoPlayback(
    int playerId,
    bool _,
  ) async {}

  @override
  Future<void> setLooping(int playerId, bool looping) async {}

  @override
  Future<void> setVolume(int playerId, double volume) async {}

  @override
  Future<void> play(int playerId) async => calls.add('play');

  @override
  Future<void> pause(int playerId) async => calls.add('pause');

  @override
  Future<void> seekTo(int playerId, Duration position) async {}

  @override
  Future<Duration> getPosition(int playerId) async => Duration.zero;

  @override
  Future<void> setPlaybackSpeed(int playerId, double speed) async {}

  @override
  Widget buildViewWithOptions(VideoViewOptions options) => const SizedBox();

  @override
  Future<void> dispose(int playerId) async => calls.add('dispose');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _FakeVideoPlayerPlatform fake;

  setUp(() {
    fake = _FakeVideoPlayerPlatform();
    VideoPlayerPlatform.instance = fake;
  });

  /// Sends a real `flutter/lifecycle` platform message, exactly as
  /// test/barechat/chat_list_layout_lifecycle_test.dart already does for the
  /// same reason: exercising the identical code path a real OS-driven
  /// backgrounding/foregrounding uses, not a protected binding method.
  Future<void> setLifecycleState(
    WidgetTester tester,
    AppLifecycleState state,
  ) async {
    final byteData = const StringCodec().encodeMessage(
      'AppLifecycleState.${state.name}',
    );
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      'flutter/lifecycle',
      byteData,
      (_) {},
    );
  }

  // covers: REQ-MEDIA-010
  // covers: REQ-PLAT-024
  testWidgets('REQ-PLAT-024: leaving the video screen disposes the player', (
    tester,
  ) async {
    FakeAttachments();
    final navigatorKey = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        navigatorKey: navigatorKey,
        home: const Center(child: Text('room')),
      ),
    );
    // Nonzero-duration pump: L10n's generated delegate uses deferred
    // (`loadLibrary()`) per-locale imports, whose completion is
    // timer-based — `navigatorKey.currentState` is null until
    // Localizations resolves and the Navigator actually mounts.
    await tester.pump(const Duration(milliseconds: 100));

    navigatorKey.currentState!.push(
      MaterialPageRoute(
        builder: (_) =>
            const BCVideoPreview(videoFile: {'url': 'mxc://example.com/v'}, jobId: 'v'),
      ),
    );
    await tester.pumpAndSettle();

    expect(fake.calls, contains('create'));
    expect(fake.calls, contains('play'));
    expect(fake.calls, isNot(contains('dispose')));

    // Leave the screen the same way a real user would — the widget's own doc
    // comment notes there is deliberately no PopScope, so both the back
    // button and the system back gesture just pop this route, which is what
    // must actually stop the decoder. Popping via the Navigator directly
    // (rather than tapping the on-screen back button, which this widget
    // keeps behind an IgnorePointer until the video area is first tapped to
    // reveal its chrome — FC #1824) exercises exactly that "just pops"
    // contract without coupling this test to the controls-visibility gesture.
    // Popping (and settling the resulting transition) is wrapped in
    // runAsync() because BCVideoPreview.dispose() fires off
    // VideoPlayerController.dispose() without awaiting it — and that
    // Future's internal StreamSubscription.cancel() genuinely does not
    // resolve under fake_async's virtual clock (confirmed empirically: it
    // stays pending across 10+ plain tester.pump() calls, including with a
    // 1-second elapse each, and only resolves once the test's FakeAsync zone
    // itself unwinds). This is not special-cased for this test: video_player's
    // OWN test suite (video_player-2.13.0/test/video_player_test.dart) always
    // wraps every `controller.dispose()` call in `tester.runAsync(...)` for
    // exactly this reason.
    await tester.runAsync(() async {
      navigatorKey.currentState!.pop();
      await tester.pumpAndSettle();
    });

    expect(
      fake.calls,
      contains('dispose'),
      reason:
          'BCVideoPreview.dispose() must dispose its VideoPlayerController so '
          'the native decoder actually stops when the user leaves the video '
          'screen, rather than continuing to run in a disposed widget.',
    );
  });

  // covers: REQ-PLAT-024
  testWidgets(
    'REQ-PLAT-024: backgrounding the app pauses an in-progress video',
    (tester) async {
      FakeAttachments();
      await tester.pumpWidget(
        const MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: BCVideoPreview(videoFile: {'url': 'mxc://example.com/v'}, jobId: 'v'),
        ),
      );
      // Nonzero-duration pump up front: L10n's generated delegate uses
      // deferred (`loadLibrary()`) per-locale imports, whose completion is
      // timer-based — a bare first frame can leave `Localizations`
      // resolving only some of its delegates before the first rebuild, so
      // `L10n.of(context)` inside BCVideoPreview null-checks.
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pumpAndSettle();

      expect(fake.calls, contains('play'));
      fake.calls.clear();

      // Simulate the OS backgrounding the app (Home button / app switcher)
      // while the video is playing.
      await setLifecycleState(tester, AppLifecycleState.paused);
      await tester.pump();

      expect(
        fake.calls,
        contains('pause'),
        reason:
            'video_player only auto-pauses on backgrounding when '
            'VideoPlayerOptions.allowBackgroundPlayback is left at its default '
            '(false) — this pins that BareChat never opts out of that, so a '
            'video does not keep decoding/draining battery off-screen.',
      );
      expect(fake.calls, isNot(contains('dispose')));

      // And resuming brings playback back, proving this is a real pause/resume
      // pair, not an accidental full stop.
      fake.calls.clear();
      await setLifecycleState(tester, AppLifecycleState.resumed);
      await tester.pump();
      expect(fake.calls, contains('play'));

      // Unmount before the test ends so BCVideoPreview.dispose() cancels the
      // VideoPlayerController's internal position-polling timer — otherwise
      // the test binding's own end-of-test invariant check ("a Timer is still
      // pending after the widget tree was disposed") fails, unrelated to what
      // this test is actually verifying.
      await tester.pumpWidget(const SizedBox());
    },
  );

  // covers: REQ-PLAT-038
  group('REQ-PLAT-038: chrome fades honor the reduce-motion preference', () {
    // The top bar (back button) and bottom bar (play/pause/seek/speed)
    // chrome each fade in/out via their own AnimatedOpacity, purely
    // decorative — IgnorePointer gates their actual hit-testing on the
    // same boolean directly, not on the fade having finished, so
    // collapsing the duration to zero under reduce-motion only changes
    // how it looks, not the controls' behavior. One of the
    // Animated*/AnimationController widgets this requirement's own audit
    // gap named as still unaudited, alongside story_viewer.dart's (left
    // deliberately unfixed there — see that file's comment — because
    // those drive functional auto-advance timing, not decoration).
    testWidgets(
      'motion enabled: both chrome AnimatedOpacity fades carry the normal 200ms duration',
      (tester) async {
        FakeAttachments();
        await tester.pumpWidget(
          const MaterialApp(
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            home: BCVideoPreview(videoFile: {'url': 'mxc://example.com/v'}, jobId: 'v'),
          ),
        );
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pumpAndSettle();

        final opacities = tester
            .widgetList<AnimatedOpacity>(find.byType(AnimatedOpacity))
            .toList();
        expect(
          opacities.length,
          2,
          reason:
              'top bar + bottom bar chrome fades should both be mounted '
              'once the fake player has finished initializing',
        );
        for (final o in opacities) {
          expect(o.duration, const Duration(milliseconds: 200));
        }
      },
    );

    testWidgets(
      'reduce motion on: both chrome AnimatedOpacity fades collapse to zero duration',
      (tester) async {
        FakeAttachments();
        await tester.pumpWidget(
          const MediaQuery(
            data: MediaQueryData(disableAnimations: true),
            child: MaterialApp(
              localizationsDelegates: L10n.localizationsDelegates,
              supportedLocales: L10n.supportedLocales,
              home: BCVideoPreview(videoFile: {'url': 'mxc://example.com/v'}, jobId: 'v'),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pumpAndSettle();

        final opacities = tester
            .widgetList<AnimatedOpacity>(find.byType(AnimatedOpacity))
            .toList();
        expect(opacities.length, 2);
        for (final o in opacities) {
          expect(o.duration, Duration.zero);
        }
      },
    );
  });

  // REQ-PLAT-033 (tablet layout follow-up sweep): the top/bottom chrome bars
  // (back button, play/pause/seek/speed) had no dedicated check at
  // tablet-class widths, including a short-and-wide landscape shape a real
  // tablet in landscape often uses.
  // covers: REQ-PLAT-033
  group('REQ-PLAT-033: tablet-width layout', () {
    for (final size in const [Size(768, 1024), Size(1024, 600)]) {
      testWidgets(
        'renders with no overflow at ${size.width.toInt()}x${size.height.toInt()}',
        (tester) async {
          FakeAttachments();
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          await tester.pumpWidget(
            const MaterialApp(
              localizationsDelegates: L10n.localizationsDelegates,
              supportedLocales: L10n.supportedLocales,
              home: BCVideoPreview(videoFile: {'url': 'mxc://example.com/v'}, jobId: 'v'),
            ),
          );
          await tester.pump(const Duration(milliseconds: 100));
          await tester.pumpAndSettle();

          expect(find.byType(BCVideoPreview), findsOneWidget);
          expect(tester.takeException(), isNull);

          // Unmount before the test ends — see the dedicated dispose test
          // above for why (a pending position-polling Timer otherwise fails
          // the test binding's own end-of-test invariant check).
          await tester.pumpWidget(const SizedBox());
        },
      );
    }
  });
}
