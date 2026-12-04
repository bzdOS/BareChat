// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-CHAT-046/REQ-MISC-006: unit tests for LocationBeaconUseCase's real
// (non-platform-channel) logic — permission gating, the `m.beacon_info`/
// `m.beacon` send sequence, periodic sampling, and manual/automatic stop.
// GeolocatorPlatform.instance is swapped for a fake (same pattern
// theme_settings_wallpaper_test.dart already uses for ImagePickerPlatform),
// and the Matrix backend is swapped for a fake MatrixBackend (same pattern
// call_usecase_test.dart already uses for CallUseCase) — neither needs a
// real platform channel or a real homeserver, so this runs in plain
// `flutter test`. The real wire shape (does a real `m.beacon_info`/
// `m.beacon` actually land on a homeserver) is instead verified live by
// tool/e2e_server_check.dart.
import 'package:barechat/barechat/domain/location_beacon_usecase.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:geolocator_platform_interface/geolocator_platform_interface.dart';

class _FakeLocationBackend implements MatrixBackend {
  final List<Map<String, dynamic>> startCalls = [];
  final List<Map<String, dynamic>> updateCalls = [];
  final List<String> stopCalls = [];
  int _n = 0;

  @override
  Future<String?> startLocationBeacon(
    String roomId,
    String description,
    int timeoutMs,
  ) async {
    startCalls.add({
      'roomId': roomId,
      'description': description,
      'timeoutMs': timeoutMs,
    });
    return 'beacon_info_${++_n}';
  }

  @override
  Future<String?> sendBeaconUpdate(
    String roomId,
    String beaconInfoEventId,
    String geoUri,
  ) async {
    updateCalls.add({
      'roomId': roomId,
      'beaconInfoEventId': beaconInfoEventId,
      'geoUri': geoUri,
    });
    return 'beacon_${++_n}';
  }

