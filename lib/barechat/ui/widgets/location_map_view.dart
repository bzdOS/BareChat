// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// purpose: REQ-CHAT-046/REQ-MISC-006 — the in-app map view for both the
/// pre-existing one-shot `m.location` share and the newer MSC3489 live
/// location beacon. Closes the "in-app map" half of both requirements'
/// gap: previously every location tap left the app for an external
/// OpenStreetMap browser tab (see message_bubble.dart's `_osmUrl`/
/// `_openOsm`, still kept as an explicit "Open in Maps" action here and in
/// the long-press context menu — not removed, just no longer the only
/// option).
///
/// Uses `flutter_map` (pure Dart/Flutter, OSM raster tiles, no API
/// key/paid service — see pubspec.yaml's own comment for the version-
/// pinning rationale) rather than `google_maps_flutter`/Mapbox, matching
/// this app's existing plain-OSM-link convention for the external hand-
/// off with a consistent, no-new-account-needed choice.
///
/// Two modes, both exercised by this file's own widget tests
/// (test/barechat/location_map_view_test.dart) without needing real
/// network tile data — a fake in-memory [TileProvider] stands in for the
/// real `NetworkTileProvider` so tests never attempt an actual HTTP
/// request to a tile server:
///  - static: a fixed [BCLocationMapView.geoUri], `live: false`, no
///    [BCLocationMapView.positionStream] — a single marker that never
///    moves (the one-shot `m.location` pin).
///  - live: `live: true` with a [BCLocationMapView.positionStream] that
///    emits a new [BCGeoPosition] each time a fresh `m.beacon` position
///    update arrives for the same beacon — see [beaconPositionStream]
///    below, which filters a room's sync-delta stream (real use:
///    `BareChatBackend().onSync`, the same mechanism
///    `SyncUseCase._emitCallSignals` already uses for real-time call
///    signaling) by the beacon's own `m.relates_to.event_id`.
///
/// Honesty note (matches this audit's established culture — see
/// REQ-CHAT-046/REQ-MISC-006's own evidence entries): tile rendering
/// itself — whether `tile.openstreetmap.org` actually returns and decodes
/// real map imagery — is NOT verified by anything in this codebase's test
/// suite. That needs live network access to a real tile server plus visual
/// confirmation, neither of which this sandbox can do. What IS verified:
/// the widget tree/API usage, the static/live mode split, the marker-
/// positioning ([parseGeoUri]) and sync-event-filtering
/// ([beaconPositionStream]) logic as pure functions, the tile-load-failure
/// fallback UI (triggered deterministically in tests via a fake
/// [TileProvider] that always errors, not real network conditions), and
/// the no-coordinates fallback.
library;

import 'dart:async';

import 'package:barechat/barechat/ui/open_media.dart';
import 'package:barechat/barechat/features/open_external.dart';
import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:barechat/barechat/domain/models.dart' show BCSyncResult;
import 'package:barechat/barechat/ui/maybe_l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart' show LatLng;
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';

/// One point in space, parsed from a Matrix `geo:` URI —
/// `geo:<lat>,<lon>[;u=<accuracy-meters>]` (RFC 5870), the format both the
/// pre-existing one-shot `m.location` share and the new `m.beacon`
/// live-location updates use (see message_bubble.dart's `_LocationContent`).
@immutable
class BCGeoPosition {
  final double lat;
  final double lon;
  final double? accuracyMeters;
  const BCGeoPosition({
    required this.lat,
    required this.lon,
    this.accuracyMeters,
  });

  LatLng get latLng => LatLng(lat, lon);

  @override
  bool operator ==(Object other) =>
      other is BCGeoPosition &&
      other.lat == lat &&
      other.lon == lon &&
      other.accuracyMeters == accuracyMeters;

  @override
  int get hashCode => Object.hash(lat, lon, accuracyMeters);
}

