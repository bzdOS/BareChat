import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';
import 'package:barechat/barechat/ui/video_preview.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'support/glyph_finder.dart';
import 'support/fake_attachments.dart';

class _FailingVideoPlayerPlatform extends VideoPlayerPlatform {
  @override
  Future<int?> create(DataSource dataSource) async => 0;

  @override
  Future<int?> createWithOptions(VideoCreationOptions options) async => 0;

  @override
  Stream<VideoEvent> videoEventsFor(int playerId) => Stream<VideoEvent>.error(
    PlatformException(code: 'VideoError', message: 'boom'),
  );

  @override
  Future<void> init() async {}

  @override
  Future<void> setLooping(int playerId, bool looping) async {}

  @override
  Future<void> play(int playerId) async {}

  @override
  Future<void> pause(int playerId) async {}

  @override
  Future<void> setVolume(int playerId, double volume) async {}

  @override
  Future<void> seekTo(int playerId, Duration position) async {}

  @override
  Future<void> setPlaybackSpeed(int playerId, double speed) async {}

  @override
  Future<Duration> getPosition(int playerId) async => Duration.zero;

  Future<void> mixWithOthers(bool otherAudioAllowed) async {}

  @override
  Future<void> dispose(int playerId) async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    VideoPlayerPlatform.instance = _FailingVideoPlayerPlatform();
  });

  testWidgets('BCVideoPreview shows error state when initialize fails', (
    tester,
  ) async {
    FakeAttachments();
    final logs = <String>[];
    final orig = debugPrint;
    debugPrint = (message, {wrapWidth}) {
      if (message != null) logs.add(message);
    };
    addTearDown(() => debugPrint = orig);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: const Scaffold(
          body: BCVideoPreview(videoFile: {'url': 'mxc://example.com/v'}, jobId: 'v'),
        ),
      ),
    );
    await tester.pump(const Duration(seconds: 2));
    await tester.pump(const Duration(seconds: 2));
    expect(findGlyph(BCIcons.alert), findsOneWidget);
    debugPrint = orig;
    expect(
      logs.any((m) => m.contains('BCVideoPreview: initialize failed')),
      isTrue,
    );
  });
}