  @override
  Future<String?> stopLocationBeacon(String roomId) async {
    stopCalls.add(roomId);
    return 'beacon_info_stop_${++_n}';
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeGeolocator extends GeolocatorPlatform {
  LocationPermission checkResult = LocationPermission.whileInUse;
  LocationPermission requestResult = LocationPermission.whileInUse;
  bool serviceEnabled = true;
  final double lat = 51.5;
  final double lng = -0.1;
  final double accuracy = 5;
  int positionCalls = 0;
  int checkPermissionCalls = 0;
  int requestPermissionCalls = 0;

  @override
  Future<bool> isLocationServiceEnabled() async => serviceEnabled;

  @override
  Future<LocationPermission> checkPermission() async {
    checkPermissionCalls++;
    return checkResult;
  }

  @override
  Future<LocationPermission> requestPermission() async {
    requestPermissionCalls++;
    return requestResult;
  }

  @override
  Future<Position> getCurrentPosition({
    LocationSettings? locationSettings,
  }) async {
    positionCalls++;
    // Nudge the position each call so distinct samples are distinguishable.
    return Position(
      latitude: lat + positionCalls * 0.001,
      longitude: lng,
      timestamp: DateTime.now(),
      accuracy: accuracy,
      altitude: 0,
      altitudeAccuracy: 0,
      heading: 0,
      headingAccuracy: 0,
      speed: 0,
      speedAccuracy: 0,
    );
  }
}

void main() {
  late _FakeLocationBackend backend;
  late _FakeGeolocator geo;

  setUp(() {
    backend = _FakeLocationBackend();
    geo = _FakeGeolocator();
    GeolocatorPlatform.instance = geo;
  });

  group('permission handling', () {
    test(
      'throws LocationPermissionDeniedException when location services are off, '
      'and never touches the backend',
      () async {
        geo.serviceEnabled = false;
        final usecase = LocationBeaconUseCase(backend);

        await expectLater(
          () => usecase.start(
            '!room:localhost',
            duration: const Duration(minutes: 15),
          ),
          throwsA(isA<LocationPermissionDeniedException>()),
        );
        expect(backend.startCalls, isEmpty);
        expect(usecase.activeFor('!room:localhost'), isNull);
      },
    );

    test(
      'throws when permission is denied and stays denied after requesting',
      () async {
        geo.checkResult = LocationPermission.denied;
        geo.requestResult = LocationPermission.denied;
        final usecase = LocationBeaconUseCase(backend);

        await expectLater(
          () => usecase.start(
            '!room:localhost',
            duration: const Duration(minutes: 15),
          ),
          throwsA(isA<LocationPermissionDeniedException>()),
        );
        expect(
          geo.requestPermissionCalls,
          1,
        ); // did try to upgrade, not just give up
        expect(backend.startCalls, isEmpty);
      },
    );

    test('throws a distinct message when permanently denied', () async {
      geo.checkResult = LocationPermission.deniedForever;
      final usecase = LocationBeaconUseCase(backend);

      await expectLater(
        () => usecase.start(
          '!room:localhost',
          duration: const Duration(minutes: 15),
        ),
        throwsA(
          isA<LocationPermissionDeniedException>().having(
            (e) => e.message,
            'message',
            contains('permanently denied'),
          ),
        ),
      );
      // Already permanently denied — no point re-requesting.
      expect(geo.requestPermissionCalls, 0);
    });

    test(
      'requests permission and proceeds once granted, when initially denied',
      () async {
        geo.checkResult = LocationPermission.denied;
        geo.requestResult = LocationPermission.whileInUse;
        final usecase = LocationBeaconUseCase(
          backend,
          sampleInterval: const Duration(hours: 1),
        );

        await usecase.start(
          '!room:localhost',
          duration: const Duration(minutes: 15),
        );

        expect(geo.requestPermissionCalls, 1);
        expect(backend.startCalls, hasLength(1));
      },
    );
  });

  group('starting a share', () {
    test(
      'sends m.beacon_info then an immediate m.beacon update, and tracks it as active',
      () async {
        final usecase = LocationBeaconUseCase(
          backend,
          sampleInterval: const Duration(hours: 1),
        );

        await usecase.start(
          '!room:localhost',
          description: 'On my way',
          duration: const Duration(minutes: 15),
        );

        expect(backend.startCalls, [
          {
            'roomId': '!room:localhost',
            'description': 'On my way',
            'timeoutMs': const Duration(minutes: 15).inMilliseconds,
          },
        ]);
        expect(backend.updateCalls, hasLength(1));
        expect(
          backend.updateCalls.single['beaconInfoEventId'],
          'beacon_info_1',
        );
        expect(
          backend.updateCalls.single['geoUri'],
          startsWith('geo:51.501,-0.1'),
        );
        expect(backend.updateCalls.single['geoUri'], contains(';u=5'));

        final active = usecase.activeFor('!room:localhost');
        expect(active, isNotNull);
        expect(active!.beaconInfoEventId, 'beacon_info_1');
        expect(active.duration, const Duration(minutes: 15));
      },
    );

    test(
      'starting again in the same room replaces the local session without an extra stop event',
      () async {
        final usecase = LocationBeaconUseCase(
          backend,
          sampleInterval: const Duration(hours: 1),
        );

        await usecase.start(
          '!room:localhost',
          duration: const Duration(minutes: 15),
        );
        await usecase.start(
          '!room:localhost',
          duration: const Duration(hours: 1),
        );

        expect(backend.startCalls, hasLength(2));
        // A fresh m.beacon_info with the same state key just overwrites the
        // old one server-side — restarting locally shouldn't also fire an
        // explicit "stop" for the beacon it's replacing.
        expect(backend.stopCalls, isEmpty);
        expect(
          usecase.activeFor('!room:localhost')!.beaconInfoEventId,
          'beacon_info_3',
        );
      },
    );
  });

  group('periodic sampling', () {
    testWidgets('samples and sends a fresh m.beacon update on each tick', (tester) async {
      final usecase = LocationBeaconUseCase(
        backend,
        sampleInterval: const Duration(milliseconds: 20),
      );

      await usecase.start(
        '!room:localhost',
        duration: const Duration(minutes: 15),
      );
      expect(
        backend.updateCalls,
        hasLength(1),
      ); // the immediate one from start()

      await tester.pump(const Duration(milliseconds: 90));
      await usecase.stop(
        '!room:localhost',
      ); // stop before asserting so the timer can't fire again mid-assert

      // At >= 20ms per tick over 90ms, at least a couple more updates should
      // have landed beyond the initial one.
      expect(backend.updateCalls.length, greaterThanOrEqualTo(3));
      expect(
        backend.updateCalls.every(
          (c) => c['beaconInfoEventId'] == 'beacon_info_1',
        ),
        isTrue,
      );
    });

    testWidgets(
      'stopping cancels the periodic timer — no further updates after stop',
      (tester) async {
        final usecase = LocationBeaconUseCase(
          backend,
          sampleInterval: const Duration(milliseconds: 15),
        );
        await usecase.start(
          '!room:localhost',
          duration: const Duration(minutes: 15),
        );
        await usecase.stop('!room:localhost');
        final countAtStop = backend.updateCalls.length;

        await tester.pump(const Duration(milliseconds: 80));

        expect(backend.updateCalls.length, countAtStop);
      },
    );
  });

  group('stopping a share', () {
    test('manual stop sends live:false and clears active state', () async {
      final usecase = LocationBeaconUseCase(
        backend,
        sampleInterval: const Duration(hours: 1),
      );
      await usecase.start(
        '!room:localhost',
        duration: const Duration(minutes: 15),
      );

      await usecase.stop('!room:localhost');

      expect(backend.stopCalls, ['!room:localhost']);
      expect(usecase.activeFor('!room:localhost'), isNull);
    });

    test('stopping a room with no active share is a harmless no-op', () async {
      final usecase = LocationBeaconUseCase(backend);
      await usecase.stop('!room:localhost');
      expect(backend.stopCalls, isEmpty);
    });

    testWidgets(
      'automatic expiry stops the share on its own once the chosen duration elapses',
      (tester) async {
        final usecase = LocationBeaconUseCase(
          backend,
          sampleInterval: const Duration(hours: 1),
        );

        await usecase.start(
          '!room:localhost',
          duration: const Duration(milliseconds: 30),
        );
        expect(usecase.activeFor('!room:localhost'), isNotNull);

        await tester.pump(const Duration(milliseconds: 90));

        expect(usecase.activeFor('!room:localhost'), isNull);
        expect(backend.stopCalls, ['!room:localhost']);
      },
    );
  });

  testWidgets(
    'dispose cancels every room\'s timers so nothing fires after the app tears it down',
    (tester) async {
      final usecase = LocationBeaconUseCase(
        backend,
        sampleInterval: const Duration(milliseconds: 15),
      );
      await usecase.start(
        '!roomA:localhost',
        duration: const Duration(minutes: 15),
      );
      await usecase.start(
        '!roomB:localhost',
        duration: const Duration(minutes: 15),
      );
      final countAtDispose = backend.updateCalls.length;

      usecase.dispose();
      await tester.pump(const Duration(milliseconds: 80));

      expect(backend.updateCalls.length, countAtDispose);
    },
  );
}
