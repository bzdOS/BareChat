// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-MEDIA-071: a video note is shown as a circle that plays inline; a
// video without the flag keeps today's rendering.
import 'dart:async';

import 'package:barechat/barechat/ui/generated/keys.g.dart' show ChatKeys;
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/widgets/message_bubble.dart';
import 'package:barechat/barechat/ui/widgets/video_note_bubble.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'support/glyph_finder.dart';
import 'support/fake_attachments.dart';

class _FakeVideo extends VideoPlayerPlatform {
  final calls = <String>[];
  final _streams = <int, StreamController<VideoEvent>>{};
  int _next = 0;
  bool _playing = false;

  @override
  Future<void> init() async {}
  @override
  Future<int?> createWithOptions(VideoCreationOptions options) async {
    final id = _next++;
    final s = StreamController<VideoEvent>();
    _streams[id] = s;
    scheduleMicrotask(
      () => s.add(
        VideoEvent(
          eventType: VideoEventType.initialized,
          size: const Size(640, 480),
          duration: const Duration(seconds: 10),
        ),
      ),
    );
    return id;
  }

  @override
  Stream<VideoEvent> videoEventsFor(int id) => _streams[id]!.stream;
  @override
  Future<void> setPreventsDisplaySleepDuringVideoPlayback(
    int i,
    bool b,
  ) async {}
  @override
  Future<void> setLooping(int i, bool l) async {}
  @override
  Future<void> setVolume(int i, double v) async => calls.add('volume:$v');
  @override
  Future<void> play(int i) async {
    _playing = true;
    calls.add('play');
  }

  @override
  Future<void> pause(int i) async {
    _playing = false;
    calls.add('pause');
  }

  @override
  Future<void> seekTo(int i, Duration p) async {}
  @override
  Future<Duration> getPosition(int i) async =>
      _playing ? const Duration(seconds: 5) : Duration.zero;
  @override
  Future<void> setPlaybackSpeed(int i, double s) async {}
  @override
  Widget buildViewWithOptions(VideoViewOptions o) => const SizedBox();
  @override
  Future<void> dispose(int i) async => calls.add('dispose');
}

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await BareChatBackend().init();
    await initializeDateFormatting();
  });

  Widget bubble({required bool note}) {
    final e = BCEvent(
      r'$v1',
      senderId: '@alice:example.org',
      senderName: 'Alice',
      body: 'video-note.mp4',
      messageType: 'm.video',
      eventType: 'm.room.message',
      content: {
        'msgtype': 'm.video',
        'url': 'mxc://example.org/v',
        if (note) 'org.barechat.video_note': true,
        'info': {'w': 480, 'h': 480, 'duration': 4000},
      },
      originServerTs: DateTime.now().millisecondsSinceEpoch,
    );
    return MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: BCMessageBubble(
            event: e,
            roomId: '!r:example.org',
            outgoing: false,
            canRedactOthers: false,
            reactions: const [],
            resolveMxc: (s) => 'http://example.org/$s',
            autoLoadImage: true,
            onReact: (_) {},
            onDelete: () {},
          ),
        ),
      ),
    );
  }

  final oldCard = find.byWidgetPredicate(
    (w) =>
        w is Tooltip &&
        RegExp(r'^(Play|Open) video').hasMatch(w.message ?? ''),
  );

  // covers: REQ-MEDIA-071
  testWidgets('flagged m.video renders the circle, not the old video card', (
    tester,
  ) async {
    await tester.pumpWidget(bubble(note: true));
    await tester.pump();
    expect(find.byType(VideoNoteBubble), findsOneWidget);
    expect(find.byType(ClipOval), findsOneWidget);
    expect(
      tester.getSize(find.byKey(ChatKeys.videoNoteBubble)).width,
      videoNoteDiameter,
    );
    expect(find.text('0:04'), findsOneWidget);
    expect(oldCard, findsNothing);
  });

  testWidgets('m.video without the flag keeps the old video card', (
    tester,
  ) async {
    await tester.pumpWidget(bubble(note: false));
    await tester.pump();
    expect(find.byType(VideoNoteBubble), findsNothing);
    expect(oldCard, findsOneWidget);
  });

  testWidgets('tap plays with sound, second tap pauses', (tester) async {
    FakeAttachments();
    final fake = _FakeVideo();
    VideoPlayerPlatform.instance = fake;
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Center(
            child: VideoNoteBubble(
              videoFile: {'url': 'mxc://example.com/v'}, jobId: 'v',
              durationSeconds: 10,
            ),
          ),
        ),
      ),
    );
    final circle = find.byKey(ChatKeys.videoNoteBubble);
    await tester.tap(circle);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(fake.calls, contains('play'));
    expect(findGlyph(BCIcons.playCircle), findsNothing);
    await tester.tap(circle);
    await tester.pump(const Duration(milliseconds: 50));
    expect(fake.calls.last, 'pause');
    // Unmount to stop the controller's position poll timer.
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    expect(fake.calls, contains('dispose'));
    expect(fake.calls, contains('volume:1.0'));
  });
}
