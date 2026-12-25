// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// A voice bubble must not create a native audioplayers player until the user
// acts on it: on Linux the first native create runs gst_init on the UI thread
// (a cold GStreamer registry means seconds of freeze).
import 'dart:async';
import 'dart:typed_data';

import 'package:audioplayers_platform_interface/audioplayers_platform_interface.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/widgets/message_bubble.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'support/glyph_finder.dart';

class _FakeGlobalAudioplayersPlatform
    extends GlobalAudioplayersPlatformInterface {
  @override
  Future<void> init() async {}
  @override
  Future<void> setGlobalAudioContext(AudioContext ctx) async {}
  @override
  Future<void> emitGlobalLog(String message) async {}
  @override
  Future<void> emitGlobalError(String code, String message) async {}
  @override
  Stream<GlobalAudioEvent> getGlobalEventStream() =>
      const Stream<GlobalAudioEvent>.empty();
}

class _RecordingPlatform extends AudioplayersPlatformInterface {
  final List<String> calls = <String>[];
  final Map<String, StreamController<AudioEvent>> _events =
      <String, StreamController<AudioEvent>>{};
  bool hangSeek = true;
  Completer<void>? _pendingSeek;

  @override
  Future<void> create(String playerId) async {
    calls.add('create:$playerId');
    _events[playerId] ??= StreamController<AudioEvent>.broadcast();
  }

  @override
  Future<void> dispose(String playerId) async {
    calls.add('dispose:$playerId');
    await _events[playerId]?.close();
  }

  @override
  Stream<AudioEvent> getEventStream(String playerId) {
    _events.putIfAbsent(playerId, StreamController<AudioEvent>.broadcast);
    return _events[playerId]!.stream;
  }

  void emit(String playerId, AudioEvent event) {
    _events[playerId]?.add(event);
  }

  @override
  Future<void> setSourceUrl(
    String playerId,
    String url, {
    bool? isLocal,
    String? mimeType,
  }) async {
    calls.add('setSourceUrl:$playerId');
    emit(
      playerId,
      const AudioEvent(eventType: AudioEventType.prepared, isPrepared: true),
    );
  }

  @override
  Future<void> resume(String playerId) async => calls.add('resume:$playerId');
  @override
  Future<void> pause(String playerId) async => calls.add('pause:$playerId');
  @override
  Future<void> stop(String playerId) async => calls.add('stop:$playerId');
  @override
  Future<void> release(String playerId) async => calls.add('release:$playerId');
  @override
  Future<void> setVolume(String playerId, double volume) async {}
  @override
  Future<void> setPlaybackRate(String playerId, double playbackRate) async {}
  @override
  Future<void> setReleaseMode(String playerId, ReleaseMode releaseMode) async {}
  @override
  Future<void> setPlayerMode(String playerId, PlayerMode playerMode) async {}
  @override
  Future<void> setBalance(String playerId, double balance) async {}
  @override
  Future<void> setAudioContext(String playerId, AudioContext ctx) async {}
  @override
  Future<int?> getDuration(String playerId) async => 10000;
  @override
  Future<int?> getCurrentPosition(String playerId) async => 0;
  @override
  Future<void> setSourceBytes(
    String playerId,
    Uint8List bytes, {
    String? mimeType,
  }) async {}
  @override
  Future<void> emitLog(String playerId, String message) async {}
  @override
  Future<void> emitError(String playerId, String code, String message) async {}

  @override
  Future<void> seek(String playerId, Duration position) {
    calls.add('seek:$playerId:${position.inMilliseconds}');
    if (hangSeek) {
      _pendingSeek = Completer<void>();
      return _pendingSeek!.future; // never completes, no seekComplete event
    }
    emit(playerId, const AudioEvent(eventType: AudioEventType.seekComplete));
    return Future<void>.value();
  }
}

