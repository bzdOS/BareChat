// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// REQ-CALL-002: widget tests for the real incoming-call UI. Deliberately
// never taps "Accept" here — CallUseCase.answerCall() creates a real
// RTCPeerConnection via flutter_webrtc's platform channel, which has no
// test binding in this sandbox (MissingPluginException) and isn't the
// point of this file anyway: it verifies the screen actually surfaces a
// real, working incoming-call prompt (status text, Accept/Decline
// buttons, video-vs-voice label), and that Decline is wired to a real
// signaling call — not that WebRTC media itself connects (see
// tool/e2e_server_check.dart's "calls:" block and call_usecase_test.dart
// for what IS verified about the signaling path).
import 'dart:convert';

import 'package:barechat/barechat/domain/call_usecase.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/features/proximity_wake_lock.dart';
import 'package:barechat/barechat/ui/call_screen.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'support/glyph_finder.dart';

class _FakeBackend implements MatrixBackend {
  final List<Map<String, dynamic>> sentEvents = [];

  @override
  Future<String?> sendCallEvent(
    String roomId,
    String eventType,
    String contentJson,
  ) async {
    sentEvents.add({
      'roomId': roomId,
      'eventType': eventType,
      'content': jsonDecode(contentJson),
    });
    return 'event_id_${sentEvents.length}';
  }

  @override
  String? get userId => '@me:localhost';

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<void> _pumpCallScreen(
  WidgetTester tester, {
  required bool incoming,
  required bool video,
  required CallUseCase callUseCase,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      home: BCCallScreen(
        roomId: '!room:localhost',
        callId: 'call_1',
        incoming: incoming,
        video: video,
        callUseCase: callUseCase,
      ),
    ),
  );
  // L10n uses deferred loading (l10n.yaml's use-deferred-loading: true) —
  // a single pump() is not reliably enough for that to finish, same as
  // chat_list_di_seam_test.dart's pumpChatList. This screen has no
  // indeterminate/repeating animation while incoming and unanswered, so
  // pumpAndSettle is safe here (unlike screens with a sync spinner).
  await tester.pumpAndSettle();
}