/// Parses a `geo:` URI into a [BCGeoPosition], or null when [geoUri] is
/// empty/malformed. Pure and synchronous — this is the "marker positioning
/// logic" this feature's tests exercise directly as a plain function, no
/// widget pump (and therefore no tile fetch) required.
BCGeoPosition? parseGeoUri(String geoUri) {
  // RFC 5870: an altitude and further parameters may follow, unused here.
  final match = RegExp(
    r'^geo:(-?[0-9.]+),(-?[0-9.]+)(?:,-?[0-9.]+)?((?:;[^;?#]*)*)$',
  ).firstMatch(geoUri.trim());
  if (match == null) return null;
  final lat = double.tryParse(match.group(1)!);
  final lon = double.tryParse(match.group(2)!);
  if (lat == null || lon == null) return null;
  if (lat.abs() > 90 || lon.abs() > 180) return null;
  final uncertainty = RegExp(
    r';u=([0-9.]+)(?:;|$)',
  ).firstMatch(match.group(3)!)?.group(1);
  return BCGeoPosition(
    lat: lat,
    lon: lon,
    accuracyMeters: uncertainty != null ? double.tryParse(uncertainty) : null,
  );
}

/// An OpenStreetMap web URL for [position] (or the OSM homepage when
/// [position] is null) — the same "?mlat=&mlon=#map=Z/lat/lon" shape
/// message_bubble.dart's own `_osmUrl` produces for the external "Open in
/// Maps" hand-off, deliberately duplicated here rather than imported: this
/// file has no dependency on message_bubble.dart (it's message_bubble.dart
/// that depends on this one, to avoid a circular import).
String osmUrlFor(BCGeoPosition? position, {int zoom = 15}) {
  if (position == null) return 'https://www.openstreetmap.org/';
  return 'https://www.openstreetmap.org/?mlat=${position.lat}&mlon=${position.lon}'
      '#map=$zoom/${position.lat}/${position.lon}';
}

const _beaconEventTypes = <String>{'org.matrix.msc3672.beacon', 'm.beacon'};

/// Filters [syncStream] (real use: `BareChatBackend().onSync`) for
/// `m.beacon` position updates in [roomId] that relate to the
/// [beaconInfoEventId] beacon_info state event whose bubble was tapped to
/// open this map, mapping each to a [BCGeoPosition] — the live-mode feed
/// for [BCLocationMapView]. A plain filter+map over an already-existing
/// stream, the same shape as `SyncUseCase._emitCallSignals`'s own per-room
/// `newEvents` scan for `m.call.*` events, just for beacon events instead:
/// real-time updates ride the same sync-delta mechanism everything else in
/// this app already uses, no new polling/subscription machinery.
///
/// Events with neither the unstable `org.matrix.msc3672.beacon` nor the
/// eventually-stable `m.beacon` type are ignored (see message_bubble.dart's
/// own `_beaconEventTypes` for why both are recognized); events that don't
/// relate to [beaconInfoEventId] (e.g. a different beacon, possibly from a
/// different sender, active in the same room) are ignored too; an
/// unparseable/absent geo URI is silently dropped rather than surfaced as
/// an error — a single bad/foreign update shouldn't break an otherwise-live
/// map. [syncStream] is taken as a parameter (not read from
/// `BareChatBackend()` directly) so this stays a pure function the test
/// suite can drive with a plain [StreamController] and synthetic
/// [BCSyncResult]/`BCRoom`/`BCEvent` fixtures, no real backend needed.
Stream<BCGeoPosition> beaconPositionStream(
  Stream<BCSyncResult> syncStream, {
  required String roomId,
  required String beaconInfoEventId,
}) {
  return syncStream
      .expand((sync) => sync.rooms.where((r) => r.id == roomId))
      .expand((room) => room.newEvents)
      .where(
        (ev) =>
            _beaconEventTypes.contains(ev.eventType) &&
            ev.content?['m.relates_to']?['event_id']?.toString() ==
                beaconInfoEventId,
      )
      .map(
        (ev) => parseGeoUri(
          ev.content?['org.matrix.msc3488.location']?['uri']?.toString() ?? '',
        ),
      )
      // `Stream<T>` (unlike `Iterable<T>`) has no `whereType`, so the
      // null-drop is spelled out: keep only the successfully-parsed
      // positions, then cast away the now-provably-unnecessary nullability.
      .where((position) => position != null)
      .map((position) => position!);
}

