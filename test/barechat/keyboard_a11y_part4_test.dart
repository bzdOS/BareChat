// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-THEME-019 (issue #3120): part of the broader "web app can be fully
// operated using only the keyboard" sweep. This pass's own scope: 10 named
// files re-audited fresh for bare `GestureDetector` call sites (13 total —
// see requirements/audit/ui_theme.xml's REQ-THEME-019 entry for the full
// breakdown). Only 4 of the 13 were genuine tap-to-activate controls that
// could be safely converted to the established `Semantics(button: true)` >
// `Material` > `InkWell` pattern without changing real behavior; the other
// 9 are documented, in-place exceptions (pointer-only drag/long-press
// gestures, or sites already covered by an equivalent keyboard-reachable
// affordance) — see each file's own REQ-THEME-019 comment at its site.
//
// This file drives real keyboard-event simulation (via flutter_test's
// standard focus-traversal + key-event APIs) against the 4 real, unmodified
// production widgets that were actually converted this pass, proving each
// is reachable via Tab and activatable via Enter/Space — not just that it
// builds.
import 'dart:async';

import 'package:barechat/barechat/ui/story_viewer.dart';
import 'package:barechat/barechat/ui/video_preview.dart';
import 'package:barechat/barechat/ui/widgets/stories_bar.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

// --- Shared Tab-traversal helpers (same pattern as
// room_settings_keyboard_test.dart / message_bubble_keyboard_test.dart —
// each keyboard test file in this suite keeps its own copy rather than a
// shared utility). ---------------------------------------------------------

bool _primaryFocusIsWithin(Finder subtreeRoot) {
  final primaryContext = FocusManager.instance.primaryFocus?.context;
  if (primaryContext == null) return false;
  return find
      .descendant(
        of: subtreeRoot,
        matching: find.byElementPredicate((e) => e == primaryContext),
      )
      .evaluate()
      .isNotEmpty;
}

Future<bool> _tabUntilFocusedWithin(
  WidgetTester tester,
  Finder subtreeRoot, {
  int maxTabs = 40,
}) async {
  for (var i = 0; i < maxTabs; i++) {
    if (_primaryFocusIsWithin(subtreeRoot)) return true;
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
  }
  return _primaryFocusIsWithin(subtreeRoot);
}

// --- story_viewer.dart's reply affordance (_buildReplyAffordance) --------

Map<String, dynamic> _fakeFile() => {
  'url': 'mxc://localhost/abc123',
  'key': {
    'kty': 'oct',
    'key_ops': ['encrypt', 'decrypt'],
    'alg': 'A256CTR',
    'k': 'x',
    'ext': true,
  },
  'iv': 'x',
  'hashes': {'sha256': 'x'},
  'v': 'v2',
};

Map<String, dynamic> _fakeImageItem(String eventId) => {
  'event_id': eventId,
  'sender': '@a:x',
  'ts': 1000,
  'story_media_msgtype': 'm.image',
  'file': _fakeFile(),
  'info': {'mimetype': 'image/png', 'w': 1080, 'h': 1920},
};

/// Flushes the async items-loader continuation and the setState/rebuild it
/// triggers — same helper as story_viewer_test.dart's own `settleLoad`.
Future<void> _settleLoad(WidgetTester tester) async {
  // Nonzero-duration pump FIRST: L10n's generated delegate uses deferred
  // (`loadLibrary()`) per-locale imports, whose completion is timer-based
  // — a bare `pump()` (zero elapsed fake time) never lets that timer fire,
  // so nothing under `Localizations` (including a screen calling
  // `L10n.of(context)`) mounts on the very first settle.
  await tester.pump(const Duration(milliseconds: 100));
  await tester.pump();
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 5));
}

// --- video_preview.dart's fullscreen toggle-controls tap ------------------

