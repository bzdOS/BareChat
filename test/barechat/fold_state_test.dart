// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-PLAT-039: FoldState/FoldSignal — the real (not width-proxy) Android
// fold/hinge signal AdaptiveChatShell consumes (see
// lib/barechat/ui/widgets/adaptive_chat_shell.dart and
// lib/barechat/features/fold_state.dart). This sandbox has no foldable
// hardware/emulator, so the actual `androidx.window` FoldingFeature data
// can't be produced for real — these tests instead prove two things
// directly: (1) the parsing/posture logic (`FoldSignal.isBookPosture`,
// `FoldState._parse`) behaves correctly for every value MainActivity.kt's
// `foldStateMap` can actually emit, and (2) the real `EventChannel` wiring
// (channel name, `listen`/`cancel`, event decoding) is structurally
// correct, using a mocked `EventChannel` (`MockStreamHandler`) — the same
// class of platform-channel mock test/barechat/call_screen_test.dart's
// "REQ-PLAT-028" groups use for a MethodChannel, adapted for a stream.
import 'package:barechat/barechat/features/fold_state.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(FoldState.resetForTest);

  // covers: REQ-PLAT-039
  group('REQ-PLAT-039: FoldSignal', () {
    test('FoldSignal.none is not a book posture', () {
      expect(FoldSignal.none.isBookPosture, isFalse);
    });

    test('isBookPosture requires a VERTICAL hinge, but accepts either FLAT '
        'or HALF_OPENED — an open book can lie flat OR be held at an angle', () {
      expect(
        const FoldSignal(
          FoldPosture.halfOpened,
          FoldOrientation.vertical,
        ).isBookPosture,
        isTrue,
        reason: 'held open at a reading angle — a natural left/right pair',
      );
      expect(
        const FoldSignal(
          FoldPosture.flat,
          FoldOrientation.vertical,
        ).isBookPosture,
        isTrue,
        reason:
            'fully unfolded flat is JUST as much "open like a book" as being held at '
            'an angle — and is in fact the more common way people actually use an '
            'unfolded book-style foldable, so this must count too, not just HALF_OPENED',
      );
      expect(
        const FoldSignal(
          FoldPosture.halfOpened,
          FoldOrientation.horizontal,
        ).isBookPosture,
        isFalse,
        reason:
            'half-opened but a horizontal (tabletop/laptop) hinge splits top/bottom, '
            'not the shape AdaptiveChatShell\'s Row split assumes',
      );
      expect(
        const FoldSignal(
          FoldPosture.flat,
          FoldOrientation.horizontal,
        ).isBookPosture,
        isFalse,
        reason:
            'flat AND horizontal (unfolded like a laptop keyboard hinge) is still the '
            'wrong split shape, regardless of state',
      );
      expect(
        FoldSignal.none.isBookPosture,
        isFalse,
        reason:
            'no FoldingFeature at all — e.g. a plain tablet/desktop window with no hinge',
      );
    });

    test('equality/hashCode are value-based, not identity', () {
      const a = FoldSignal(FoldPosture.halfOpened, FoldOrientation.vertical);
      const b = FoldSignal(FoldPosture.halfOpened, FoldOrientation.vertical);
      expect(a, b);
      expect(a.hashCode, b.hashCode);
      expect(
        a,
        isNot(const FoldSignal(FoldPosture.flat, FoldOrientation.vertical)),
      );
    });
  });

  // covers: REQ-PLAT-039
  group('REQ-PLAT-039: FoldState', () {
    test('current defaults to FoldSignal.none before anything is reported', () {
      expect(FoldState.current, FoldSignal.none);
    });

    test('init() on a non-Android host is a safe no-op (never throws, never '
        'starts a subscription)', () {
      FoldState.init();
      expect(FoldState.current, FoldSignal.none);
    });

    test('injectForTest parses a real MainActivity.kt-shaped half-opened/'
        'vertical event into a book posture', () {
      FoldState.injectForTest({
        'state': 'half_opened',
        'orientation': 'vertical',
        'isSeparating': true,
      });

      expect(
        FoldState.current,
        const FoldSignal(FoldPosture.halfOpened, FoldOrientation.vertical),
      );
      expect(FoldState.current.isBookPosture, isTrue);
    });

    test(
      'injectForTest parses a flat/no-hinge-yet event as not a book posture',
      () {
        FoldState.injectForTest({'state': 'flat', 'orientation': 'none'});

        expect(
          FoldState.current,
          const FoldSignal(FoldPosture.flat, FoldOrientation.none),
        );
        expect(FoldState.current.isBookPosture, isFalse);
      },
    );

    test('injectForTest parses "no FoldingFeature present" (a non-foldable '
        'device) as FoldSignal.none', () {
      FoldState.injectForTest({'state': 'none', 'orientation': 'none'});
      expect(FoldState.current, FoldSignal.none);
    });

    test('injectForTest treats a malformed/non-map event as FoldSignal.none '
        'instead of throwing', () {
      FoldState.injectForTest('not a map');
      expect(FoldState.current, FoldSignal.none);
    });

    test('injectForTest treats an unrecognized state/orientation string as '
        'the "none" case rather than throwing', () {
      FoldState.injectForTest({
        'state': 'something_future_androidx_added',
        'orientation': 'diagonal',
      });
      expect(FoldState.current, FoldSignal.none);
    });

    test(
      'onChange fans out every injected event, in order, to a listener',
      () async {
        final events = <FoldSignal>[];
        final sub = FoldState.onChange.listen(events.add);
        addTearDown(sub.cancel);

        FoldState.injectForTest({
          'state': 'half_opened',
          'orientation': 'vertical',
        });
        FoldState.injectForTest({'state': 'flat', 'orientation': 'vertical'});
        await Future<void>.delayed(Duration.zero);

        expect(events, [
          const FoldSignal(FoldPosture.halfOpened, FoldOrientation.vertical),
          const FoldSignal(FoldPosture.flat, FoldOrientation.vertical),
        ]);
      },
    );

    test('startListeningForTest wires the real EventChannel: a mocked native '
        '"half_opened"/"vertical" stream event reaches FoldState.current and '
        'onChange', () async {
      // Bypasses the Platform.isAndroid guard on init() the same way
      // SystemLongPress.fetchAndApply lets long_press_test.dart exercise the
      // real channel round trip on a non-Android test host — see
      // startListeningForTest's own doc comment.
      const channel = EventChannel('im.barechat/fold_state');
      late MockStreamHandlerEventSink sink;
      var cancelled = false;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockStreamHandler(
            channel,
            MockStreamHandler.inline(
              onListen: (args, events) => sink = events,
              onCancel: (args) => cancelled = true,
            ),
          );
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockStreamHandler(channel, null);
      });

      final events = <FoldSignal>[];
      final sub = FoldState.onChange.listen(events.add);
      addTearDown(sub.cancel);

      FoldState.startListeningForTest();
      // Let the EventChannel's "listen" method call round-trip settle before
      // pushing an event through the sink it hands back.
      await Future<void>.delayed(Duration.zero);

      sink.success({
        'state': 'half_opened',
        'orientation': 'vertical',
        'isSeparating': true,
      });
      await Future<void>.delayed(Duration.zero);

      expect(FoldState.current.isBookPosture, isTrue);
      expect(events, [
        const FoldSignal(FoldPosture.halfOpened, FoldOrientation.vertical),
      ]);
      expect(
        cancelled,
        isFalse,
        reason: 'still actively listening, never cancelled it',
      );
    });

    test('startListeningForTest is idempotent — calling it twice does not '
        'create a second subscription', () async {
      const channel = EventChannel('im.barechat/fold_state');
      var listenCalls = 0;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockStreamHandler(
            channel,
            MockStreamHandler.inline(onListen: (args, events) => listenCalls++),
          );
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockStreamHandler(channel, null);
      });

      FoldState.startListeningForTest();
      FoldState.startListeningForTest();
      await Future<void>.delayed(Duration.zero);

      expect(listenCalls, 1);
    });

    test('a native "error" event on the stream is swallowed, not thrown, and '
        'leaves `current` at its last-known value', () async {
      const channel = EventChannel('im.barechat/fold_state');
      late MockStreamHandlerEventSink sink;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockStreamHandler(
            channel,
            MockStreamHandler.inline(onListen: (args, events) => sink = events),
          );
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockStreamHandler(channel, null);
      });

      FoldState.injectForTest({
        'state': 'half_opened',
        'orientation': 'vertical',
      });
      FoldState.startListeningForTest();
      await Future<void>.delayed(Duration.zero);

      sink.error(code: 'UNAVAILABLE', message: 'no androidx.window fold data');
      await Future<void>.delayed(Duration.zero);

      expect(
        FoldState.current.isBookPosture,
        isTrue,
        reason: 'a stream error must not wipe out the last real signal',
      );
    });
  });
}