/// Fullscreen in-app map view (REQ-CHAT-046/REQ-MISC-006), reached via
/// go_router's `/bc/map` (see lib/config/routes.dart) — mirrors
/// [BCImagePreview]/[BCVideoPreview]'s fullscreen-viewer convention
/// (a dedicated Scaffold+AppBar screen, pushed from a message bubble tap)
/// rather than a dialog/bottom sheet.
class BCLocationMapView extends StatefulWidget {
  /// Initial position, as a `geo:` URI. For a one-shot `m.location` share
  /// this is the only position the map will ever show; for a live beacon
  /// it's the position carried by whichever `m.beacon` bubble was tapped to
  /// get here (usually the latest one) — further updates arrive via
  /// [positionStream].
  final String geoUri;

  /// Shown under the AppBar title (e.g. "Alice's live location" or a
  /// one-shot share's own label) — optional, purely descriptive.
  final String? label;

  /// True for an active MSC3489 beacon share, false for a one-shot
  /// `m.location` pin. Controls the "LIVE" badge and whether
  /// [positionStream] is listened to at all (a static share ignores it
  /// even if one happens to be passed).
  final bool live;

  /// Emits a new [BCGeoPosition] each time the sender's live location
  /// updates (see [beaconPositionStream]). Ignored when [live] is false.
  /// Null (the common case for a one-shot share, and also valid for a live
  /// share the caller doesn't want to keep animating, e.g. a historical/
  /// already-ended beacon) means the marker simply never moves after the
  /// initial [geoUri].
  final Stream<BCGeoPosition>? positionStream;

  /// Test-only seam: a fake tile provider that never performs real network
  /// I/O, so widget tests can exercise the tile-load-failure fallback (or
  /// confirm a successful load) deterministically. Null in production,
  /// which makes [TileLayer] fall back to its own default
  /// `NetworkTileProvider()`.
  final TileProvider? tileProvider;

  const BCLocationMapView({
    super.key,
    required this.geoUri,
    this.label,
    this.live = false,
    this.positionStream,
    this.tileProvider,
  });

  @override
  State<BCLocationMapView> createState() => _BCLocationMapViewState();
}

class _BCLocationMapViewState extends State<BCLocationMapView> {
  // OSM's tile usage policy (https://operations.osmfoundation.org/policies/tiles/)
  // requires a real identifying User-Agent — flutter_map formats this as
  // "flutter_map (<userAgentPackageName>)". 'im.barechat' is this app's own
  // real Android applicationId/iOS bundle id (android/app/build.gradle.kts,
  // ios/Runner.xcodeproj/project.pbxproj), reused here rather than a made-up
  // placeholder string.
  static const _userAgentPackageName = 'im.barechat';
  static const _defaultZoom = 15.0;
  // Below this many tile-load failures, a single slow/flaky tile isn't
  // treated as "the whole map is broken" — only a sustained run of errors
  // (offline, blocked network, dead tile server) surfaces the fallback
  // banner, matching the task's "handle the failure case gracefully"
  // rather than flashing a banner on the first transient blip.
  static const _tileErrorThreshold = 3;

  late final MapController _mapController;
  BCGeoPosition? _position;
  StreamSubscription<BCGeoPosition>? _sub;
  int _tileErrorCount = 0;

  @override
  void initState() {
    super.initState();
    _mapController = MapController();
    _position = parseGeoUri(widget.geoUri);
    final stream = widget.positionStream;
    if (widget.live && stream != null) {
      _sub = stream.listen(_onNewPosition, onError: (Object _) {});
    }
  }

  @override
  void dispose() {
    _sub?.cancel();
    // flutter_map's own FlutterMapState only disposes a MapController it
    // created itself internally (`mapController == null`) — since this
    // widget always passes its own explicitly (so [_onNewPosition] can call
    // `.move()` on it directly), THIS widget owns its lifecycle and must
    // dispose it, or its underlying resources (including a vsync'd ticker
    // for move/rotate animations) leak past this widget's own lifetime.
    _mapController.dispose();
    super.dispose();
  }

