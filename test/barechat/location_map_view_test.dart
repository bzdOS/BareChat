// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Tests for BCLocationMapView (REQ-CHAT-046/REQ-MISC-006's "in-app map"
// closure — see message_bubble.dart/routes.dart's own comments on why a
// tap on a location/beacon bubble now opens this instead of always
// launching an external OpenStreetMap browser tab).
//
// What these tests verify: [parseGeoUri]/[osmUrlFor]/[beaconPositionStream]
// as pure functions (marker-positioning and sync-event-filtering logic,
// no widget pump needed at all), the widget tree/API usage for both static
// and live modes, the live mode's marker/info-bar update as new positions
// arrive on a stream, the no-coordinates fallback, and (best-effort) the
// tile-load-failure banner via a tile provider engineered to always fail
// to decode.
//
// What these tests do NOT and cannot verify: whether real OpenStreetMap
// tiles actually load and render as correct map imagery from
// tile.openstreetmap.org. That needs live network access to a real tile
// server plus visual/pixel confirmation, neither of which this sandbox
// can do — every [TileProvider] used below is a network-free fake (either
// [_FakeTileProvider], which resolves instantly to a valid in-memory
// image, or [_FailingTileProvider], which resolves to deliberately
// undecodable bytes), so none of this ever performs a real HTTP request.
import 'dart:async';

import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/widgets/location_map_view.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:url_launcher_platform_interface/link.dart';
import 'package:url_launcher_platform_interface/url_launcher_platform_interface.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'support/glyph_finder.dart';

/// Mirrors message_bubble_test.dart's own `_FakeUrlLauncher` — real
/// platform channels don't exist in a `flutter test` sandbox.
class _FakeUrlLauncher extends UrlLauncherPlatform {
  final List<String> launchCalls = [];

  @override
  LinkDelegate? get linkDelegate => null;

  @override
  Future<bool> canLaunch(String url) async => true;

  @override
  Future<bool> launchUrl(String url, LaunchOptions options) async {
    launchCalls.add(url);
    return true;
  }
}

/// Never performs real network I/O — resolves every tile request instantly
/// to a valid (fully transparent) in-memory image, using flutter_map's own
/// [TileProvider.transparentImage] constant rather than a hand-rolled PNG.
class _FakeTileProvider extends TileProvider {
  @override
  ImageProvider getImage(TileCoordinates coordinates, TileLayer options) =>
      MemoryImage(TileProvider.transparentImage);
}

/// Also network-free, but resolves to deliberately-invalid image bytes, so
/// every tile request fails to *decode* — the same graceful-failure path a
/// real dead/unreachable tile server (offline, blocked network) would
/// trigger via flutter_map's own `errorTileCallback`, without needing one.
class _FailingTileProvider extends TileProvider {
  @override
  ImageProvider getImage(TileCoordinates coordinates, TileLayer options) =>
      MemoryImage(Uint8List.fromList(const [0x00, 0x01, 0x02, 0x03]));
}