/// Minimal fake covering exactly the platform calls BCVideoPreview's flow
/// makes, mirroring video_preview_test.dart's own `_FakeVideoPlayerPlatform`
/// without depending on that file's private class.
class _FakeVideoPlayerPlatform extends VideoPlayerPlatform {
  int _nextId = 0;
  final _streams = <int, StreamController<VideoEvent>>{};

  @override
  Future<void> init() async {}

  @override
  Future<int?> createWithOptions(VideoCreationOptions options) async {
    final id = _nextId++;
    final stream = StreamController<VideoEvent>();
    _streams[id] = stream;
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
  Future<void> play(int playerId) async {}

  @override
  Future<void> pause(int playerId) async {}

  @override
  Future<void> seekTo(int playerId, Duration position) async {}

  @override
  Future<Duration> getPosition(int playerId) async => Duration.zero;

  @override
  Future<void> setPlaybackSpeed(int playerId, double speed) async {}

  @override
  Widget buildViewWithOptions(VideoViewOptions options) => const SizedBox();

  @override
  Future<void> dispose(int playerId) async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // covers: REQ-THEME-019
  group('REQ-THEME-019: real StoryViewerScreen — reply affordance', () {
    testWidgets('reachable via Tab and activatable via Space, calls onReply', (
      tester,
    ) async {
      var replied = false;
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: StoryViewerScreen(
            authors: const [
              StoryAuthor(
                roomId: '!r1:x',
                userId: '@a:x',
                displayName: 'Alice',
              ),
            ],
            initialIndex: 0,
            imageDuration: const Duration(seconds: 30),
            itemsLoader: (roomId) async => [_fakeImageItem('e1')],
            onMarkSeen: (roomId, eventId) async {},
            onReply: () => replied = true,
          ),
        ),
      );
      await _settleLoad(tester);

      final target = find.bySemanticsLabel('Reply to story');
      expect(target, findsOneWidget);
      final reached = await _tabUntilFocusedWithin(tester, target);
      expect(
        reached,
        isTrue,
        reason:
            'a GestureDetector-based reply affordance would never accept focus',
      );

      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pump();
      expect(replied, isTrue);
    });

    testWidgets('activatable via Enter too', (tester) async {
      var replied = false;
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: StoryViewerScreen(
            authors: const [
              StoryAuthor(
                roomId: '!r1:x',
                userId: '@a:x',
                displayName: 'Alice',
              ),
            ],
            initialIndex: 0,
            imageDuration: const Duration(seconds: 30),
            itemsLoader: (roomId) async => [_fakeImageItem('e1')],
            onMarkSeen: (roomId, eventId) async {},
            onReply: () => replied = true,
          ),
        ),
      );
      await _settleLoad(tester);

      final target = find.bySemanticsLabel('Reply to story');
      expect(await _tabUntilFocusedWithin(tester, target), isTrue);

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(replied, isTrue);
    });
  });

  // covers: REQ-THEME-019
  group('REQ-THEME-019: real StoriesBar — avatar tap-to-open', () {
    testWidgets(
      'reachable via Tab and activatable via Enter, calls onOpenAuthor',
      (tester) async {
        List<StoryAuthor>? gotAuthors;
        int? gotIndex;
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            home: Scaffold(
              body: StoriesBar(
                onOpenAuthor: (context, authors, index) {
                  gotAuthors = authors;
                  gotIndex = index;
                },
                feedLoader: () async => [
                  {
                    'room_id': '!r1:x',
                    'user_id': '@a:x',
                    'display_name': 'Alice',
                    'avatar_url': null,
                    'latest_ts': 1000,
                    'has_unseen': true,
                  },
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final target = find.bySemanticsLabel('Alice, new story');
        expect(target, findsOneWidget);
        final reached = await _tabUntilFocusedWithin(tester, target);
        expect(
          reached,
          isTrue,
          reason:
              'a GestureDetector-based avatar slot would never accept focus',
        );

        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();
        expect(gotAuthors?.length, 1);
        expect(gotIndex, 0);
      },
    );
  });

  // covers: REQ-THEME-019
  group('REQ-THEME-019: real StoriesBar — add-your-story slot', () {
    testWidgets(
      'reachable via Tab and activatable via Space, calls onAddStory',
      (tester) async {
        var addTapped = false;
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            home: Scaffold(
              body: StoriesBar(
                onAddStory: () => addTapped = true,
                feedLoader: () async => [
                  {
                    'room_id': '!r1:x',
                    'user_id': '@a:x',
                    'display_name': 'Alice',
                    'avatar_url': null,
                    'latest_ts': 1000,
                    'has_unseen': true,
                  },
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final target = find.bySemanticsLabel('Add your story');
        expect(target, findsOneWidget);
        final reached = await _tabUntilFocusedWithin(tester, target);
        expect(
          reached,
          isTrue,
          reason:
              'a GestureDetector-based add-story slot would never accept focus',
        );

        await tester.sendKeyEvent(LogicalKeyboardKey.space);
        await tester.pump();
        expect(addTapped, isTrue);
      },
    );
  });

  // covers: REQ-THEME-019
  group('REQ-THEME-019: real BCVideoPreview — toggle playback controls', () {
    late _FakeVideoPlayerPlatform fake;

    setUp(() {
      fake = _FakeVideoPlayerPlatform();
      VideoPlayerPlatform.instance = fake;
    });

    testWidgets(
      'reachable via Tab and activatable via Space, toggles the chrome',
      (tester) async {
        await tester.pumpWidget(
          const MaterialApp(
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            home: BCVideoPreview(videoUrl: 'https://example.com/v.mp4'),
          ),
        );
        await tester.pumpAndSettle();

        // After the fake player finishes "initializing", the chrome should be
        // hidden (showChrome == _controlsVisible || _initializing || _errored,
        // and none of those are true yet).
        var opacities = tester
            .widgetList<AnimatedOpacity>(find.byType(AnimatedOpacity))
            .toList();
        expect(opacities, isNotEmpty);
        for (final o in opacities) {
          expect(
            o.opacity,
            0,
            reason: 'chrome should start hidden once the video is ready',
          );
        }

        final target = find.bySemanticsLabel(
          'Show or hide video playback controls',
        );
        expect(target, findsOneWidget);
        final reached = await _tabUntilFocusedWithin(tester, target);
        expect(
          reached,
          isTrue,
          reason:
              'a GestureDetector-based full-screen tap target would never accept focus',
        );

        await tester.sendKeyEvent(LogicalKeyboardKey.space);
        await tester.pump();

        opacities = tester
            .widgetList<AnimatedOpacity>(find.byType(AnimatedOpacity))
            .toList();
        for (final o in opacities) {
          expect(
            o.opacity,
            1,
            reason:
                'Space-activating the focused video area must toggle the same '
                '_toggleControls the mouse/touch tap already did',
          );
        }
      },
    );

    testWidgets(
      'activatable via Enter too, and toggles back off on a second activation',
      (tester) async {
        await tester.pumpWidget(
          const MaterialApp(
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            home: BCVideoPreview(videoUrl: 'https://example.com/v.mp4'),
          ),
        );
        await tester.pumpAndSettle();

        final target = find.bySemanticsLabel(
          'Show or hide video playback controls',
        );
        expect(await _tabUntilFocusedWithin(tester, target), isTrue);

        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();
        var opacities = tester
            .widgetList<AnimatedOpacity>(find.byType(AnimatedOpacity))
            .toList();
        for (final o in opacities) {
          expect(o.opacity, 1);
        }

        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();
        opacities = tester
            .widgetList<AnimatedOpacity>(find.byType(AnimatedOpacity))
            .toList();
        for (final o in opacities) {
          expect(
            o.opacity,
            0,
            reason:
                'a second Enter activation must toggle the chrome back off, proving this '
                'is the real _toggleControls boolean flip, not a one-shot reveal',
          );
        }
      },
    );
  });
}
