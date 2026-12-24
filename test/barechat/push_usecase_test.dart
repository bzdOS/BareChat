// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:convert';
import 'dart:io';

import 'package:barechat/barechat/app/account_store_path.dart';
import 'package:barechat/barechat/app/push_usecase.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:unifiedpush_platform_interface/data/failed_reason.dart';
import 'package:unifiedpush_platform_interface/data/push_endpoint.dart';
import 'package:unifiedpush_platform_interface/data/push_message.dart';
import 'package:unifiedpush_platform_interface/unifiedpush_platform_interface.dart';

/// Same fake as account_manager_test.dart's own `_FakePathProvider`:
/// resolves `getApplicationDocumentsDirectory()` to a real, test-owned temp
/// directory instead of hitting a platform channel with no native handler
/// in `flutter test`.
class _FakePathProvider extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  _FakePathProvider(this.docsPath);
  final String docsPath;

  @override
  Future<String?> getApplicationDocumentsPath() async => docsPath;
}

/// purpose: A minimal [MatrixBackend] test double for REQ-PUSH-027's
/// background-isolate handler (see push_usecase.dart's
/// `handleBackgroundNotificationResponse`) — records every call it receives
/// so a test can assert both "the right FFI-level call happened" and "the
/// backend was torn down again afterward", without touching a real FFI
/// client or on-disk session. `noSuchMethod` forwards anything this test
/// double doesn't care about to a loud failure, the same pattern
/// sync_usecase_test.dart's `_FakeBackend` already uses.
class _FakeBackgroundBackend implements MatrixBackend {
  _FakeBackgroundBackend({this.throwOnMarkRead, this.throwOnSendMessage});

  final Object? throwOnMarkRead;
  final Object? throwOnSendMessage;

  final List<String> calls = [];
  bool disposed = false;
  String? markReadRoomId;
  String? markReadEventId;
  String? sentRoomId;
  String? sentBody;

  @override
  Future<void> markRead(String roomId, String eventId) async {
    calls.add('markRead');
    markReadRoomId = roomId;
    markReadEventId = eventId;
    if (throwOnMarkRead != null) throw throwOnMarkRead!;
  }

  @override
  Future<String?> sendMessage(String roomId, String body, {String? sendToken}) async {
    calls.add('sendMessage');
    sentRoomId = roomId;
    sentBody = body;
    if (throwOnSendMessage != null) throw throwOnSendMessage!;
    return '\$new-event';
  }