void main() {
  setUp(CallUseCase.resetForTesting);

  // covers: REQ-CALL-002
  group('BCCallScreen incoming-call UI (REQ-CALL-002)', () {
    testWidgets(
      'shows "Incoming call..." plus Accept and Decline for a voice call',
      (tester) async {
        final callUseCase = CallUseCase(_FakeBackend());
        await _pumpCallScreen(
          tester,
          incoming: true,
          video: false,
          callUseCase: callUseCase,
        );
        await tester.pump();

        expect(find.text('Incoming call...'), findsOneWidget);
        expect(find.text('Voice call'), findsOneWidget);
        // Accept (green, phone icon) and Decline/End (red, phone_disabled icon).
        expect(findGlyph(BCIcons.handset), findsOneWidget);
        expect(find.byIcon(Icons.phone_disabled_outlined), findsOneWidget);
        // Never auto-starts an outgoing call for an incoming-call screen.
        expect(callUseCase.lifecycle.value, isNot(CallLifecycle.connecting));
      },
    );

    testWidgets(
      'REQ-PLAT-025: the Accept FAB has a VoiceOver-readable Tooltip, not a '
      'bare icon — its sibling "End call" FAB already had one',
      (tester) async {
        final callUseCase = CallUseCase(_FakeBackend());
        await _pumpCallScreen(
          tester,
          incoming: true,
          video: false,
          callUseCase: callUseCase,
        );
        await tester.pump();

        expect(find.byTooltip('Accept call'), findsOneWidget);
        expect(find.byTooltip('End call'), findsOneWidget);
      },
    );

    testWidgets('labels a video call correctly', (tester) async {
      final callUseCase = CallUseCase(_FakeBackend());
      await _pumpCallScreen(
        tester,
        incoming: true,
        video: true,
        callUseCase: callUseCase,
      );
      await tester.pump();

      expect(find.text('Video call'), findsOneWidget);
    });

    testWidgets(
      'tapping Decline sends a real m.call.hangup(reason: reject) and pops',
      (tester) async {
        final backend = _FakeBackend();
        final callUseCase = CallUseCase(backend);

        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            home: Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: ElevatedButton(
                    child: const Text('open'),
                    onPressed: () => Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => BCCallScreen(
                          roomId: '!decline-room:localhost',
                          callId: 'call_decline',
                          incoming: true,
                          video: false,
                          callUseCase: callUseCase,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();
        expect(find.byType(BCCallScreen), findsOneWidget);

        await tester.tap(find.byIcon(Icons.phone_disabled_outlined));
        await tester.pumpAndSettle();

        expect(backend.sentEvents, hasLength(1));
        expect(backend.sentEvents.single['eventType'], 'm.call.hangup');
        expect(backend.sentEvents.single['content']['reason'], 'reject');
        expect(backend.sentEvents.single['content']['call_id'], 'call_decline');
        // Declining pops back to the screen that pushed the call screen.
        expect(find.byType(BCCallScreen), findsNothing);
        expect(find.text('open'), findsOneWidget);
      },
    );

    testWidgets(
      'an incoming call that ends remotely (onCallEnded) pops itself',
      (tester) async {
        final callUseCase = CallUseCase(_FakeBackend());

        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            home: Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: ElevatedButton(
                    child: const Text('open'),
                    onPressed: () => Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => BCCallScreen(
                          roomId: '!room:localhost',
                          callId: 'call_end',
                          incoming: true,
                          video: false,
                          callUseCase: callUseCase,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();
        expect(find.byType(BCCallScreen), findsOneWidget);

        // Simulate the caller hanging up before this side answered — the
        // same callback CallUseCase._teardown fires for a real remote hangup.
        callUseCase.onCallEnded?.call();
        await tester.pumpAndSettle();

        expect(find.byType(BCCallScreen), findsNothing);
      },
    );
  });

  // covers: REQ-PLAT-028
  group('BCCallScreen speakerphone default (REQ-PLAT-028)', () {
    // Deliberately still on the "incoming, not yet answered" screen (see
    // this file's own header comment) — startCall()/answerCall() create a
    // real RTCPeerConnection via flutter_webrtc's platform channel, which
    // has no test binding in this sandbox. The speakerphone-sync fix below
    // fires unconditionally in initState() (before either of those), so
    // it's fully exercisable without touching that untestable boundary.
    testWidgets('defaults the icon to earpiece (off) for a voice call', (
      tester,
    ) async {
      final callUseCase = CallUseCase(_FakeBackend());
      await _pumpCallScreen(
        tester,
        incoming: true,
        video: false,
        callUseCase: callUseCase,
      );
      await tester.pump();

      expect(findGlyph(BCIcons.volumeOff), findsOneWidget);
      expect(findGlyph(BCIcons.volume), findsNothing);
    });

    testWidgets('defaults the icon to speaker (on) for a video call', (
      tester,
    ) async {
      final callUseCase = CallUseCase(_FakeBackend());
      await _pumpCallScreen(
        tester,
        incoming: true,
        video: true,
        callUseCase: callUseCase,
      );
      await tester.pump();

      expect(findGlyph(BCIcons.volume), findsOneWidget);
      expect(findGlyph(BCIcons.volumeOff), findsNothing);
    });

    testWidgets(
      'syncs the real platform route to that default on mount, not just the icon',
      (tester) async {
        // flutter_webrtc's Helper.setSpeakerphoneOn ultimately calls
        // MethodChannel('FlutterWebRTC.Method').invokeMethod('enableSpeakerphone',
        // ...) (see flutter_webrtc's src/native/audio_management.dart +
        // src/native/utils.dart) — there is no real native implementation in
        // this sandbox, so a mock handler for that exact channel is
        // installed to observe the call directly, the standard Flutter way
        // to test plugin-touching code without a device. This is a stronger
        // check than merely trusting CallUseCase.setSpeakerphoneOn's own
        // try/catch not to crash: it proves initState() actually reaches
        // flutter_webrtc's real API with the right argument, not just that
        // BareChat's own wrapper method got called.
        const channel = MethodChannel('FlutterWebRTC.Method');
        final calls = <MethodCall>[];
        var nextTextureId = 0;
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          (call) async {
            calls.add(call);
            // This screen's own (unrelated) _initRenderers() also calls
            // through this same channel (createVideoRenderer,
            // videoRendererSetSrcObject, ...) for its two RTCVideoRenderers.
            // Rather than enumerate every method that codepath happens to
            // call, fake a generic success response shape for anything this
            // test doesn't care about — `null` for most calls, and a
            // {'textureId': ...} map specifically for createVideoRenderer
            // (RTCVideoRenderer.initialize() indexes `response['textureId']`,
            // so a bare `null` would throw a NoSuchMethodError instead of
            // just being ignored). This file's *other* tests get away with
            // leaving this channel entirely unmocked only because the
            // resulting MissingPluginException happens to take on the order
            // of tens of real seconds to surface in this sandbox — long past
            // when those tests' own single `pump()` already returned; mocking
            // it here avoids depending on that timing accident.
            if (call.method == 'createVideoRenderer') {
              return {'textureId': nextTextureId++};
            }
            return null;
          },
        );
        addTearDown(
          () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            channel,
            null,
          ),
        );

        final callUseCase = CallUseCase(_FakeBackend());
        await _pumpCallScreen(
          tester,
          incoming: true,
          video: false,
          callUseCase: callUseCase,
        );
        // A single pump (matching this file's other tests, which never
        // pumpAndSettle for the same reason) — enough for the mocked,
        // fast-resolving setSpeakerphoneOn call chain to complete, but not
        // so many frames that the separate, deliberately-unmocked
        // RTCVideoRenderer.initialize() call from this screen's own
        // _initRenderers() (irrelevant to this test) has time to finish
        // rejecting and surface as an uncaught MissingPluginException.
        await tester.pump();

        final speakerCalls = calls.where(
          (c) => c.method == 'enableSpeakerphone',
        );
        expect(
          speakerCalls,
          isNotEmpty,
          reason:
              'BCCallScreen.initState() should call '
              'CallUseCase.setSpeakerphoneOn (which reaches flutter_webrtc\'s '
              'real Helper.setSpeakerphoneOn) to sync the real audio route to '
              'the displayed default, not just set local widget state.',
        );
        expect(
          (speakerCalls.first.arguments as Map)['enable'],
          false,
          reason:
              'a voice call (video: false) should default to earpiece, not speaker.',
        );
      },
    );
  });

  // covers: REQ-PLAT-028
  group('BCCallScreen proximity wake lock (REQ-PLAT-028)', () {
    // Mirrors this file's own speakerphone group above: a mocked
    // MethodChannel('im.barechat/proximity') (this feature's own channel —
    // see lib/barechat/features/proximity_wake_lock.dart and
    // android/app/.../MainActivity.kt, no real native implementation
    // reachable from `flutter test`) observes whether CallUseCase's
    // proximity-wake-lock calls actually reach the platform channel with
    // the right acquire/release method, driven by BCCallScreen's lifecycle/
    // speaker-toggle logic. ProximityWakeLock guards its channel calls with
    // `defaultTargetPlatform == TargetPlatform.android`, so —
    // same rationale as screen_security_test.dart's precedent —
    // debugDefaultTargetPlatformOverride is forced to android for each
    // test. Unlike that file's plain `test()` cases, these are
    // `testWidgets()`: TestWidgetsFlutterBinding asserts on completion that
    // no "foundation debug variable" is left changed, and that check runs
    // *inside* the test body's own Future chain, strictly before a
    // `package:test`-level addTearDown()/tearDown() callback would ever
    // fire — so [_asAndroid] resets it itself, synchronously after the
    // test's own logic runs (success or failure, via try/finally), instead
    // of relying on addTearDown for this one variable.
    const proximityChannel = MethodChannel('im.barechat/proximity');

    setUp(ProximityWakeLock.resetForTest);

    /// Installs the mock proximity-channel handler and returns the list of
    /// calls it records (auto-unmocked via [addTearDown] — safe here, since
    /// unlike debugDefaultTargetPlatformOverride this isn't one of the
    /// invariants TestWidgetsFlutterBinding checks on test completion).
    List<MethodCall> mockProximityChannel(WidgetTester tester) {
      final calls = <MethodCall>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        proximityChannel,
        (call) async {
          calls.add(call);
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          proximityChannel,
          null,
        ),
      );
      return calls;
    }

    /// Runs [body] with the platform forced to Android (ProximityWakeLock's
    /// channel calls no-op otherwise), always restoring the override
    /// afterwards — see the group doc comment above for why this can't just
    /// be an addTearDown callback.
    Future<void> asAndroid(Future<void> Function() body) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      try {
        await body();
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    }

    testWidgets('does not acquire the wake lock while merely ringing/mounted', (
      tester,
    ) async {
      await asAndroid(() async {
        final calls = mockProximityChannel(tester);
        final callUseCase = CallUseCase(_FakeBackend());
        await _pumpCallScreen(
          tester,
          incoming: true,
          video: false,
          callUseCase: callUseCase,
        );
        await tester.pump();

        expect(
          calls.where((c) => c.method == 'acquireProximityWakeLock'),
          isEmpty,
          reason:
              'the call is only ringing, not yet active — the earpiece isn\'t in use yet.',
        );
      });
    });

    testWidgets('acquires the wake lock once a voice call becomes active', (
      tester,
    ) async {
      await asAndroid(() async {
        final calls = mockProximityChannel(tester);
        final callUseCase = CallUseCase(_FakeBackend());
        await _pumpCallScreen(
          tester,
          incoming: true,
          video: false,
          callUseCase: callUseCase,
        );
        await tester.pump();

        callUseCase.lifecycle.value = CallLifecycle.active;
        await tester.pump();

        expect(
          calls.where((c) => c.method == 'acquireProximityWakeLock'),
          isNotEmpty,
          reason:
              'a connected voice call, still on the earpiece (not speaker), should blank the '
              'screen near the ear via the real PROXIMITY_SCREEN_OFF_WAKE_LOCK.',
        );
      });
    });

    testWidgets('never acquires the wake lock for a video call', (
      tester,
    ) async {
      await asAndroid(() async {
        final calls = mockProximityChannel(tester);
        final callUseCase = CallUseCase(_FakeBackend());
        await _pumpCallScreen(
          tester,
          incoming: true,
          video: true,
          callUseCase: callUseCase,
        );
        await tester.pump();

        callUseCase.lifecycle.value = CallLifecycle.active;
        await tester.pump();

        expect(
          calls.where((c) => c.method == 'acquireProximityWakeLock'),
          isEmpty,
          reason:
              'a video call is held away from the ear — blanking the screen would hide the video.',
        );
      });
    });

    testWidgets(
      'releases when switching to speakerphone, re-acquires switching back',
      (tester) async {
        await asAndroid(() async {
          final calls = mockProximityChannel(tester);
          final callUseCase = CallUseCase(_FakeBackend());
          await _pumpCallScreen(
            tester,
            incoming: true,
            video: false,
            callUseCase: callUseCase,
          );
          await tester.pump();

          callUseCase.lifecycle.value = CallLifecycle.active;
          await tester.pump();
          expect(
            calls.where((c) => c.method == 'acquireProximityWakeLock'),
            hasLength(1),
          );

          // Voice call defaults to earpiece (volume_off icon) — tap it to
          // switch to speakerphone.
          await tester.tap(findGlyph(BCIcons.volumeOff));
          await tester.pump();
          expect(
            calls.where((c) => c.method == 'releaseProximityWakeLock'),
            isNotEmpty,
            reason:
                'switching to speakerphone means the phone is no longer held to the ear.',
          );

          // Tap again to switch back to the earpiece while still connected.
          await tester.tap(findGlyph(BCIcons.volume));
          await tester.pump();
          expect(
            calls.where((c) => c.method == 'acquireProximityWakeLock'),
            hasLength(2),
            reason:
                'switching back to the earpiece mid-call should re-acquire the wake lock.',
          );
        });
      },
    );

    testWidgets('releases when the call ends', (tester) async {
      await asAndroid(() async {
        final calls = mockProximityChannel(tester);
        final callUseCase = CallUseCase(_FakeBackend());
        await _pumpCallScreen(
          tester,
          incoming: true,
          video: false,
          callUseCase: callUseCase,
        );
        await tester.pump();

        callUseCase.lifecycle.value = CallLifecycle.active;
        await tester.pump();
        expect(
          calls.where((c) => c.method == 'acquireProximityWakeLock'),
          isNotEmpty,
        );

        callUseCase.lifecycle.value = CallLifecycle.ended;
        await tester.pump();
        expect(
          calls.where((c) => c.method == 'releaseProximityWakeLock'),
          isNotEmpty,
          reason: 'the call ending must never leave the real screen blanked.',
        );
      });
    });
  });

  // REQ-PLAT-033 (tablet layout follow-up sweep): the status text stack +
  // the two button rows (mic/camera/speaker, then accept/decline) had no
  // dedicated check at tablet-class widths — especially a short-and-wide
  // landscape shape a real tablet in landscape often uses, which squeezes
  // the vertical space these two FloatingActionButton.large rows plus the
  // duration/status text all share.
  // covers: REQ-PLAT-033
  group('REQ-PLAT-033: tablet-width layout', () {
    for (final size in const [Size(768, 1024), Size(1024, 600)]) {
      testWidgets(
        'incoming video call renders with no overflow at ${size.width.toInt()}x${size.height.toInt()}',
        (tester) async {
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          final callUseCase = CallUseCase(_FakeBackend());
          await _pumpCallScreen(
            tester,
            incoming: true,
            video: true,
            callUseCase: callUseCase,
          );
          await tester.pump();

          expect(find.byType(BCCallScreen), findsOneWidget);
          expect(tester.takeException(), isNull);
        },
      );
    }
  });
}
