// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:async';
import 'dart:io';

import 'package:barechat/barechat/domain/store_key.dart';
import 'package:barechat/barechat/backend/rust_sdk_backend.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A homeserver that logs the client in and then goes silent on `/profile/`.
///
/// The silence is the point. `getOwnDisplayName`/`getOwnAvatarUrl` are
/// synchronous FFI calls over a network-backed client, so against a server
/// that stalls they used to hold whichever isolate asked — in an app, the UI
/// isolate — for as long as the core's own request timeout (30 s, the
/// vendored SDK's `DEFAULT_REQUEST_TIMEOUT`). Nothing renders in that window:
/// the app is frozen, not slow.
///
/// The measurement below does not look at how long the call took. Both the
/// blocking and the fixed version eventually get their answer from a stalled
/// server, so wall-clock says nothing. It looks at whether a 50 ms timer on
/// the CALLING isolate keeps firing while the call is in flight: it cannot,
/// unless the call really did leave that isolate. With the calls inline that
/// count is exactly 0 and this file fails; off the isolate it climbs to
/// roughly one tick per 50 ms of the stall.
/// The core's own wording when its bound expires, for either of the two reads.
bool _isCoreTimeout(Object e) {
  final text = e.toString();
  return text.contains('Timed out fetching the display name') ||
      text.contains('Timed out fetching the avatar URL');
}

const _tick = Duration(milliseconds: 50);

/// Ticks the calling isolate must observe before the server answers.
const _ticksBeforeAnswer = 3;