void main() {
  late _FakeUrlLauncher fakeLauncher;
  final clipboardWrites = <String>[];

  setUp(() {
    fakeLauncher = _FakeUrlLauncher();
    UrlLauncherPlatform.instance = fakeLauncher;
    clipboardWrites.clear();
    // REQ-MISC-007's bug_report_page_test.dart established this pattern:
    // `Clipboard.getData` hangs forever in this sandbox (no display
    // server/real clipboard), so only `Clipboard.setData` is exercised,
    // verified by intercepting SystemChannels.platform directly rather
    // than reading the value back.
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'Clipboard.setData') {
            clipboardWrites.add((call.arguments as Map)['text'] as String);
          }
          return null;
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
  });

  group('parseGeoUri (pure marker-positioning logic)', () {
    test('parses lat/lon with no accuracy suffix', () {
      final pos = parseGeoUri('geo:51.5,-0.12');
      expect(pos, isNotNull);
      expect(pos!.lat, 51.5);
      expect(pos.lon, -0.12);
      expect(pos.accuracyMeters, isNull);
    });

    test('parses the ";u=" accuracy suffix', () {
      final pos = parseGeoUri('geo:51.5,-0.12;u=25');
      expect(pos!.accuracyMeters, 25.0);
    });

    test('negative latitude and longitude both parse', () {
      final pos = parseGeoUri('geo:-33.87,151.21');
      expect(pos!.lat, -33.87);
      expect(pos.lon, 151.21);
    });

    test('empty string is unparseable', () {
      expect(parseGeoUri(''), isNull);
    });

    test('a non-geo URI is unparseable', () {
      expect(parseGeoUri('https://example.org'), isNull);
    });
  });

  group('osmUrlFor', () {
    test('null position -> the OSM homepage', () {
      expect(osmUrlFor(null), 'https://www.openstreetmap.org/');
    });

    test(
      'a real position -> a deep link with mlat/mlon and #map=zoom/lat/lon',
      () {
        final url = osmUrlFor(const BCGeoPosition(lat: 51.5, lon: -0.12));
        expect(url, contains('mlat=51.5'));
        expect(url, contains('mlon=-0.12'));
        expect(url, contains('#map=15/51.5/-0.12'));
      },
    );
  });

  group('beaconPositionStream (pure sync-event-filtering logic)', () {
    BCEvent beaconEvent({
      required String id,
      required String relatesToEventId,
      String uri = 'geo:1.0,2.0',
      String eventType = 'org.matrix.msc3672.beacon',
    }) => BCEvent(
      id,
      eventType: eventType,
      content: {
        'm.relates_to': {
          'rel_type': 'm.reference',
          'event_id': relatesToEventId,
        },
        'org.matrix.msc3488.location': {'uri': uri},
      },
    );

    test(
      'emits only m.beacon updates in the right room that relate to the right beacon_info',
      () async {
        final controller = StreamController<BCSyncResult>();
        final stream = beaconPositionStream(
          controller.stream,
          roomId: '!room:example.org',
          beaconInfoEventId: r'$beacon1',
        );
        final positions = <BCGeoPosition>[];
        final sub = stream.listen(positions.add);

        controller.add(
          BCSyncResult(
            'batch1',
            rooms: [
              BCRoom(
                '!room:example.org',
                newEvents: [
                  // Matches: right room, right beacon_info relation.
                  beaconEvent(
                    id: r'$ev1',
                    relatesToEventId: r'$beacon1',
                    uri: 'geo:10,20',
                  ),
                  // A different beacon (e.g. a different sender's own
                  // concurrent share in the same room) — must be ignored.
                  beaconEvent(
                    id: r'$ev2',
                    relatesToEventId: r'$other-beacon',
                    uri: 'geo:99,99',
                  ),
                  // Not a beacon event at all.
                  BCEvent(
                    r'$ev3',
                    eventType: 'm.room.message',
                    content: {'body': 'hi'},
                  ),
                  // The beacon_info state event itself (announcement, not a
                  // position update) — wrong event type, must be ignored
                  // even though it relates to the right beacon.
                  BCEvent(
                    r'$ev4',
                    eventType: 'org.matrix.msc3672.beacon_info',
                    content: {
                      'm.relates_to': {'event_id': r'$beacon1'},
                    },
                  ),
                ],
              ),
              // A different room entirely, even with a matching relation id
              // (relation ids are only meaningful within a room) — ignored.
              BCRoom(
                '!other-room:example.org',
                newEvents: [
                  beaconEvent(
                    id: r'$ev5',
                    relatesToEventId: r'$beacon1',
                    uri: 'geo:5,5',
                  ),
                ],
              ),
            ],
          ),
        );
        await controller.close();
        await sub.cancel();

        expect(positions, hasLength(1));
        expect(positions.single.lat, 10);
        expect(positions.single.lon, 20);
      },
    );

    test(
      'an unparseable/missing geo URI on an otherwise-matching event is silently dropped',
      () async {
        final controller = StreamController<BCSyncResult>();
        final stream = beaconPositionStream(
          controller.stream,
          roomId: '!r:x',
          beaconInfoEventId: r'$b',
        );
        final positions = <BCGeoPosition>[];
        final sub = stream.listen(positions.add);

        controller.add(
          BCSyncResult(
            'b1',
            rooms: [
              BCRoom(
                '!r:x',
                newEvents: [
                  beaconEvent(id: r'$e', relatesToEventId: r'$b', uri: ''),
                ],
              ),
            ],
          ),
        );
        await controller.close();
        await sub.cancel();

        expect(positions, isEmpty);
      },
    );

    test(
      'also recognizes the eventually-stable "m.beacon" alias, not just the unstable wire type',
      () async {
        final controller = StreamController<BCSyncResult>();
        final stream = beaconPositionStream(
          controller.stream,
          roomId: '!r:x',
          beaconInfoEventId: r'$b',
        );
        final positions = <BCGeoPosition>[];
        final sub = stream.listen(positions.add);

        controller.add(
          BCSyncResult(
            'b1',
            rooms: [
              BCRoom(
                '!r:x',
                newEvents: [
                  beaconEvent(
                    id: r'$e',
                    relatesToEventId: r'$b',
                    uri: 'geo:3,4',
                    eventType: 'm.beacon',
                  ),
                ],
              ),
            ],
          ),
        );
        await controller.close();
        await sub.cancel();

        expect(positions, hasLength(1));
      },
    );
  });

  group('BCLocationMapView — static mode (one-shot m.location pin)', () {
    testWidgets(
      'renders a single marker at the parsed position, no LIVE badge',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            home: BCLocationMapView(
              geoUri: 'geo:51.5,-0.12;u=20',
              tileProvider: _FakeTileProvider(),
            ),
          ),
        );
        await tester.pump();

        expect(find.text('Location'), findsOneWidget);
        expect(findGlyph(BCIcons.mapPin), findsOneWidget);
        expect(find.textContaining('51.5'), findsOneWidget);
        expect(find.textContaining('±20 m'), findsOneWidget);
        expect(find.text('LIVE'), findsNothing);
      },
    );

    testWidgets('ignores a positionStream entirely when live is false', (
      tester,
    ) async {
      final controller = StreamController<BCGeoPosition>();
      // Deliberately NOT `addTearDown(controller.close)` here (unlike the
      // live-mode tests below, where the widget really does subscribe):
      // this is a single-subscription StreamController that this test
      // means to prove NEVER gets a listener (live: false) — a real,
      // reproduced-in-this-sandbox Dart gotcha is that `.close()`'s
      // returned Future never completes for a single-subscription
      // controller that was never listened to (there's no consumer left
      // to ever deliver the buffered "done" event to), so awaiting it via
      // `addTearDown` hangs the ENTIRE remaining test run forever, not
      // just this one test. Nothing needs explicit closing here: an
      // unlistened, unclosed controller holds no external resource, only
      // GC-reclaimable memory.
      await tester.pumpWidget(
        MaterialApp(
          home: BCLocationMapView(
            geoUri: 'geo:1.0,2.0',
            positionStream: controller.stream,
            tileProvider: _FakeTileProvider(),
          ),
        ),
      );
      await tester.pump();
      expect(find.textContaining('1.0, 2.0'), findsOneWidget);

      controller.add(const BCGeoPosition(lat: 99, lon: 99));
      await tester.pump();

      // Still showing the original position — a static share never
      // listens to the stream at all, per BCLocationMapView.live's own
      // doc comment, so a value pushed onto it has no effect.
      expect(find.textContaining('1.0, 2.0'), findsOneWidget);
      expect(find.textContaining('99'), findsNothing);
    });

    testWidgets('"Copy coordinates" copies "lat, lon" to the clipboard', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: BCLocationMapView(
            geoUri: 'geo:51.5,-0.12',
            tileProvider: _FakeTileProvider(),
          ),
        ),
      );
      await tester.pump();

      // Invoked directly rather than via tester.tap(): mirrors
      // message_bubble_test.dart's own established workaround ("the pill
      // still wires up the existing copy-to-clipboard tap handler") for
      // widget-test gesture/timing quirks around interactive widgets —
      // what matters here is the button's own callback behavior, not the
      // synthetic pointer-gesture plumbing getting it there.
      final button = tester.widget<IconButton>(
        find.ancestor(of: findGlyph(BCIcons.copy), matching: find.byType(IconButton)),
      );
      button.onPressed!();
      await tester.pump();

      expect(clipboardWrites, contains('51.5, -0.12'));
    });

    testWidgets(
      '"Open in Maps" launches the OSM URL for the current position',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            home: BCLocationMapView(
              geoUri: 'geo:51.5,-0.12',
              tileProvider: _FakeTileProvider(),
            ),
          ),
        );
        await tester.pump();

        final button = tester.widget<IconButton>(
          find.ancestor(of: findGlyph(BCIcons.external), matching: find.byType(IconButton)),
        );
        button.onPressed!();
        await tester.pump();

        expect(fakeLauncher.launchCalls, hasLength(1));
        expect(fakeLauncher.launchCalls.single, contains('mlat=51.5'));
      },
    );
  });

  group('BCLocationMapView — live mode (MSC3489 beacon)', () {
    testWidgets('shows a LIVE badge and the initial position', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: BCLocationMapView(
            geoUri: 'geo:1.0,2.0',
            live: true,
            tileProvider: _FakeTileProvider(),
          ),
        ),
      );
      await tester.pump();

      expect(find.text('Live Location'), findsOneWidget);
      expect(find.text('LIVE'), findsOneWidget);
      expect(find.textContaining('1.0, 2.0'), findsOneWidget);
    });

    testWidgets(
      'the marker/info bar position updates as new positions arrive on positionStream',
      (tester) async {
        final controller = StreamController<BCGeoPosition>();
        addTearDown(controller.close);
        await tester.pumpWidget(
          MaterialApp(
            home: BCLocationMapView(
              geoUri: 'geo:1.0,2.0',
              live: true,
              positionStream: controller.stream,
              tileProvider: _FakeTileProvider(),
            ),
          ),
        );
        await tester.pump();
        expect(find.textContaining('1.0, 2.0'), findsOneWidget);

        controller.add(const BCGeoPosition(lat: 40.7, lon: -74.0));
        await tester.pump();

        expect(find.textContaining('40.7, -74.0'), findsOneWidget);
        expect(find.textContaining('1.0, 2.0'), findsNothing);
      },
    );

    testWidgets(
      'a second update keeps moving the marker (not stuck after the first one)',
      (tester) async {
        final controller = StreamController<BCGeoPosition>();
        addTearDown(controller.close);
        await tester.pumpWidget(
          MaterialApp(
            home: BCLocationMapView(
              geoUri: 'geo:1.0,2.0',
              live: true,
              positionStream: controller.stream,
              tileProvider: _FakeTileProvider(),
            ),
          ),
        );
        await tester.pump();

        controller.add(const BCGeoPosition(lat: 10, lon: 10));
        await tester.pump();
        controller.add(const BCGeoPosition(lat: 20, lon: 20));
        await tester.pump();

        expect(find.textContaining('20.0, 20.0'), findsOneWidget);
        expect(find.textContaining('10.0, 10.0'), findsNothing);
      },
    );
  });

  group('BCLocationMapView — no-coordinates fallback', () {
    testWidgets('an unparseable geoUri shows the fallback, not a map', (
      tester,
    ) async {
      await tester.pumpWidget(
        const MaterialApp(home: BCLocationMapView(geoUri: '')),
      );
      await tester.pump();

      expect(find.text('No coordinates'), findsOneWidget);
      expect(find.byType(FlutterMap), findsNothing);
      expect(find.widgetWithText(FilledButton, 'Open in Maps'), findsOneWidget);
    });

    testWidgets(
      'the fallback "Open in Maps" button opens the OSM homepage (no position to deep-link to)',
      (tester) async {
        await tester.pumpWidget(
          const MaterialApp(home: BCLocationMapView(geoUri: 'garbage')),
        );
        await tester.pump();

        final button = tester.widget<FilledButton>(
          find.widgetWithText(FilledButton, 'Open in Maps'),
        );
        button.onPressed!();
        await tester.pump();

        expect(
          fakeLauncher.launchCalls,
          contains('https://www.openstreetmap.org/'),
        );
      },
    );
  });

  group('BCLocationMapView — tile-load-failure fallback', () {
    // Best-effort: this drives a REAL image-decode failure (deliberately
    // undecodable bytes from _FailingTileProvider, routed through
    // flutter_map's own TileImage/ImageStream error path — the same path
    // a real offline/blocked-network tile fetch would take), not a
    // reimplementation of the error banner's trigger condition. What this
    // cannot prove is that a genuinely unreachable *network* tile server
    // behaves the same way in production — only that this widget's own
    // reaction to a tile decode failure (of any cause) doesn't crash and
    // does surface the explanatory banner.
    testWidgets(
      'a sustained run of tile decode failures shows the failure banner, not a crash',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            home: BCLocationMapView(
              geoUri: 'geo:51.5,-0.12',
              tileProvider: _FailingTileProvider(),
            ),
          ),
        );
        // Bounded pumps rather than pumpAndSettle(): a sustained run of
        // tile failures can keep flutter_map's own tile fade/retry
        // machinery scheduling further frames, which would make
        // pumpAndSettle() (whose contract is "pump until nothing is
        // scheduled") wait indefinitely rather than reflect anything wrong
        // in this widget itself.
        for (var i = 0; i < 15; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }

        expect(tester.takeException(), isNull);
        expect(find.textContaining('Map tiles failed to load'), findsOneWidget);
        // The escape hatch stays reachable from inside the banner itself —
        // invoked directly (see the static-mode group's own comment on
        // why this file avoids tester.tap() for these callback checks).
        final button = tester.widget<TextButton>(
          find.widgetWithText(TextButton, 'Open in Maps').first,
        );
        button.onPressed!();
        await tester.pump();
        expect(fakeLauncher.launchCalls, isNotEmpty);
      },
    );
  });
}
