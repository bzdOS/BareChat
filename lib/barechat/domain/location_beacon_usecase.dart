// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// purpose: REQ-CHAT-046/REQ-MISC-006 — MSC3489 live location sharing (a
///   continuously-updating "beacon"), distinct from chat_view.dart's
///   pre-existing one-shot `_sendLocation` (a single manually-typed lat/lng
///   sent once as a plain `m.location` message).
///
/// This is the ONLY place in the app that reads the device's actual GPS —
/// the pre-existing one-shot share never read real location at all (the
/// user typed coordinates into a dialog), so there was no existing
/// location-permission/position-read code to extend; this is genuinely new.
///
/// Scope, explicitly (documented rather than silently assumed): sampling
/// only happens while this device's Dart isolate is alive — same
/// process-liveness caveat [ScheduledSendUseCase] (REQ-CHAT-047) already
/// documents for its own timer. There is no Android foreground service or
/// iOS "Always" background-location entitlement wired up in this pass —
/// only this app's existing "while in use"/"when in use" location
/// permission (already declared in AndroidManifest.xml/Info.plist, see
/// those files' own comments) is requested. Backgrounding the app pauses
/// position updates until it's reopened; recipients can still tell the
/// share is stale because `m.beacon_info` itself carries `ts`+`timeout`
/// (MSC3489's own liveness computation — see message_bubble.dart's beacon
/// rendering), not just from a live update having arrived recently. A
/// genuinely background-capable share (foreground service + "Always"
/// authorization) is a real, separate platform-integration project left
/// for a future pass.
library;

import 'dart:async';

import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';

/// Why [LocationBeaconUseCase.start] could not get a position.
enum LocationDenial { servicesOff, permissionDeniedForever, permissionRequired }

/// Thrown by [LocationBeaconUseCase.start] when location permission isn't
/// granted, or the OS location service itself is off — the UI is expected
/// to catch this and show a real explanation rather than silently doing
/// nothing.
class LocationPermissionDeniedException implements Exception {
  /// English text for logs and tests; the UI shows [reason] in the interface language.
  final String message;
  final LocationDenial reason;
  const LocationPermissionDeniedException(
    this.message, [
    this.reason = LocationDenial.permissionRequired,
  ]);
  @override
  String toString() => message;
}

/// This device's own currently-active outgoing live-location share in a
/// room (never a remote user's beacon — a recipient's view of somebody
/// else's beacon is computed straight from that beacon_info event's own
/// `live`/`ts`/`timeout` fields in message_bubble.dart, no local state
/// needed for that side).
class ActiveBeacon {
  final String roomId;
  final String beaconInfoEventId;
  final DateTime startedAt;
  final Duration duration;
  const ActiveBeacon({
    required this.roomId,
    required this.beaconInfoEventId,
    required this.startedAt,
    required this.duration,
  });

  DateTime get expiresAt => startedAt.add(duration);
}

class _BeaconSession {
  final ActiveBeacon info;
  final Timer sampleTimer;
  final Timer expiryTimer;
  _BeaconSession(this.info, this.sampleTimer, this.expiryTimer);

  void cancelTimers() {
    sampleTimer.cancel();
    expiryTimer.cancel();
  }
}

class LocationBeaconUseCase extends ChangeNotifier {
  final MatrixBackend _backend;
  final Duration sampleInterval;

  /// Takes the [MatrixBackend] interface directly (like `CallUseCase`),
  /// not the `BareChatBackend` facade — so tests can inject a lightweight
  /// fake instead of exercising the real FFI boundary (mirrors
  /// call_usecase_test.dart's `_FakeCallBackend`). [sampleInterval]
  /// defaults to a real 30s cadence; tests inject a much shorter one so a
  /// periodic-sampling assertion doesn't need to wait real wall-clock
  /// minutes.
  LocationBeaconUseCase(
    this._backend, {
    this.sampleInterval = const Duration(seconds: 30),
  });

  final Map<String, _BeaconSession> _sessions = {};

  /// This device's own active beacon in [roomId], or null if none.
  ActiveBeacon? activeFor(String roomId) => _sessions[roomId]?.info;

  bool get hasAnyActive => _sessions.isNotEmpty;