  void _onNewPosition(BCGeoPosition position) {
    if (!mounted) return;
    setState(() => _position = position);
    // Re-center on the new position, keeping whatever zoom the viewer is
    // currently at. Guarded: the controller isn't attached to a live
    // [FlutterMap] camera until after the first frame, so a position that
    // (in principle) arrives before then would otherwise throw — the next
    // build already picks up [_position] via [MapOptions.initialCenter]'s
    // effective value regardless, so this is a harmless no-op in that case.
    try {
      _mapController.move(position.latLng, _mapController.camera.zoom);
    } catch (_) {
      // See comment above.
    }
  }

  void _onTileError(TileImage tile, Object error, StackTrace? stackTrace) {
    if (!mounted) return;
    setState(() => _tileErrorCount++);
  }

  Future<void> _openExternally() => sayIfNotOpened(
    context,
    openOutside(Uri.parse(osmUrlFor(_position))),
  );

  void _copyCoordinates() {
    final position = _position;
    if (position == null) return;
    Clipboard.setData(ClipboardData(text: '${position.lat}, ${position.lon}'));
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text((maybeL10n(context)?.chatViewCoordinatesCopiedMessage ?? 'Coordinates copied')),
          duration: const Duration(seconds: 2),
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    final position = _position;
    return Scaffold(
      appBar: AppBar(
        title: Semantics(
          header: true,
          child: Text(
            widget.live
                ? (maybeL10n(context)?.chatViewLabelLiveLocation ?? 'Live Location')
                : (maybeL10n(context)?.location ?? 'Location'),
          ),
        ),
        actions: [
          if (position != null)
            IconButton(
              tooltip: (maybeL10n(context)?.chatViewCopyCoordinatesAction ?? 'Copy coordinates'),
              icon: const BCIcon(BCIcons.copy),
              onPressed: _copyCoordinates,
            ),
          // Explicit "still open externally too" affordance (task's own
          // framing) — many chat apps offer both an in-app view and a
          // hand-off to a full maps app/site.
          IconButton(
            tooltip: (maybeL10n(context)?.openInMaps ?? 'Open in Maps'),
            icon: const BCIcon(BCIcons.external),
            onPressed: _openExternally,
          ),
        ],
      ),
      body: position == null
          ? _noCoordinatesFallback(context)
          : _mapBody(context, position),
    );
  }