  @override
  void dispose() {
    calls.add('dispose');
    disposed = true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Fake UnifiedPush platform channel so [PushUseCase.completeRegistration]
/// can be exercised without a real distributor app installed. It legitimately
/// `extends UnifiedPushPlatform` (like the real unifiedpush_android /
/// unifiedpush_linux implementations do) so `UnifiedPushPlatform.instance =`
/// passes the package's own anti-`implements` token check without needing a
/// mock framework. Only the methods `completeRegistration` actually calls
/// have real behavior; the rest throw so an unexpected call fails loudly.
class _FakeUnifiedPushPlatform extends UnifiedPushPlatform {
  _FakeUnifiedPushPlatform({
    this.tryCurrentOrDefaultResult = false,
    this.distributorsResult = const [],
    this.currentDistributorResult,
  });

  final bool tryCurrentOrDefaultResult;
  final List<String> distributorsResult;
  final String? currentDistributorResult;

  final List<String> calls = [];
  String? savedDistributor;
  String? registeredInstance;
  // REQ-AUTH-004/REQ-PUSH-008: unlike [registeredInstance] (only the most
  // recent call, which is all the pre-existing "default"-instance tests
  // needed), the multi-account instance-registration tests below need to
  // see EVERY instance registered across several calls, to prove distinct
  // accounts really do get distinct instances rather than one overwriting
  // another.
  final List<String> registeredInstances = [];
  final List<String> unregisteredInstances = [];

  @override
  Future<bool> tryUseCurrentOrDefaultDistributor() async {
    calls.add('tryUseCurrentOrDefaultDistributor');
    return tryCurrentOrDefaultResult;
  }

  @override
  Future<List<String>> getDistributors(List<String> features) async {
    calls.add('getDistributors');
    return distributorsResult;
  }

  @override
  Future<void> saveDistributor(String distributor) async {
    calls.add('saveDistributor');
    savedDistributor = distributor;
  }

  @override
  Future<void> register(
    String instance,
    List<String> features,
    String? messageForDistributor,
    String? vapid,
  ) async {
    calls.add('register');
    registeredInstance = instance;
    registeredInstances.add(instance);
  }

  @override
  Future<String?> getDistributor() async {
    calls.add('getDistributor');
    return currentDistributorResult;
  }

  @override
  Future<void> unregister(String instance) async {
    calls.add('unregister');
    unregisteredInstances.add(instance);
  }

  @override
  Future<void> initializeCallback({
    void Function(PushEndpoint endpoint, String instance)? onNewEndpoint,
    void Function(FailedReason reason, String instance)? onRegistrationFailed,
    void Function(String instance)? onUnregistered,
    void Function(PushMessage message, String instance)? onMessage,
  }) => throw UnimplementedError();

  @override
  Future<void> initializeOnTempUnavailable(
    void Function(String instance)? onTempUnavailable,
  ) => throw UnimplementedError();

  @override
  void setLinuxOptions(LinuxOptions options) => throw UnimplementedError();
}

/// REQ-AUTH-004/REQ-PUSH-008: a [UnifiedPushPlatform] whose `register`/
/// `unregister` always throw (simulating an offline distributor or a
/// transport error) — proves [PushUseCase.registerAccountInstanceUnguarded]/
/// [PushUseCase.unregisterAccountInstanceUnguarded]'s own try/catch really
/// swallows a failure for one account instead of propagating and (via the
/// unawaited call sites in AccountManager) crashing an unrelated await chain.
class _ThrowingUnifiedPushPlatform extends UnifiedPushPlatform {
  @override
  Future<void> register(
    String instance,
    List<String> features,
    String? messageForDistributor,
    String? vapid,
  ) => throw Exception('distributor unreachable');

  @override
  Future<void> unregister(String instance) =>
      throw Exception('distributor unreachable');

  @override
  Future<bool> tryUseCurrentOrDefaultDistributor() =>
      throw UnimplementedError();

  @override
  Future<List<String>> getDistributors(List<String> features) =>
      throw UnimplementedError();

  @override
  Future<void> saveDistributor(String distributor) =>
      throw UnimplementedError();

  @override
  Future<String?> getDistributor() => throw UnimplementedError();

  @override
  Future<void> initializeCallback({
    void Function(PushEndpoint endpoint, String instance)? onNewEndpoint,
    void Function(FailedReason reason, String instance)? onRegistrationFailed,
    void Function(String instance)? onUnregistered,
    void Function(PushMessage message, String instance)? onMessage,
  }) => throw UnimplementedError();

  @override
  Future<void> initializeOnTempUnavailable(
    void Function(String instance)? onTempUnavailable,
  ) => throw UnimplementedError();

  @override
  void setLinuxOptions(LinuxOptions options) => throw UnimplementedError();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // No platform channel is registered for flutter_local_notifications or
  // unifiedpush in the unit-test sandbox — init()/showNotification() must
  // swallow the resulting exceptions rather than crash the app (#3).

  // covers: REQ-PUSH-023
  test(
    'init completes without throwing when notification plugins are unavailable',
    () async {
      final useCase = PushUseCase(BareChatBackend());
      await expectLater(useCase.init(), completes);
    },
  );

  test('init is idempotent (second call returns immediately)', () async {
    final useCase = PushUseCase(BareChatBackend());
    await useCase.init();
    await expectLater(useCase.init(), completes);
  });

  test(
    'showNotification completes without throwing when the plugin is unavailable',
    () async {
      final useCase = PushUseCase(BareChatBackend());
      await expectLater(
        useCase.showNotification(id: 1, title: 'Alice', body: 'hello'),
        completes,
      );
    },
  );

  // Regression coverage for the "push never actually registers" bug:
  // UnifiedPush.initialize() only wires up callbacks, it never itself calls
  // register() — completeRegistration() is what finishes the job. These
  // tests drive it directly against a fake platform channel instead of
  // going through init(), since on this Linux test host init() skips
  // distributor registration entirely (desktop doesn't need push).
  // covers: REQ-PUSH-025
  // covers: REQ-PUSH-005
  // covers: REQ-PUSH-006
  group('completeRegistration', () {
    // covers: REQ-PUSH-019
    test(
      'reuses an already-saved distributor: registers directly, no distributor lookup',
      () async {
        final fake = _FakeUnifiedPushPlatform();
        UnifiedPushPlatform.instance = fake;
        final useCase = PushUseCase(BareChatBackend());

        await useCase.completeRegistration(true);

        expect(fake.calls, ['register']);
        expect(fake.registeredInstance, 'default');
      },
    );

    test(
      'no saved distributor but a current/default one is usable: registers without prompting',
      () async {
        final fake = _FakeUnifiedPushPlatform(tryCurrentOrDefaultResult: true);
        UnifiedPushPlatform.instance = fake;
        final useCase = PushUseCase(BareChatBackend());

        await useCase.completeRegistration(false);

        expect(fake.calls, ['tryUseCurrentOrDefaultDistributor', 'register']);
      },
    );

    test(
      'no saved/default distributor: falls back to the first reported distributor',
      () async {
        final fake = _FakeUnifiedPushPlatform(
          distributorsResult: [
            'org.unifiedpush.distributor.one',
            'org.unifiedpush.distributor.two',
          ],
        );
        UnifiedPushPlatform.instance = fake;
        final useCase = PushUseCase(BareChatBackend());

        await useCase.completeRegistration(false);

        expect(fake.calls, [
          'tryUseCurrentOrDefaultDistributor',
          'getDistributors',
          'saveDistributor',
          'register',
        ]);
        expect(fake.savedDistributor, 'org.unifiedpush.distributor.one');
      },
    );

    test(
      'no distributor available anywhere: does not register, does not throw',
      () async {
        final fake = _FakeUnifiedPushPlatform();
        UnifiedPushPlatform.instance = fake;
        final useCase = PushUseCase(BareChatBackend());

        await expectLater(useCase.completeRegistration(false), completes);

        expect(fake.calls, [
          'tryUseCurrentOrDefaultDistributor',
          'getDistributors',
        ]);
      },
    );
  });

  test(
    'init() never touches the distributor platform channel on Linux (desktop uses continuous sync, not push)',
    () async {
      if (!Platform.isLinux)
        return; // assumption about this test host; see push_usecase.dart header
      final fake = _FakeUnifiedPushPlatform();
      UnifiedPushPlatform.instance = fake;
      final useCase = PushUseCase(BareChatBackend());

      await useCase.init();

      expect(fake.calls, isEmpty);
    },
  );

  // REQ-PUSH-015: the Android 13+ notification-permission ask
  // must happen once per install, not once per cold start.
  // covers: REQ-PUSH-015
  group(
    'init() notification permission ask-once gate (REQ-PUSH-015)',
    () {
      test(
        'a fresh install (flag unset) marks the permission ask as done',
        () async {
          SharedPreferences.setMockInitialValues({});
          final useCase = PushUseCase(BareChatBackend());

          await useCase.ensurePermissionAsked();

          expect(await useCase.permissionAsked(), isTrue);
          expect(useCase.permissionAskCount, 1);
        },
      );

      test(
        'an install that already asked (flag set) does not ask again on init',
        () async {
          SharedPreferences.setMockInitialValues({kPushPermissionAskedKey: true});
          final useCase = PushUseCase(BareChatBackend());

          await useCase.ensurePermissionAsked();

          expect(useCase.permissionAskCount, 0);
          expect(await useCase.permissionAsked(), isTrue);
        },
      );
    },
  );

  // REQ-PUSH-021: the "push not available" dialog trigger.
  // covers: REQ-PUSH-021
  test(
    'onPushUnavailable fires exactly once when no distributor exists anywhere (#2320/#2374)',
    () async {
      final fake = _FakeUnifiedPushPlatform();
      UnifiedPushPlatform.instance = fake;
      final useCase = PushUseCase(BareChatBackend());
      var fired = 0;
      useCase.onPushUnavailable = () => fired++;

      await useCase.completeRegistration(false);

      expect(fired, 1);
    },
  );

  test('onPushUnavailable does not fire when a distributor is found', () async {
    final fake = _FakeUnifiedPushPlatform(tryCurrentOrDefaultResult: true);
    UnifiedPushPlatform.instance = fake;
    final useCase = PushUseCase(BareChatBackend());
    var fired = 0;
    useCase.onPushUnavailable = () => fired++;

    await useCase.completeRegistration(false);

    expect(fired, 0);
  });

  // REQ-PUSH-019: settings-page distributor picker helpers.
  // covers: REQ-PUSH-019
  group('distributor picker', () {
    test(
      'availableDistributors forwards to UnifiedPush.getDistributors',
      () async {
        final fake = _FakeUnifiedPushPlatform(
          distributorsResult: ['org.a', 'org.b'],
        );
        UnifiedPushPlatform.instance = fake;
        final useCase = PushUseCase(BareChatBackend());

        expect(await useCase.availableDistributors(), ['org.a', 'org.b']);
      },
    );

    test('currentDistributor forwards to UnifiedPush.getDistributor', () async {
      final fake = _FakeUnifiedPushPlatform(
        currentDistributorResult: 'org.unifiedpush.distributor.ntfy',
      );
      UnifiedPushPlatform.instance = fake;
      final useCase = PushUseCase(BareChatBackend());

      expect(
        await useCase.currentDistributor(),
        'org.unifiedpush.distributor.ntfy',
      );
    });

    test(
      'chooseDistributor saves the pick and registers with it directly '
      '(so the app never silently switches away from an explicit choice)',
      () async {
        final fake = _FakeUnifiedPushPlatform();
        UnifiedPushPlatform.instance = fake;
        final useCase = PushUseCase(BareChatBackend());

        await useCase.chooseDistributor('org.unifiedpush.distributor.ntfy');

        expect(fake.calls, ['saveDistributor', 'register']);
        expect(fake.savedDistributor, 'org.unifiedpush.distributor.ntfy');
        expect(fake.registeredInstance, 'default');
      },
    );
  });

  // REQ-PUSH-027: quick actions (Reply / Mark as read) dispatched from the
  // notification response callback, without opening the app.
  group('handleNotificationResponse (quick actions)', () {
    test('a plain tap with no action opens the room (payload = roomId)', () {
      final useCase = PushUseCase(BareChatBackend());
      String? tapped;
      useCase.onNotificationTap = (id, eventId) => tapped = id;

      useCase.handleNotificationResponse(
        const NotificationResponse(
          notificationResponseType:
              NotificationResponseType.selectedNotification,
          payload: '!room:localhost',
        ),
      );

      expect(tapped, '!room:localhost');
    });

    // REQ-PUSH-001: a payload carrying an eventId must forward it to
    // onNotificationTap (not just the roomId) so the caller can scroll to
    // and highlight the specific message the notification was about.
    // covers: REQ-PUSH-001
    test(
      'a tap on a payload carrying an eventId opens the room and forwards the eventId',
      () {
        final useCase = PushUseCase(BareChatBackend());
        String? tappedRoom;
        String? tappedEvent;
        useCase.onNotificationTap = (id, eventId) {
          tappedRoom = id;
          tappedEvent = eventId;
        };

        useCase.handleNotificationResponse(
          const NotificationResponse(
            notificationResponseType:
                NotificationResponseType.selectedNotification,
            payload: '!room:localhost|\$event1',
          ),
        );

        expect(tappedRoom, '!room:localhost');
        expect(tappedEvent, '\$event1');
      },
    );

    // covers: REQ-PUSH-001
    test('a tap on a room-only payload forwards a null eventId', () {
      final useCase = PushUseCase(BareChatBackend());
      String? tappedEvent = 'unset';
      useCase.onNotificationTap = (id, eventId) => tappedEvent = eventId;

      useCase.handleNotificationResponse(
        const NotificationResponse(
          notificationResponseType:
              NotificationResponseType.selectedNotification,
          payload: '!room:localhost',
        ),
      );

      expect(tappedEvent, isNull);
    });

    test('an empty payload is ignored (no tap callback firing)', () {
      final useCase = PushUseCase(BareChatBackend());
      var called = false;
      useCase.onNotificationTap = (_, _) => called = true;

      useCase.handleNotificationResponse(
        const NotificationResponse(
          notificationResponseType:
              NotificationResponseType.selectedNotification,
          payload: '',
        ),
      );

      expect(called, isFalse);
    });

    test('a "mark_read" action does not also open the room, and never throws '
        'even when the backend has no active session', () async {
      final useCase = PushUseCase(BareChatBackend());
      var tapped = false;
      useCase.onNotificationTap = (_, _) => tapped = true;

      useCase.handleNotificationResponse(
        const NotificationResponse(
          notificationResponseType:
              NotificationResponseType.selectedNotificationAction,
          actionId: 'mark_read',
          payload: '!room:localhost|\$event1',
        ),
      );
      // The action runs fire-and-forget inside the handler; let it settle.
      await Future<void>.delayed(Duration.zero);

      expect(
        tapped,
        isFalse,
        reason: 'a quick action must not also switch screens (#737-style)',
      );
    });

    test(
      'a "reply" action with blank input does nothing and never throws',
      () async {
        final useCase = PushUseCase(BareChatBackend());
        var tapped = false;
        useCase.onNotificationTap = (_, _) => tapped = true;

        useCase.handleNotificationResponse(
          const NotificationResponse(
            notificationResponseType:
                NotificationResponseType.selectedNotificationAction,
            actionId: 'reply',
            input: '   ',
            payload: '!room:localhost',
          ),
        );
        await Future<void>.delayed(Duration.zero);

        expect(tapped, isFalse);
      },
    );

    test(
      'a "reply" action with real text never throws even without an active session',
      () async {
        final useCase = PushUseCase(BareChatBackend());

        useCase.handleNotificationResponse(
          const NotificationResponse(
            notificationResponseType:
                NotificationResponseType.selectedNotificationAction,
            actionId: 'reply',
            input: 'On my way',
            payload: '!room:localhost',
          ),
        );
        // Just needs to not throw synchronously or in the fire-and-forget task.
        await Future<void>.delayed(Duration.zero);
      },
    );
  });

  // REQ-PUSH-001 (#41/#117/#210/#636): recovering a notification tap that
  // launched the app from fully killed, via getNotificationAppLaunchDetails
  // instead of the live onDidReceiveNotificationResponse callback (which
  // never re-fires for a cold launch). NotificationAppLaunchDetails is a
  // plain constructible data class, so this is exercised directly without
  // a real platform channel or an actual cold start.
  // covers: REQ-PUSH-001
  group('handleLaunchDetails (cold-launch notification tap)', () {
    test(
      'app launched via a plain notification tap opens the room and forwards the eventId',
      () {
        final useCase = PushUseCase(BareChatBackend());
        String? tappedRoom;
        String? tappedEvent;
        useCase.onNotificationTap = (id, eventId) {
          tappedRoom = id;
          tappedEvent = eventId;
        };

        useCase.handleLaunchDetails(
          const NotificationAppLaunchDetails(
            true,
            notificationResponse: NotificationResponse(
              notificationResponseType:
                  NotificationResponseType.selectedNotification,
              payload: '!room:localhost|\$event1',
            ),
          ),
        );

        expect(tappedRoom, '!room:localhost');
        expect(tappedEvent, '\$event1');
      },
    );

    test(
      'app launched via a quick action still runs that action, not onNotificationTap',
      () async {
        final useCase = PushUseCase(BareChatBackend());
        var tapped = false;
        useCase.onNotificationTap = (_, _) => tapped = true;

        useCase.handleLaunchDetails(
          const NotificationAppLaunchDetails(
            true,
            notificationResponse: NotificationResponse(
              notificationResponseType:
                  NotificationResponseType.selectedNotificationAction,
              actionId: 'mark_read',
              payload: '!room:localhost|\$event1',
            ),
          ),
        );
        await Future<void>.delayed(Duration.zero);

        expect(tapped, isFalse);
      },
    );

    test('app launched normally (not via a notification) does nothing', () {
      final useCase = PushUseCase(BareChatBackend());
      var called = false;
      useCase.onNotificationTap = (_, _) => called = true;

      useCase.handleLaunchDetails(const NotificationAppLaunchDetails(false));

      expect(called, isFalse);
    });

    test(
      'launch details with didNotificationLaunchApp=true but no response does nothing and never throws',
      () {
        final useCase = PushUseCase(BareChatBackend());
        var called = false;
        useCase.onNotificationTap = (_, _) => called = true;

        useCase.handleLaunchDetails(const NotificationAppLaunchDetails(true));

        expect(called, isFalse);
      },
    );

    test(
      'null launch details (plugin unavailable) does nothing and never throws',
      () {
        final useCase = PushUseCase(BareChatBackend());
        expect(() => useCase.handleLaunchDetails(null), returnsNormally);
      },
    );
  });

  // REQ-PUSH-030: `getNotificationAppLaunchDetails()` has no implementation
  // on Linux (the platform-interface base class declares it as an
  // UnimplementedError; flutter_local_notifications_linux never overrides
  // it), and it used to sit unguarded inside init()'s one big try block —
  // so on Linux it threw past the Android notification-permission request
  // that follows it, AND logged the same unactionable line on every single
  // app start, since init() runs once per launch.
  //
  // Driven through `readLaunchDetails`, which takes the fetch as a
  // parameter: the plugin instance itself is a hard-coded final field with
  // no injection seam, and its real `initialize()` cannot run in this
  // sandbox at all, so init() can never reach this call here. The outcome
  // enum is what makes "expected, silent" distinguishable from "real
  // failure, logged" without scraping debugPrint output.
  // covers: REQ-PUSH-030
  group(
    'readLaunchDetails (REQ-PUSH-030: unsupported platform must not be fatal or noisy)',
    () {
      test(
        'an UnimplementedError (Linux) is expected: no throw, and not logged',
        () async {
          final useCase = PushUseCase(BareChatBackend());
          var tapped = false;
          useCase.onNotificationTap = (_, _) => tapped = true;

          final outcome = await useCase.readLaunchDetails(
            () async => throw UnimplementedError(
              'getNotificationAppLaunchDetails() has not been implemented.',
            ),
          );

          expect(outcome, LaunchDetailsOutcome.unsupported);
          expect(tapped, isFalse);
        },
      );

      test('a MissingPluginException is treated the same way', () async {
        final useCase = PushUseCase(BareChatBackend());

        final outcome = await useCase.readLaunchDetails(
          () async => throw MissingPluginException(
            'No implementation found for method getNotificationAppLaunchDetails',
          ),
        );

        expect(outcome, LaunchDetailsOutcome.unsupported);
      });

      // The half that keeps this fix from becoming a worse bug than the one it
      // fixes: a genuine failure on a platform that DOES implement this call
      // (Android/iOS/macOS) loses a real cold-launch tap, and must not be
      // silently absorbed into the same "expected on Linux" bucket.
      test(
        'any other error is still reported as a real failure, not swallowed as expected',
        () async {
          final useCase = PushUseCase(BareChatBackend());

          final outcome = await useCase.readLaunchDetails(
            () async =>
                throw PlatformException(code: 'INTERNAL', message: 'boom'),
          );

          expect(outcome, LaunchDetailsOutcome.failed);
        },
      );

      test(
        'a working fetch still routes a real cold-launch tap through handleLaunchDetails',
        () async {
          // Negative control: proves the try/catch above did not break, or quietly
          // skip, the path this call exists for in the first place (REQ-PUSH-001).
          final useCase = PushUseCase(BareChatBackend());
          String? tappedRoom;
          String? tappedEvent;
          useCase.onNotificationTap = (id, eventId) {
            tappedRoom = id;
            tappedEvent = eventId;
          };

          final outcome = await useCase.readLaunchDetails(
            () async => const NotificationAppLaunchDetails(
              true,
              notificationResponse: NotificationResponse(
                notificationResponseType:
                    NotificationResponseType.selectedNotification,
                payload: '!room:localhost|\$event1',
              ),
            ),
          );

          expect(outcome, LaunchDetailsOutcome.handled);
          expect(tappedRoom, '!room:localhost');
          expect(tappedEvent, '\$event1');
        },
      );

      test(
        'a null result (nothing to recover) is handled, not a failure',
        () async {
          final useCase = PushUseCase(BareChatBackend());
          expect(
            await useCase.readLaunchDetails(() async => null),
            LaunchDetailsOutcome.handled,
          );
        },
      );
    },
  );

  // REQ-PUSH-005/006/015: a raw UnifiedPush message must wake the sync loop
  // (not just log it) so an incoming push actually surfaces a notification
  // instead of silently doing nothing — see wakeSyncForPush's own doc
  // comment for why the full UnifiedPush plugin round trip can't be driven
  // in this sandbox (Platform.isLinux short-circuits before the platform
  // channel is ever touched, with no linuxOptions passed).
  // covers: REQ-PUSH-005
  // covers: REQ-PUSH-006
  test(
    'wakeSyncForPush never throws when there is no active session to wake',
    () {
      final useCase = PushUseCase(BareChatBackend());
      expect(useCase.wakeSyncForPush, returnsNormally);
    },
  );

  // REQ-PUSH-015: registerMatrixPusher is the real onNewEndpoint call site —
  // the request shape and the gateway-URL derivation it relies on are pinned
  // by the core's own cargo tests (native/barechat_core/src/pushers.rs).
  // This just proves the wiring itself never lets an exception escape when
  // there's no active session to send from — the same "no active session"
  // contract wakeSyncForPush's own test above covers.
  // covers: REQ-PUSH-015
  test(
    'registerMatrixPusher never throws when there is no active session (REQ-PUSH-015)',
    () async {
      final useCase = PushUseCase(BareChatBackend());
      await expectLater(
        useCase.registerMatrixPusher('https://push.example/x'),
        completes,
      );
    },
  );

  // REQ-PUSH-027: notification quick actions ("Reply"/"Mark as read") when
  // the OS has fully killed the app process. The real killed-process +
  // plugin-spawned-background-isolate dispatch cannot be driven in this
  // sandbox (no device, no way to kill this test process and re-invoke a
  // native callback against it) — these tests instead drive
  // handleBackgroundNotificationResponse directly, as a plain Dart function,
  // with a fake backend injected via its [backendFactory] parameter. That
  // proves the handler's own logic (which action does what, cleanup
  // happens on every exit path, no-op cases never throw) without claiming
  // anything about real device behavior.
  // covers: REQ-PUSH-027
  group('handleBackgroundNotificationResponse (REQ-PUSH-027)', () {
    test(
      'mark_read calls markRead with the payload\'s roomId/eventId, cancels the notification, and disposes the backend',
      () async {
        final backend = _FakeBackgroundBackend();
        String? cancelled;

        await handleBackgroundNotificationResponse(
          const NotificationResponse(
            notificationResponseType:
                NotificationResponseType.selectedNotificationAction,
            actionId: 'mark_read',
            payload: '!room:localhost|\$event1',
          ),
          backendFactory: () async => backend,
          cancelNotification: (roomId) => cancelled = roomId,
        );

        expect(backend.calls, ['markRead', 'dispose']);
        expect(backend.markReadRoomId, '!room:localhost');
        expect(backend.markReadEventId, '\$event1');
        expect(cancelled, '!room:localhost');
        expect(backend.disposed, isTrue);
      },
    );

    test(
      'mark_read with no eventId still cancels the notification (matches the foreground handler\'s own semantics) but never calls markRead',
      () async {
        final backend = _FakeBackgroundBackend();
        String? cancelled;

        await handleBackgroundNotificationResponse(
          const NotificationResponse(
            notificationResponseType:
                NotificationResponseType.selectedNotificationAction,
            actionId: 'mark_read',
            payload: '!room:localhost',
          ),
          backendFactory: () async => backend,
          cancelNotification: (roomId) => cancelled = roomId,
        );

        expect(backend.calls, ['dispose']);
        expect(cancelled, '!room:localhost');
      },
    );

    test(
      'reply sends the trimmed input as a real m.text message, cancels the notification, and disposes the backend',
      () async {
        final backend = _FakeBackgroundBackend();
        String? cancelled;

        await handleBackgroundNotificationResponse(
          const NotificationResponse(
            notificationResponseType:
                NotificationResponseType.selectedNotificationAction,
            actionId: 'reply',
            input: '  On my way  ',
            payload: '!room:localhost',
          ),
          backendFactory: () async => backend,
          cancelNotification: (roomId) => cancelled = roomId,
        );

        expect(backend.calls, ['sendMessage', 'dispose']);
        expect(backend.sentRoomId, '!room:localhost');
        expect(jsonDecode(backend.sentBody!), {
          'body': 'On my way',
          'msgtype': 'm.text',
        });
        expect(cancelled, '!room:localhost');
      },
    );

    test(
      'reply with blank input sends nothing, cancels nothing, but still disposes the backend',
      () async {
        final backend = _FakeBackgroundBackend();
        var cancelCalled = false;

        await handleBackgroundNotificationResponse(
          const NotificationResponse(
            notificationResponseType:
                NotificationResponseType.selectedNotificationAction,
            actionId: 'reply',
            input: '   ',
            payload: '!room:localhost',
          ),
          backendFactory: () async => backend,
          cancelNotification: (_) => cancelCalled = true,
        );

        expect(backend.calls, ['dispose']);
        expect(cancelCalled, isFalse);
      },
    );

    test(
      'a plain tap (no actionId) never constructs a backend at all',
      () async {
        var factoryCalled = false;

        await handleBackgroundNotificationResponse(
          const NotificationResponse(
            notificationResponseType:
                NotificationResponseType.selectedNotification,
            payload: '!room:localhost',
          ),
          backendFactory: () async {
            factoryCalled = true;
            return _FakeBackgroundBackend();
          },
        );

        expect(factoryCalled, isFalse);
      },
    );

    test('an empty payload never constructs a backend at all', () async {
      var factoryCalled = false;

      await handleBackgroundNotificationResponse(
        const NotificationResponse(
          notificationResponseType:
              NotificationResponseType.selectedNotificationAction,
          actionId: 'mark_read',
          payload: '',
        ),
        backendFactory: () async {
          factoryCalled = true;
          return _FakeBackgroundBackend();
        },
      );

      expect(factoryCalled, isFalse);
    });

    test(
      'no session (backendFactory returns null, e.g. never logged in / logged out) no-ops without throwing',
      () async {
        var cancelCalled = false;

        await expectLater(
          handleBackgroundNotificationResponse(
            const NotificationResponse(
              notificationResponseType:
                  NotificationResponseType.selectedNotificationAction,
              actionId: 'mark_read',
              payload: '!room:localhost|\$event1',
            ),
            backendFactory: () async => null,
            cancelNotification: (_) => cancelCalled = true,
          ),
          completes,
        );

        expect(cancelCalled, isFalse);
      },
    );

    test(
      'FFI init failure (backendFactory throws, e.g. a corrupted db) is caught, not rethrown',
      () async {
        await expectLater(
          handleBackgroundNotificationResponse(
            const NotificationResponse(
              notificationResponseType:
                  NotificationResponseType.selectedNotificationAction,
              actionId: 'mark_read',
              payload: '!room:localhost|\$event1',
            ),
            backendFactory: () async => throw Exception('db open failed'),
          ),
          completes,
        );
      },
    );

    test(
      'markRead throwing mid-action is caught, and the backend is still disposed (no leaked native handle)',
      () async {
        final backend = _FakeBackgroundBackend(
          throwOnMarkRead: Exception('ffi call failed'),
        );

        await expectLater(
          handleBackgroundNotificationResponse(
            const NotificationResponse(
              notificationResponseType:
                  NotificationResponseType.selectedNotificationAction,
              actionId: 'mark_read',
              payload: '!room:localhost|\$event1',
            ),
            backendFactory: () async => backend,
          ),
          completes,
        );

        expect(
          backend.disposed,
          isTrue,
          reason:
              'a background isolate must never leak a lock on the SQLCipher db file',
        );
      },
    );

    test(
      'sendMessage throwing mid-action is caught, and the backend is still disposed (no leaked native handle)',
      () async {
        final backend = _FakeBackgroundBackend(
          throwOnSendMessage: Exception('ffi call failed'),
        );

        await expectLater(
          handleBackgroundNotificationResponse(
            const NotificationResponse(
              notificationResponseType:
                  NotificationResponseType.selectedNotificationAction,
              actionId: 'reply',
              input: 'On my way',
              payload: '!room:localhost',
            ),
            backendFactory: () async => backend,
          ),
          completes,
        );

        expect(
          backend.disposed,
          isTrue,
          reason:
              'a background isolate must never leak a lock on the SQLCipher db file',
        );
      },
    );

    test(
      'notificationBackgroundHandler (the actual plugin-facing entry point) never throws synchronously',
      () {
        // This only proves the top-level pragma'd function is wired correctly
        // and doesn't blow up synchronously (it fires the real work
        // fire-and-forget via unawaited) — it cannot prove DartPluginRegistrant
        // actually re-registers plugins on a real device, since that requires
        // the real native side this sandbox doesn't have.
        expect(
          () => notificationBackgroundHandler(
            const NotificationResponse(
              notificationResponseType:
                  NotificationResponseType.selectedNotificationAction,
              actionId: 'mark_read',
              payload: '!room:localhost|\$event1',
            ),
          ),
          returnsNormally,
        );
      },
    );
  });

  // Same real-native-library technique account_manager_test.dart already
  // uses (soAvailable gate): unlike the group above (which injects a fake
  // MatrixBackend and never touches FFI at all), this drives
  // handleBackgroundNotificationResponse's actual default path — a real
  // RustSdkBackend against a real temp on-disk store, through
  // libbarechat_core.so — to prove the "no session" no-op is a genuine
  // property of the real FFI round trip, not just of the test double. Still
  // not a killed-process/real-background-isolate test (see this group's own
  // intro comment above); just the strongest verification this sandbox can
  // give for the real backend-construction path in _defaultBackgroundBackend.
  // covers: REQ-PUSH-027
  group(
    'handleBackgroundNotificationResponse against the real native library (REQ-PUSH-027)',
    () {
      const soPath = 'native/barechat_core/target/debug/libbarechat_core.so';
      final soAvailable = File(soPath).existsSync();

      test(
        'no session on disk (and, in this offline sandbox, no reachable homeserver either): '
        'the real backend construction path no-ops cleanly instead of throwing or hanging',
        () async {
          final docsDir = await Directory.systemTemp.createTemp(
            'push_usecase_bg_test_',
          );
          addTearDown(() => docsDir.delete(recursive: true));
          PathProviderPlatform.instance = _FakePathProvider(docsDir.path);

          // No backendFactory override here — this exercises the real default
          // (_defaultBackgroundBackend), i.e. the actual code path a real
          // background isolate would run.
          await expectLater(
            handleBackgroundNotificationResponse(
              const NotificationResponse(
                notificationResponseType:
                    NotificationResponseType.selectedNotificationAction,
                actionId: 'mark_read',
                payload: '!room:localhost|\$event1',
              ),
            ),
            completes,
          );
        },
        skip: soAvailable
            ? false
            : 'SKIP: $soPath not built — run native/build.sh first',
      );
    },
  );

  // REQ-PUSH-027: _defaultBackgroundBackend used to always resolve the
  // single/primary-account db path, never consulting AccountManager's own
  // persisted active-account index — so a quick action arriving while a
  // secondary account was active acted against the wrong (or no) session in
  // the background. resolveBackgroundDbPath is the pure-ish fix for that,
  // split out (same reasoning chat_view.dart's buildMentionSuggestions/
  // applyMentionSuggestion were split out of BCChatViewController for) so it
  // can be driven directly against SharedPreferences.setMockInitialValues —
  // the same technique account_manager_test.dart uses to drive AccountManager
  // itself — without needing a real logged-in session or the native library
  // at all: this only tests path *resolution*, not FFI/backend behavior.
  group(
    'resolveBackgroundDbPath (REQ-PUSH-027: background quick action must target the ACTIVE account)',
    () {
      const docsDirPath = '/fake/docs';
      const primaryDbPath = '$docsDirPath/barechat.db';

      test(
        'no accounts persisted at all (fresh install / never used multi-account) falls back to the primary db path',
        () async {
          SharedPreferences.setMockInitialValues({});

          final result = await resolveBackgroundDbPath(docsDirPath);

          expect(result, primaryDbPath);
        },
      );

      test(
        'active index pointing at a real non-primary account resolves THAT account\'s own dbPath',
        () async {
          SharedPreferences.setMockInitialValues({
            'accounts': [
              '@alice:localhost\u0001https://alice.example\u0001$primaryDbPath',
              '@bob:localhost\u0001https://bob.example\u0001$docsDirPath/barechat_999.db',
            ],
            'active_account': 1,
          });

          final result = await resolveBackgroundDbPath(docsDirPath);

          expect(
            result,
            '$docsDirPath/barechat_999.db',
            reason:
                'a background quick action must act on whichever account is actually active, '
                'not always the primary one',
          );
        },
      );

      test(
        'active index of 0 (the common case, only one account ever added) still resolves that account\'s own dbPath',
        () async {
          SharedPreferences.setMockInitialValues({
            'accounts': [
              '@alice:localhost\u0001https://alice.example\u0001$primaryDbPath',
            ],
            'active_account': 0,
          });

          final result = await resolveBackgroundDbPath(docsDirPath);

          expect(result, primaryDbPath);
        },
      );

      test(
        'active index out of bounds (the accounts list shrank since it was saved, e.g. an account was '
        'removed) falls back to the primary db path instead of crashing or indexing out of range',
        () async {
          SharedPreferences.setMockInitialValues({
            'accounts': [
              '@alice:localhost\u0001https://alice.example\u0001$primaryDbPath',
              '@bob:localhost\u0001https://bob.example\u0001$docsDirPath/barechat_999.db',
            ],
            'active_account': 5,
          });

          final result = await resolveBackgroundDbPath(docsDirPath);

          expect(result, primaryDbPath);
        },
      );

      test(
        'a negative active index (never expected, but not a crash guard to skip) also falls back to the primary db path',
        () async {
          SharedPreferences.setMockInitialValues({
            'accounts': [
              '@alice:localhost\u0001https://alice.example\u0001$primaryDbPath',
            ],
            'active_account': -1,
          });

          final result = await resolveBackgroundDbPath(docsDirPath);

          expect(result, primaryDbPath);
        },
      );

      test(
        'an older-format persisted entry with no dbPath recorded falls back to the same '
        'barechat_<userId.hashCode.abs()>.db derivation AccountManager._dbFor uses',
        () async {
          const userId = '@legacy:localhost';
          SharedPreferences.setMockInitialValues({
            'accounts': [
              userId,
            ], // pre-dbPath format: just the bare userId, no separators at all
            'active_account': 0,
          });

          final result = await resolveBackgroundDbPath(docsDirPath);

          expect(result, '$docsDirPath/barechat_${userId.hashCode.abs()}.db');
        },
      );
    },
  );

  // REQ-AUTH-004/REQ-PUSH-008: multi-account push. The killed-process gap
  // this closes: before this, only a single anonymous "default" UnifiedPush
  // instance was ever registered, tied to whichever account happened to be
  // active — every OTHER signed-in account's homeserver never even attempted
  // to push for it, so the OS was never asked to wake this app for it once
  // the whole process was killed. These tests drive the new registration and
  // routing logic directly against a fake UnifiedPushPlatform (the same
  // technique the `completeRegistration` group above already uses), since
  // this Linux test host's real UnifiedPush.initialize() short-circuits
  // before ever touching the platform channel (see this file's very first
  // comment block) and PushUseCase.registerAccountInstance's own Linux guard
  // would otherwise make it impossible to exercise this logic here at all.
  // covers: REQ-AUTH-004
  // covers: REQ-PUSH-008
  group('registerAccountInstanceUnguarded/unregisterAccountInstanceUnguarded '
      '(REQ-AUTH-004/REQ-PUSH-008: one UnifiedPush instance per account)', () {
    test(
      'registering several accounts creates distinct instances, not one shared/overwritten one',
      () async {
        final fake = _FakeUnifiedPushPlatform();
        UnifiedPushPlatform.instance = fake;
        final useCase = PushUseCase(BareChatBackend());

        await useCase.registerAccountInstanceUnguarded('@alice:localhost');
        await useCase.registerAccountInstanceUnguarded('@bob:localhost');
        await useCase.registerAccountInstanceUnguarded('@carol:localhost');

        expect(
          fake.registeredInstances,
          ['@alice:localhost', '@bob:localhost', '@carol:localhost'],
          reason:
              'each signed-in account must get its own named instance — a single shared '
              '"default" instance is exactly the bug this fix closes',
        );
      },
    );

    test(
      'registration failure for one account (e.g. offline) is caught, never thrown',
      () async {
        UnifiedPushPlatform.instance = _ThrowingUnifiedPushPlatform();
        final useCase = PushUseCase(BareChatBackend());

        await expectLater(
          useCase.registerAccountInstanceUnguarded('@alice:localhost'),
          completes,
        );
      },
    );

    test(
      'unregisterAccountInstanceUnguarded undoes a specific account\'s registration '
      '(REQ-AUTH-006 account removal) without touching any other',
      () async {
        final fake = _FakeUnifiedPushPlatform();
        UnifiedPushPlatform.instance = fake;
        final useCase = PushUseCase(BareChatBackend());
        await useCase.registerAccountInstanceUnguarded('@alice:localhost');
        await useCase.registerAccountInstanceUnguarded('@bob:localhost');

        await useCase.unregisterAccountInstanceUnguarded('@alice:localhost');

        expect(fake.unregisteredInstances, ['@alice:localhost']);
      },
    );

    test('unregistration failure is caught, never thrown', () async {
      UnifiedPushPlatform.instance = _ThrowingUnifiedPushPlatform();
      final useCase = PushUseCase(BareChatBackend());

      await expectLater(
        useCase.unregisterAccountInstanceUnguarded('@alice:localhost'),
        completes,
      );
    });
  });

  // covers: REQ-AUTH-004
  // covers: REQ-PUSH-008
  group(
    'routeNewEndpointForInstance (REQ-AUTH-004/REQ-PUSH-008: pusher registration per account)',
    () {
      test('the active account\'s own instance registers via the active backend, '
          'never consulting sendPusherForAccount', () async {
        final useCase = PushUseCase(BareChatBackend());
        var senderCalled = false;
        useCase.sendPusherForAccount = (userId, request) async {
          senderCalled = true;
          return null;
        };

        // BareChatBackend().userId is null (never logged in in this test) —
        // the empty-string instance and the literal "default" instance both
        // count as "the active account" regardless of what that null happens
        // to be, matching _isActiveInstance's own doc.
        await expectLater(
          useCase.routeNewEndpointForInstance(
            'https://push.example/a',
            'default',
          ),
          completes,
        );
        await expectLater(
          useCase.routeNewEndpointForInstance('https://push.example/b', ''),
          completes,
        );

        expect(
          senderCalled,
          isFalse,
          reason:
              'the active-account path must never delegate to the multi-account sender',
        );
      });

      test(
        'a background account\'s own instance sends through ITS sender, not the active account\'s',
        () async {
          final useCase = PushUseCase(BareChatBackend());
          String? seenInstance;
          Map<String, dynamic>? seenRequest;
          useCase.sendPusherForAccount = (userId, request) async {
            seenInstance = userId;
            seenRequest = request;
            return {'ok': true};
          };

          await expectLater(
            useCase.routeNewEndpointForInstance(
              'https://push.example/bob',
              '@bob:localhost',
            ),
            completes,
          );

          expect(
            seenInstance,
            '@bob:localhost',
            reason:
                'the endpoint must be routed to the account named by instance, not the active one',
          );
          expect(seenRequest!['pushkey'], 'https://push.example/bob');
          expect(seenRequest!['app_id'], 'io.uniwebs.push');
          expect(seenRequest!['device_display_name'], 'BareChat');
        },
      );

      test(
        'an unrecognized instance (sender returns null) falls back to the active-backend path '
        'instead of silently dropping the endpoint',
        () async {
          final useCase = PushUseCase(BareChatBackend());
          var senderCalled = false;
          useCase.sendPusherForAccount = (userId, request) async {
            senderCalled = true;
            return null;
          };

          await expectLater(
            useCase.routeNewEndpointForInstance(
              'https://push.example/stray',
              '@stray:localhost',
            ),
            completes,
          );

          expect(senderCalled, isTrue);
        },
      );

      test(
        'no sender wired at all still falls back to the active-backend path without throwing',
        () async {
          final useCase = PushUseCase(BareChatBackend());

          await expectLater(
            useCase.routeNewEndpointForInstance(
              'https://push.example/x',
              '@someone:localhost',
            ),
            completes,
          );
        },
      );
    },
  );

  // covers: REQ-AUTH-004
  // covers: REQ-PUSH-008
  group(
    'routeMessageForInstance (REQ-AUTH-004/REQ-PUSH-008: killed-process wake-up per account)',
    () {
      test('the active account\'s own instance wakes the active backend\'s sync, '
          'never consulting wakeBackgroundAccountForPush', () async {
        final useCase = PushUseCase(BareChatBackend());
        var backgroundWakeCalled = false;
        useCase.wakeBackgroundAccountForPush = (userId) async {
          backgroundWakeCalled = true;
        };

        await expectLater(
          useCase.routeMessageForInstance('default'),
          completes,
        );
        await expectLater(useCase.routeMessageForInstance(''), completes);

        expect(
          backgroundWakeCalled,
          isFalse,
          reason:
              'the active-account path must never delegate to the background-account wake hook',
        );
      });

      test(
        'a background account\'s own instance wakes THAT specific account, not the active one',
        () async {
          final useCase = PushUseCase(BareChatBackend());
          String? wokenUserId;
          useCase.wakeBackgroundAccountForPush = (userId) async {
            wokenUserId = userId;
          };

          await useCase.routeMessageForInstance('@bob:localhost');

          expect(
            wokenUserId,
            '@bob:localhost',
            reason:
                'a killed-process push naming a background account must wake THAT account, '
                'not whichever one happens to be active',
          );
        },
      );

      test(
        'no wakeBackgroundAccountForPush hook wired at all is a safe no-op, never throws',
        () async {
          final useCase = PushUseCase(BareChatBackend());

          await expectLater(
            useCase.routeMessageForInstance('@someone:localhost'),
            completes,
          );
        },
      );

      test(
        'wakeBackgroundAccountForPush throwing is caught, never propagated',
        () async {
          final useCase = PushUseCase(BareChatBackend());
          useCase.wakeBackgroundAccountForPush = (userId) async {
            throw Exception('sync wake failed');
          };

          await expectLater(
            useCase.routeMessageForInstance('@bob:localhost'),
            completes,
          );
        },
      );
    },
  );

  test('Android without a distributor: nothing that opens the connector '
      'database is called', () async {
    final platform = _FakeUnifiedPushPlatform();
    UnifiedPushPlatform.instance = platform;
    final push = PushUseCase(BareChatBackend())..isAndroid = true;
    await push.init();
    expect(await push.currentDistributor(), isNull);
    await push.unregisterAccountInstance('@a:localhost');
    expect(platform.calls.toSet(), {'getDistributors'});
    expect(platform.unregisteredInstances, isEmpty);
  });
}