  /// Requests location permission (if not already granted), sends the
  /// initial `m.beacon_info`+`m.beacon` pair, and starts the periodic
  /// sampling loop plus an automatic-stop timer for [duration]. Replaces
  /// any prior local share this device had running in the same room (a
  /// fresh `m.beacon_info` with the same per-user state key simply
  /// overwrites the old one server-side, so there's nothing to explicitly
  /// tear down first beyond this device's own local timers).
  ///
  /// Throws [LocationPermissionDeniedException] on a permission/service
  /// refusal; any backend/FFI failure propagates as-is, same convention as
  /// every other [BareChatBackend] call.
  Future<void> start(
    String roomId, {
    String description = '',
    required Duration duration,
  }) async {
    await _ensurePermission();
    final position = await GeolocatorPlatform.instance.getCurrentPosition();
    _sessions.remove(roomId)?.cancelTimers();
    final beaconInfoEventId = await _backend.startLocationBeacon(
      roomId,
      description,
      duration.inMilliseconds,
    );
    if (beaconInfoEventId == null || beaconInfoEventId.isEmpty) {
      throw Exception('Failed to start live location share');
    }
    await _sendUpdate(roomId, beaconInfoEventId, position);
    final sampleTimer = Timer.periodic(sampleInterval, (_) => _sample(roomId));
    final expiryTimer = Timer(duration, () => stop(roomId));
    _sessions[roomId] = _BeaconSession(
      ActiveBeacon(
        roomId: roomId,
        beaconInfoEventId: beaconInfoEventId,
        startedAt: DateTime.now(),
        duration: duration,
      ),
      sampleTimer,
      expiryTimer,
    );
    notifyListeners();
  }

  /// Manually (or automatically, via the expiry timer set in [start])
  /// stops this device's own share in [roomId]: cancels the local timers
  /// and sends a fresh `m.beacon_info` with `live: false` so every other
  /// client sees the share as over. A no-op if there's no locally-tracked
  /// session for this room (e.g. already stopped, or this device never
  /// started one this process).
  Future<void> stop(String roomId) async {
    final session = _sessions.remove(roomId);
    if (session == null) return;
    session.cancelTimers();
    try {
      await _backend.stopLocationBeacon(roomId);
    } finally {
      notifyListeners();
    }
  }

  /// Ends every share of this device, telling each room it is over.
  Future<void> stopAll() async {
    for (final roomId in _sessions.keys.toList()) {
      try {
        await stop(roomId).timeout(const Duration(seconds: 3));
      } catch (e) {
        debugPrint('Live location not stopped in $roomId: $e');
      }
    }
  }

  Future<void> _sample(String roomId) async {
    final session = _sessions[roomId];
    if (session == null) return;
    try {
      final position = await GeolocatorPlatform.instance.getCurrentPosition();
      await _sendUpdate(roomId, session.info.beaconInfoEventId, position);
    } catch (e) {
      debugPrint('Live location sample failed for $roomId: $e');
    }
  }

  Future<void> _sendUpdate(
    String roomId,
    String beaconInfoEventId,
    Position position,
  ) {
    final geoUri = position.accuracy > 0
        ? 'geo:${position.latitude},${position.longitude};u=${position.accuracy.round()}'
        : 'geo:${position.latitude},${position.longitude}';
    return _backend.sendBeaconUpdate(roomId, beaconInfoEventId, geoUri);
  }

  Future<void> _ensurePermission() async {
    final serviceEnabled = await GeolocatorPlatform.instance
        .isLocationServiceEnabled();
    if (!serviceEnabled) {
      throw const LocationPermissionDeniedException(
        'Location services are turned off.',
        LocationDenial.servicesOff,
      );
    }
    var permission = await GeolocatorPlatform.instance.checkPermission();
    if (permission == LocationPermission.denied) {
      permission = await GeolocatorPlatform.instance.requestPermission();
    }
    if (permission == LocationPermission.denied ||
        permission == LocationPermission.deniedForever) {
      final forever = permission == LocationPermission.deniedForever;
      throw LocationPermissionDeniedException(
        forever
            ? 'Location permission was permanently denied. Enable it in system settings to share your live location.'
            : 'Location permission is required to share your live location.',
        forever
            ? LocationDenial.permissionDeniedForever
            : LocationDenial.permissionRequired,
      );
    }
  }

  @override
  void dispose() {
    for (final session in _sessions.values) {
      session.cancelTimers();
    }
    _sessions.clear();
    super.dispose();
  }
}
