// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

// What only a press inside the app may start: a location from outside opens at
// most a room, and the links the app takes still open theirs.
import 'dart:async';

import 'package:app_links_platform_interface/app_links_platform_interface.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/call_usecase.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/features/deep_links.dart';
import 'package:barechat/barechat/ui/call_screen.dart';
import 'package:barechat/barechat/ui/room_location.dart';
import 'package:barechat/config/routes.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

class _Backend implements MatrixBackend {
  final List<String> rang = [];

  @override
  String? get userId => '@me:s';

  @override
  bool get isLoggedIn => true;

  @override
  Future<String?> sendCallEvent(
    String roomId,
    String eventType,
    String contentJson,
  ) async {
    rang.add(eventType);
    return r'$e';
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Links extends AppLinksPlatform with MockPlatformInterfaceMixin {
  Uri? initial;
  final live = StreamController<Uri>.broadcast();

  @override
  Future<Uri?> getInitialLink() async => initial;

  @override
  Stream<Uri> get uriLinkStream => live.stream;
}

/// The call route as the app declares it.
GoRoute _callRoute(List<RouteBase> routes) {
  for (final route in routes) {
    if (route is GoRoute && route.path == 'call') return route;
    try {
      return _callRoute(route.routes);
    } on StateError {
      // not under this one
    }
  }
  throw StateError('no call route');
}

const _room = '!r:s';

GoRouter _router() {
  late final GoRouter r;
  r = GoRouter(
    initialLocation: '/',
    routes: [
      GoRoute(path: '/', builder: (_, _) => const Text('start')),
      GoRoute(
        path: '/bc/rooms/:roomid',
        builder: (_, _) => const Text('room'),
        routes: [_callRoute(AppRoutes.routes)],
      ),
    ],
    redirect: (context, state) {
      final cfg = r.routerDelegate.currentConfiguration;
      return ignoreForeignUriRedirect(
        state.uri,
        cfg.isEmpty ? null : cfg.uri.toString(),
      );
    },
  );
  return r;
}

Future<GoRouter> _pump(WidgetTester tester) async {
  final router = _router();
  await tester.pumpWidget(
    MaterialApp.router(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      routerConfig: router,
    ),
  );
  await tester.pumpAndSettle();
  return router;
}

void main() {
  late _Backend backend;

  setUp(() {
    CallUseCase.resetForTesting();
    backend = _Backend();
    BareChatBackend.injectTestBackend(backend);
    addTearDown(BareChatBackend.resetBackend);
  });

  test('nothing with a scheme or a host is a location of the app', () {
    for (final uri in [
      'https://matrix.to/bc/rooms/r/call',
      'http://x/bc/rooms/r/call?video=true',
      '//matrix.to/bc/rooms/r/call',
      'other:/bc/rooms/r/call',
    ]) {
      expect(isForeignUriLocation(Uri.parse(uri)), isTrue, reason: uri);
    }
  });

  final call = roomLocation(_room, suffix: '/call?video=true');

  for (final (name, extra) in [
    ('nothing', null),
    ('a map', <String, Object>{'incoming': true}),
  ]) {
    testWidgets('the call location with $name opens the room', (tester) async {
      final router = await _pump(tester);
      unawaited(router.push(call, extra: extra));
      await tester.pumpAndSettle();
      expect(find.byType(BCCallScreen), findsNothing);
      router.go(call, extra: extra);
      await tester.pumpAndSettle();
      expect(find.byType(BCCallScreen), findsNothing);
      expect(
        router.routerDelegate.currentConfiguration.last.matchedLocation,
        roomLocation(_room),
      );
      expect(backend.rang, isEmpty);
    });
  }

  testWidgets('the same location pushed by the system opens the room', (
    tester,
  ) async {
    await _pump(tester);
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      'flutter/navigation',
      const JSONMethodCodec().encodeMethodCall(
        MethodCall('pushRouteInformation', {'location': call}),
      ),
      (_) {},
    );
    await tester.pumpAndSettle();
    expect(find.byType(BCCallScreen), findsNothing);
    expect(backend.rang, isEmpty);
  });

  testWidgets('a ringing call opens its screen', (tester) async {
    final router = await _pump(tester);
    unawaited(
      router.push(
        roomLocation(_room, suffix: '/call'),
        extra: const CallFromApp.incoming(callId: 'c', video: false),
      ),
    );
    await tester.pumpAndSettle();
    final screen = tester.widget<BCCallScreen>(find.byType(BCCallScreen));
    expect((screen.incoming, screen.callId, screen.video), (true, 'c', false));
  });

  test('a matrix.to link opens its room, at the start and later', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final before = AppLinksPlatform.instance;
    addTearDown(() => AppLinksPlatform.instance = before);
    final links = _Links()
      ..initial = Uri.parse('https://matrix.to/#/%21cold%3As');
    AppLinksPlatform.instance = links;
    final opened = <String>[];
    DeepLinkHandler.instance.start((room, [event]) => opened.add(room));
    addTearDown(DeepLinkHandler.instance.dispose);
    await pumpEventQueue();
    links.live.add(Uri.parse('https://matrix.to/#/%21warm%3As'));
    await pumpEventQueue();
    expect(opened, ['!cold:s', '!warm:s']);
  });
}
