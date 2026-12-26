// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
// covers: REQ-MEDIA-019
//
// REQ-MEDIA-019: "playback controls (play, pause, timeline) are hidden
// initially and appear only on tap"
//
// Drives the real BCVideoPreview widget against a fake VideoPlayerPlatform.
// Verifies the two core claims:
//  C1: bottom-bar controls (Slider, play/pause) are not tappable until tap
//  C2: tapping the video area reveals them (IgnorePointer lifts)
import 'dart:async';

import 'package:barechat/barechat/ui/video_preview.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';
import 'support/fake_attachments.dart';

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

  // covers: REQ-MEDIA-019 C1
  testWidgets('controls are not tappable before the user taps the video area', (
    tester,
  ) async {
    FakeAttachments();
    await tester.pumpWidget(
      const MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: BCVideoPreview(videoFile: {'url': 'mxc://example.com/v'}, jobId: 'v'),
      ),
    );
    await tester.pumpAndSettle();

    // The bottom-bar IgnorePointer should be ignoring (controls hidden).
    final ignorePointers = tester
        .widgetList<IgnorePointer>(find.byType(IgnorePointer))
        .toList();
    // There are two IgnorePointer widgets: top bar (back) and bottom bar (controls).
    // The bottom bar's IgnorePointer should have ignoring: true initially.
    final bottomBarIgnore = ignorePointers.last; // bottom bar is last in tree
    expect(
      bottomBarIgnore.ignoring,
      isTrue,
      reason: 'play/pause/seek controls must be IgnorePointer-hidden initially',
    );

    // Unmount to avoid pending timer leak.
    await tester.pumpWidget(const SizedBox());
  });

  // covers: REQ-MEDIA-019 C2
  testWidgets('tapping the video area reveals controls', (tester) async {
    FakeAttachments();
    await tester.pumpWidget(
      const MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: BCVideoPreview(videoFile: {'url': 'mxc://example.com/v'}, jobId: 'v'),
      ),
    );
    await tester.pumpAndSettle();

    // Tap the video area (the whole body is the InkWell).
    await tester.tap(find.byType(BCVideoPreview));
    await tester.pump(); // let AnimatedOpacity start

    // Now the bottom-bar IgnorePointer should have ignoring: false.
    final ignorePointers = tester
        .widgetList<IgnorePointer>(find.byType(IgnorePointer))
        .toList();
    final bottomBarIgnore = ignorePointers.last;
    expect(
      bottomBarIgnore.ignoring,
      isFalse,
      reason: 'controls must become tappable after tapping the video',
    );

    // A second tap should hide them again.
    await tester.tap(find.byType(BCVideoPreview));
    await tester.pump();
    final bottomBarIgnore2 = tester
        .widgetList<IgnorePointer>(find.byType(IgnorePointer))
        .toList()
        .last;
    expect(
      bottomBarIgnore2.ignoring,
      isTrue,
      reason: 'second tap must re-hide controls',
    );

    // Unmount to avoid pending timer leak.
    await tester.pumpWidget(const SizedBox());
  });
}