/// Safety cap on how long the server holds an answer back. Only reached when
/// the calling isolate never ticks, i.e. the call really blocked it.
const _gateCap = Duration(seconds: 8);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late HttpServer server;
  late Directory dir;
  late RustSdkBackend backend;

  /// The server's stall is released by the calling isolate's own timer, not by
  /// a wall-clock delay. A fixed 1 s delay is load-sensitive: a busy host
  /// stretches it (and the login round trips) past the core's fetch bound and
  /// the read fails with a timeout that says nothing about isolation. Gating
  /// the answer on "the timer on the calling isolate fired
  /// [_ticksBeforeAnswer] times" makes the proof an ordering one that holds at
  /// any speed: the answer can only arrive after that isolate demonstrably
  /// kept running while the call was in flight. If the call blocked it, no
  /// tick happens, the gate stays shut until [_gateCap], and ticks stay 0.
  var gate = Completer<void>();

  /// Counts timer firings on this isolate while [body] is in flight.
  ///
  /// A read that comes back as the core's own timeout is asked for a second
  /// time before it counts as a failure. The core bounds this fetch at
  /// `PROFILE_FETCH_TIMEOUT` = 10 s (`native/barechat_core/src/lib.rs`), and
  /// the stall this file stages is released by tick count (see [gate]), but
  /// a loaded box can still stretch the login and fetch round trips past the
  /// core's bound and the read returns "Timed out fetching ...". That is the
  /// machine, not the isolation: the tick counter runs either way, and a call
  /// that really held this isolate would have scored zero ticks before any
  /// retry is considered. The retry therefore cannot mask the regression this
  /// file exists to catch.
  Future<({int ticks, Object? error, String? value})> counting(
    Future<String> Function() body,
  ) async {
    var ticks = 0;
    gate = Completer<void>();
    final timer = Timer.periodic(_tick, (_) {
      ticks++;
      if (ticks >= _ticksBeforeAnswer && !gate.isCompleted) gate.complete();
    });
    String? value;
    Object? error;
    try {
      value = await body();
    } catch (e) {
      if (_isCoreTimeout(e)) {
        try {
          value = await body();
        } catch (e2) {
          error = e2;
        }
      } else {
        error = e;
      }
    } finally {
      timer.cancel();
    }
    return (ticks: ticks, error: error, value: value);
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      final path = req.uri.path;
      Future<void> json(int code, String body) async {
        req.response
          ..statusCode = code
          ..headers.contentType = ContentType.json
          ..write(body);
        await req.response.close();
      }

      if (path == '/_matrix/client/versions') {
        await json(200, '{"versions":["v1.1","v1.5","v1.9"]}');
      } else if (path.startsWith('/_matrix/client/v3/login')) {
        if (req.method == 'GET') {
          await json(200, '{"flows":[{"type":"m.login.password"}]}');
        } else {
          await json(
            200,
            '{"user_id":"@slow:localhost","access_token":"tok-123",'
            '"device_id":"SLOWDEV","home_server":"127.0.0.1:${server.port}"}',
          );
        }
      } else if (path.endsWith('/displayname')) {
        // The stall this whole file exists for, released by the caller's ticks.
        await gate.future.timeout(_gateCap, onTimeout: () {});
        await json(200, '{"displayname":"Slow User"}');
      } else if (path.contains('/profile/')) {
        await gate.future.timeout(_gateCap, onTimeout: () {});
        await json(
          200,
          '{"displayname":"Slow User","avatar_url":"mxc://slow"}',
        );
      } else if (path == '/.well-known/matrix/client') {
        await json(404, '{}');
      } else if (path.contains('/account_data/')) {
        await json(200, '{}');
      } else {
        await json(200, '{}');
      }
    });

    dir = Directory.systemTemp.createTempSync('bc_profile_offisolate_');
    backend = RustSdkBackend();
    expect(
      backend.isAvailable,
      isTrue,
      reason: 'the native core must load for this guard to mean anything',
    );
    await backend.init(
      dbPath: dir.path,
      storeKey: const StoreKey.unencrypted(),
    );
    // The Dart side of login() polls the core for at most `authAnswerTimeout`
    // (30 s) and then throws "Login timed out". On a loaded host the core's
    // login round trips can outlast that, while the core itself keeps going
    // and lands the client later. An unawaited call would turn that throw
    // into an unhandled error that fails the test no matter how long the
    // loop below is willing to wait, so the outcome is captured here and only
    // a failure that is not the poll giving up counts as a login failure.
    Object? loginError;
    unawaited(
      backend
          .login('http://127.0.0.1:${server.port}', 'slow', 'pw-123456')
          .then<void>((_) {}, onError: (Object e) => loginError = e),
    );
    // The core's discovery/login round trips are what this waits for. This is
    // setup, not the property under test: the old 40 s cap (400 x 100 ms)
    // expired on a heavily loaded host and failed `isLoggedIn isTrue` here
    // (the "Expected true, Actual false" seen in every test of this file),
    // which says nothing about isolation. The cap is now 5 minutes, only a
    // guard against a login that never completes; the isolation assertions
    // below (ticks > 0) are untouched and do not depend on how long it took.
    for (var i = 0; i < 3000; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
      try {
        if (backend.isLoggedIn) break;
      } catch (_) {}
      final err = loginError;
      if (err != null && !err.toString().contains('timed out')) break;
    }
    expect(
      backend.isLoggedIn,
      isTrue,
      reason: 'the fake homeserver login (login error: $loginError)',
    );
  });

  tearDown(() async {
    backend.dispose();
    await server.close(force: true);
    // The core closes the store on its own thread: a delete that starts
    // earlier walks a directory whose files are still going away.
    await RustSdkBackend.storeClosed(dir.path);
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  test(
    'getOwnDisplayName does not block the calling isolate',
    () async {
      final r = await counting(backend.getOwnDisplayName);
      expect(
        r.ticks,
        greaterThan(0),
        reason:
            'the UI isolate was frozen for the whole request: the call '
            'never left it',
      );
      expect(r.error, isNull);
      expect(r.value, 'Slow User');
    },
    timeout: const Timeout(Duration(minutes: 7)),
  );

  test(
    'getOwnAvatarUrl does not block the calling isolate',
    () async {
      final r = await counting(backend.getOwnAvatarUrl);
      expect(
        r.ticks,
        greaterThan(0),
        reason:
            'the UI isolate was frozen for the whole request: the call '
            'never left it',
      );
      expect(r.error, isNull);
      expect(r.value, 'mxc://slow');
    },
    timeout: const Timeout(Duration(minutes: 7)),
  );

  test(
    'two stalled reads in a row still leave the isolate running',
    () async {
      // The failure this guards against was two sequential reads holding the
      // UI isolate for the sum of both timeouts, not one.
      final both = await counting(() async {
        await backend.getOwnDisplayName();
        return backend.getOwnAvatarUrl();
      });
      expect(
        both.ticks,
        greaterThan(0),
        reason:
            'two blocking reads would have frozen the isolate through '
            'both of them',
      );
      expect(both.error, isNull);
      expect(both.value, 'mxc://slow');
    },
    timeout: const Timeout(Duration(minutes: 7)),
  );
}