  /// Shown when [BCLocationMapView.geoUri] itself couldn't be parsed at
  /// all — there's no coordinate to center a map on, so no [FlutterMap] is
  /// built in the first place (nothing to fail to load tiles for). Distinct
  /// from [_tileErrorBanner], which handles a valid position whose tiles
  /// failed to fetch.
  Widget _noCoordinatesFallback(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            BCIcon(
              BCIcons.mapPinOff,
              size: 48,
              color: theme.colorScheme.onSurfaceVariant,
            ),
            const SizedBox(height: 12),
            Text((maybeL10n(context)?.locationNoCoordinates ?? 'No coordinates'), style: theme.textTheme.titleMedium),
            const SizedBox(height: 4),
            Text(
              widget.geoUri.isEmpty
                  ? (maybeL10n(context)?.locationNoData ?? 'This message has no location data.')
                  : widget.geoUri,
              style: theme.textTheme.bodySmall,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: _openExternally,
              icon: const BCIcon(BCIcons.external),
              label: Text((maybeL10n(context)?.openInMaps ?? 'Open in Maps')),
            ),
          ],
        ),
      ),
    );
  }

  Widget _mapBody(BuildContext context, BCGeoPosition position) {
    return Stack(
      children: [
        FlutterMap(
          mapController: _mapController,
          options: MapOptions(
            initialCenter: position.latLng,
            initialZoom: _defaultZoom,
          ),
          children: [
            TileLayer(
              urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
              userAgentPackageName: _userAgentPackageName,
              // Null in production -> TileLayer's own default
              // NetworkTileProvider(); a fake, network-free provider in
              // tests (see location_map_view_test.dart).
              tileProvider: widget.tileProvider,
              errorTileCallback: _onTileError,
            ),
            MarkerLayer(
              markers: [
                Marker(
                  point: position.latLng,
                  width: 40,
                  height: 40,
                  // A pin icon's visual "point" sits at the bottom-center of
                  // its bounding box, not its geometric center — anchoring
                  // with topCenter (per flutter_map's own doc: "the entire
                  // marker widget is located above the point") keeps that
                  // visual tip on the real coordinate instead of floating
                  // above it.
                  alignment: Alignment.topCenter,
                  child: BCIcon(
                    BCIcons.mapPin,
                    size: 40,
                    color: widget.live
                        ? BCPalette.of(context).red
                        : Theme.of(context).colorScheme.primary,
                  ),
                ),
              ],
            ),
            RichAttributionWidget(
              attributions: [
                TextSourceAttribution(
                  'OpenStreetMap contributors',
                  onTap: () => sayIfNotOpened(
                    context,
                    openOutside(
                      Uri.parse('https://openstreetmap.org/copyright'),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
        if (_tileErrorCount >= _tileErrorThreshold) _tileErrorBanner(context),
        // REQ-THEME-028 (#56): this Positioned sits inside the Scaffold's
        // `body:` Stack (built at :294-319 above), and Scaffold's `body` is
        // NOT auto-inset from bottom system padding on its own — only the
        // AppBar's own content is (same Scaffold semantics REQ-PLAT-030's
        // audit confirmed by reading scaffold.dart directly for
        // chat_list.dart/chat_view.dart). That pass's own sweep explicitly
        // named itself non-exhaustive ("not an exhaustive audit of every
        // screen in the app"); this is exactly the class of gap it flagged
        // as still possible elsewhere, found here while re-auditing bottom-
        // anchored content for this requirement's edge-to-edge closure.
        // Without this, this info bar's lat/lon/accuracy text would sit
        // flush against, or partly behind, a 3-button/gesture nav bar —
        // this app's Android build is edge-to-edge unconditionally
        // (targetSdk 36 forces `SystemUiMode.edgeToEdge` with no opt-out,
        // per Flutter's own `system_chrome.dart` doc comments), so this
        // gap is real regardless of the `transparentNavBar` setting itself.
        // Fixed with the identical `SafeArea(top: false, ...)` pattern
        // (top excluded since this Positioned already sits below the
        // AppBar, which consumes the top inset).
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          child: SafeArea(top: false, child: _infoBar(context, position)),
        ),
      ],
    );
  }

  /// REQ-CHAT-046/REQ-MISC-006's own "handle the failure/fallback case
  /// gracefully" requirement: a sustained run of tile-load failures (see
  /// [_tileErrorThreshold]) — offline, a blocked network, a dead tile
  /// server — surfaces this instead of leaving a silently-blank/broken map
  /// with no explanation. The map/marker/[_infoBar] stay on screen
  /// underneath (nothing crashes or gets torn down); this is purely an
  /// explanatory overlay plus the same external-open escape hatch.
  Widget _tileErrorBanner(BuildContext context) {
    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      child: Material(
        // Fixed on purpose: black scrim with white text over map tiles in every theme.
        color: Color(0xDE000000),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(
            children: [
              const BCIcon(BCIcons.cloudOff, color: Color(0xFFFFFFFF), size: 18),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  (maybeL10n(context)?.locationTilesFailed ?? 'Map tiles failed to load — check your connection.'),
                  style: TextStyle(color: Color(0xFFFFFFFF), fontSize: 12),
                ),
              ),
              TextButton(
                onPressed: _openExternally,
                child: Text((maybeL10n(context)?.openInMaps ?? 'Open in Maps')),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _infoBar(BuildContext context, BCGeoPosition position) {
    final accuracy = position.accuracyMeters;
    return Material(
      color: Color(0x8A000000),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Row(
          children: [
            if (widget.live) ...[
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: BCPalette.of(context).red,
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Text(
                  (maybeL10n(context)?.locationLiveBadgeShort ?? 'LIVE'),
                  style: TextStyle(
                    color: Color(0xFFFFFFFF),
                    fontSize: 10,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              const SizedBox(width: 8),
            ],
            Expanded(
              child: Text(
                accuracy != null
                    ? '${position.lat}, ${position.lon} (±${accuracy.round()} m)'
                    : '${position.lat}, ${position.lon}',
                style: const TextStyle(color: Color(0xFFFFFFFF), fontSize: 12),
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
