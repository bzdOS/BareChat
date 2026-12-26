// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// An attachment sent without encryption, on a server that answers 401 to a
// request without the token: a player has no token, so it plays the file the
// core fetched. The players here refuse every address, as that server would.
import 'dart:async';

import 'package:audioplayers_platform_interface/audioplayers_platform_interface.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/features/safe_file_name.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart' show ChatKeys;
import 'package:barechat/barechat/ui/media_library.dart';
import 'package:barechat/barechat/ui/widgets/bubble/audio_player.dart';
import 'package:barechat/barechat/ui/widgets/message_bubble.dart';
import 'package:barechat/config/routes.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

import 'support/fake_attachments.dart';

/// What a player was given and played, or was refused by the server.
final _played = <String>[];
final _refused = <String>[];

void _open(String source, {required bool isFile}) {
  if (!isFile) {
    _refused.add(source);
    throw StateError('401 M_MISSING_TOKEN');
  }
  _played.add(source);
}

class _Video extends VideoPlayerPlatform {
  final _streams = <int, StreamController<VideoEvent>>{};
  int _next = 0;

  @override
  Future<void> init() async {}

  @override
  Future<int?> createWithOptions(VideoCreationOptions options) async {
    final source = options.dataSource;
    _open(source.uri!, isFile: source.sourceType == DataSourceType.file);
    final id = _next++;
    final events = _streams[id] = StreamController<VideoEvent>();
    scheduleMicrotask(
      () => events.add(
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
  Future<Duration> getPosition(int id) async => Duration.zero;
  @override
  Widget buildViewWithOptions(VideoViewOptions o) => const SizedBox();
  @override
  Future<void> setPreventsDisplaySleepDuringVideoPlayback(int i, bool b) async {}
  @override
  Future<void> setLooping(int i, bool l) async {}
  @override
  Future<void> setVolume(int i, double v) async {}
  @override
  Future<void> play(int i) async {}
  @override
  Future<void> pause(int i) async {}
  @override
  Future<void> seekTo(int i, Duration p) async {}
  @override
  Future<void> setPlaybackSpeed(int i, double s) async {}
  @override
  Future<void> dispose(int i) async {}
}

class _Audio extends AudioplayersPlatformInterface {
  final _events = StreamController<AudioEvent>.broadcast();

  @override
  Future<void> setSourceUrl(
    String playerId,
    String url, {
    String? mimeType,
    bool? isLocal,
  }) async {
    _open(url, isFile: isLocal ?? false);
    scheduleMicrotask(
      () => _events.add(
        const AudioEvent(
          eventType: AudioEventType.prepared,
          isPrepared: true,
        ),
      ),
    );
  }

  @override
  Stream<AudioEvent> getEventStream(String playerId) => _events.stream;
  @override
  Future<int?> getDuration(String playerId) async => null;
  @override
  Future<int?> getCurrentPosition(String playerId) async => null;
  @override
  dynamic noSuchMethod(Invocation invocation) => Future<void>.value();
}

class _GlobalAudio extends GlobalAudioplayersPlatformInterface {
  @override
  Stream<GlobalAudioEvent> getGlobalEventStream() =>
      const Stream<GlobalAudioEvent>.empty();
  @override
  dynamic noSuchMethod(Invocation invocation) => Future<void>.value();
}

BCEvent _event(String type, String mxc, [Map<String, Object?> more = const {}]) =>
    BCEvent(
      '\$$mxc',
      senderId: '@alice:example.org',
      senderName: 'Alice',
      body: 'attachment',
      messageType: type,
      eventType: 'm.room.message',
      content: {'msgtype': type, 'url': 'mxc://example.org/$mxc', ...more},
      originServerTs: DateTime.now().millisecondsSinceEpoch,
    );

Widget _app(Widget home) => MaterialApp(
  localizationsDelegates: L10n.localizationsDelegates,
  supportedLocales: L10n.supportedLocales,
  home: Scaffold(body: SingleChildScrollView(child: home)),
);

Widget _bubble(BCEvent event) => _app(
  BCMessageBubble(
    event: event,
    roomId: '!r:example.org',
    outgoing: false,
    canRedactOthers: false,
    reactions: const [],
    resolveMxc: (s) => 'https://example.org/needs-token',
    autoLoadImage: false,
    onReact: (_) {},
    onDelete: () {},
  ),
);

/// Lets the player's own futures and timers run, then unmounts it.
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _leave(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await _settle(tester);
}

void main() {
  setUpAll(initializeDateFormatting);

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    _played.clear();
    _refused.clear();
    VideoPlayerPlatform.instance = _Video();
    AudioplayersPlatformInterface.instance = _Audio();
    GlobalAudioplayersPlatformInterface.instance = _GlobalAudio();
  });

  testWidgets('a voice message plays from the fetched file', (tester) async {
    final backend = FakeAttachments();
    await tester.pumpWidget(
      _bubble(_event('m.audio', 'voice', {'org.matrix.msc3245.voice': {}})),
    );
    await _settle(tester);
    expect(backend.asked, isEmpty, reason: 'nothing is fetched before a tap');
    await tester.tap(
      find
          .descendant(
            of: find.byType(AudioMessagePlayer),
            matching: find.byType(IconButton),
          )
          .first,
    );
    await _settle(tester);
    expect(_refused, isEmpty);
    expect(_played.single, endsWith('.ogg'));
    expect(backend.asked, ['mxc://example.org/voice']);
    await _leave(tester);
  });

  testWidgets('a video note plays from the fetched file', (tester) async {
    final backend = FakeAttachments();
    await tester.pumpWidget(
      _bubble(_event('m.video', 'note', {'org.barechat.video_note': true})),
    );
    await _settle(tester);
    expect(backend.asked, isEmpty, reason: 'nothing is fetched before a tap');
    await tester.tap(find.byKey(ChatKeys.videoNoteBubble));
    await _settle(tester);
    expect(_refused, isEmpty);
    expect(_played.single, endsWith('.mp4'));
    expect(backend.asked, ['mxc://example.org/note']);
    await _leave(tester);
  });

  testWidgets('a video plays from the fetched file', (tester) async {
    final backend = FakeAttachments(history: [_event('m.video', 'video')]);
    final router = GoRouter(
      routes: [
        GoRoute(
          path: '/',
          builder: (_, _) => const BCMediaLibrary(roomId: '!r:example.org'),
        ),
        for (final r in AppRoutes.routes)
          if (r is GoRoute && r.path == '/bc/video') r,
      ],
    );
    await tester.pumpWidget(
      MaterialApp.router(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        routerConfig: router,
      ),
    );
    await _settle(tester);
    await tester.tap(find.byType(InkWell).last);
    await _settle(tester);
    expect(_refused, isEmpty);
    expect(_played.single, endsWith('.mp4'));
    expect(backend.asked, ['mxc://example.org/video']);
    await _leave(tester);
  });

  testWidgets('an encrypted audio is played under its type', (tester) async {
    final backend = FakeAttachments();
    await tester.pumpWidget(
      _bubble(
        _event('m.audio', 'sealed', {
          'url': null,
          'file': {'url': 'mxc://example.org/sealed', 'ext': 'exe'},
          'info': {'mimetype': 'audio/m4a'},
        }),
      ),
    );
    await _settle(tester);
    await tester.tap(
      find
          .descendant(
            of: find.byType(AudioMessagePlayer),
            matching: find.byType(IconButton),
          )
          .first,
    );
    await _settle(tester);
    expect(_played.single, endsWith('.m4a'));
    expect(backend.asked, ['mxc://example.org/sealed']);
    await _leave(tester);
  });

  test('a player is told the extension of the type, else of the kind', () {
    String? of(String msgtype, [String? mimetype]) => playerExtension({
      'msgtype': msgtype,
      'filename': 'evil.exe',
      if (mimetype != null) 'info': {'mimetype': mimetype},
    });

    expect(of('m.audio', 'audio/m4a'), 'm4a');
    expect(of('m.audio', 'audio/mp4'), 'm4a');
    expect(of('m.audio', 'audio/ogg; codecs=opus'), 'ogg');
    expect(of('m.video', 'video/mp4'), 'mp4');
    expect(of('m.video', 'video/webm'), 'webm');
    expect(of('m.video'), 'mp4');
    expect(of('m.audio'), 'mp3');
    expect(of('m.video', 'application/x-unknown'), isNull);
    expect(of('m.video', 'image/png'), isNull);
    expect(of('m.file', 'video/mp4'), isNull);
  });
}