BCEvent _voice(String id) => BCEvent(
  id,
  senderId: '@you:localhost',
  body: 'voice-message.ogg',
  messageType: 'm.audio',
  eventType: 'm.room.message',
  content: {
    'url': 'mxc://localhost/$id',
    'info': {'mimetype': 'audio/ogg', 'duration': 5000, 'size': 1234},
  },
  originServerTs: 1700000000000,
  status: BCEventStatus.sent,
);

Widget _bubble(String id) => BCMessageBubble(
  event: _voice(id),
  roomId: '!r:localhost',
  outgoing: false,
  reactions: const [],
  onReact: (_) {},
  onDelete: () {},
  resolveMxc: (s) => s,
);

Widget _app(Widget child) => MaterialApp(
  localizationsDelegates: L10n.localizationsDelegates,
  supportedLocales: L10n.supportedLocales,
  home: Scaffold(body: SingleChildScrollView(child: child)),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _RecordingPlatform platform;
  late AudioplayersPlatformInterface prev;
  late GlobalAudioplayersPlatformInterface prevGlobal;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await BareChatBackend().init(dbPath: null);
    platform = _RecordingPlatform();
    prev = AudioplayersPlatformInterface.instance;
    prevGlobal = GlobalAudioplayersPlatformInterface.instance;
    AudioplayersPlatformInterface.instance = platform;
    GlobalAudioplayersPlatformInterface.instance =
        _FakeGlobalAudioplayersPlatform();
  });
  tearDown(() {
    AudioplayersPlatformInterface.instance = prev;
    GlobalAudioplayersPlatformInterface.instance = prevGlobal;
    BareChatBackend.resetBackend();
  });

  Future<void> settle(WidgetTester t) async {
    await t.pump(const Duration(milliseconds: 300));
    await t.pump(const Duration(seconds: 1));
  }

  List<String> creates() =>
      platform.calls.where((c) => c.startsWith('create')).toList();

  testWidgets('(a) built then disposed bubble makes no create call', (t) async {
    await t.pumpWidget(_app(_bubble(r'$a')));
    await settle(t);
    expect(
      find.byTooltip(RegExp(r'^Play/pause voice message')),
      findsOneWidget,
    );
    await t.pumpWidget(_app(const SizedBox()));
    await settle(t);
    expect(platform.calls, isEmpty);
  });

  testWidgets('(b) play creates exactly one player, then plays', (t) async {
    await t.pumpWidget(_app(_bubble(r'$b')));
    await settle(t);
    expect(platform.calls, isEmpty);
    await t.tap(find.byTooltip(RegExp(r'^Play/pause voice message')));
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 200)),
    );
    await settle(t);
    expect(creates(), hasLength(1));
    final iCreate = platform.calls.indexWhere((c) => c.startsWith('create'));
    final iPlay = platform.calls.indexWhere(
      (c) => c.startsWith('setSourceUrl') || c.startsWith('resume'),
    );
    expect(iPlay, greaterThan(iCreate));
    await t.pumpWidget(_app(const SizedBox()));
    await settle(t);
  });

  testWidgets('(d) an unplayed bubble shows play and runs no animation', (
    t,
  ) async {
    await t.pumpWidget(_app(_bubble(r'$d')));
    await settle(t);
    expect(findGlyph(BCIcons.play), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    // a never-ending indeterminate spinner would keep scheduling frames
    expect(t.binding.hasScheduledFrame, isFalse);
    expect(platform.calls, isEmpty);
    await t.pumpWidget(_app(const SizedBox()));
    await settle(t);
  });

  testWidgets('(c) two bubbles make no create call', (t) async {
    await t.pumpWidget(
      _app(Column(children: [_bubble(r'$c1'), _bubble(r'$c2')])),
    );
    await settle(t);
    expect(
      find.byTooltip(RegExp(r'^Play/pause voice message')),
      findsNWidgets(2),
    );
    expect(platform.calls, isEmpty);
    await t.pumpWidget(_app(const SizedBox()));
    await settle(t);
    expect(platform.calls, isEmpty);
  });
}
