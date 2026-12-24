// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// What runs by itself belongs to the account it was started from: a call
// engine to the core it was made for, live location until that account is
// left.

import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator_platform_interface/geolocator_platform_interface.dart';

import 'package:barechat/barechat/domain/call_usecase.dart';
import 'package:barechat/barechat/domain/location_beacon_usecase.dart';

import '../mocks/mock_matrix_backend.dart';

class _Here extends GeolocatorPlatform {
  @override
  Future<bool> isLocationServiceEnabled() async => true;
  @override
  Future<LocationPermission> checkPermission() async =>
      LocationPermission.whileInUse;
  @override
  Future<Position> getCurrentPosition({
    LocationSettings? locationSettings,
  }) async => Position(
    latitude: 1,
    longitude: 2,
    timestamp: DateTime(2026),
    accuracy: 1,
    altitude: 0,
    altitudeAccuracy: 0,
    heading: 0,
    headingAccuracy: 0,
    speed: 0,
    speedAccuracy: 0,
  );
}

class _Shares extends MockMatrixBackend {
  final stopped = <String>[];
  @override
  Future<String?> startLocationBeacon(
    String roomId,
    String description,
    int timeoutMs,
  ) async => r'$info';
  @override
  Future<String?> sendBeaconUpdate(
    String roomId,
    String beaconInfoEventId,
    String geoUri,
  ) async => r'$point';
  @override
  Future<String?> stopLocationBeacon(String roomId) async {
    stopped.add(roomId);
    return r'$over';
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('another core gets another call engine', () {
    CallUseCase.resetForTesting();
    final first = MockMatrixBackend();
    final engine = CallUseCase(first);
    expect(identical(CallUseCase(first), engine), isTrue);
    expect(identical(CallUseCase(MockMatrixBackend()), engine), isFalse);
    CallUseCase.resetForTesting();
  });

  test('leaving an account ends every live location share', () async {
    GeolocatorPlatform.instance = _Here();
    final core = _Shares();
    final beacon = LocationBeaconUseCase(core);
    await beacon.start('!a', duration: const Duration(minutes: 15));
    await beacon.start('!b', duration: const Duration(minutes: 15));
    await beacon.stopAll();
    expect(core.stopped, ['!a', '!b']);
    expect(beacon.hasAnyActive, isFalse);
  });
}
