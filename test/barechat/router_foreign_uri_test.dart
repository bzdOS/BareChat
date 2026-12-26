// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// An intent whose DATA uri is content:/file: reaches the router as a deep
// link; it must not replace the user's screen with "Page Not Found".
import 'package:barechat/config/routes.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

GoRouter _router(String initial) {
  late final GoRouter r;
  r = GoRouter(
    initialLocation: initial,
    routes: [
      GoRoute(path: '/', builder: (_, _) => const Text('start')),
      GoRoute(path: '/bc/chat', builder: (_, _) => const Text('chat')),
      GoRoute(path: '/b', builder: (_, _) => const Text('b-page')),
      GoRoute(
        path: '/share',
        builder: (_, st) => Text('files:${(st.extra as List?)?.join(",")}'),
      ),
      GoRoute(path: '/bc/other', builder: (_, _) => const Text('other')),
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

Future<void> _pump(WidgetTester t, GoRouter r) async {
  await t.pumpWidget(MaterialApp.router(routerConfig: r));
  await t.pumpAndSettle();
}

void main() {
  test('isForeignUriLocation', () {
    expect(
      isForeignUriLocation(Uri.parse('content://media/external/file/1')),
      isTrue,
    );
    expect(isForeignUriLocation(Uri.parse('file:///sdcard/x.pdf')), isTrue);
    expect(isForeignUriLocation(Uri.parse('/bc/rooms')), isFalse);
    expect(
      isForeignUriLocation(Uri.parse('https://matrix.to/#/!r:s')),
      isFalse,
    );
    expect(isForeignUriLocation(Uri.parse('im.barechat://chat/!r:s')), isFalse);
    expect(isForeignUriLocation(Uri.parse('matrix:roomid/r:s')), isFalse);
  });

  for (final uri in [
    'content://media/external/file/1000001143',
    'file:///sdcard/x.pdf',
  ]) {
    testWidgets('$uri keeps the current screen', (t) async {
      final r = _router('/bc/chat');
      await _pump(t, r);
      expect(find.text('chat'), findsOneWidget);
      r.go(uri);
      await t.pumpAndSettle();
      expect(find.text('chat'), findsOneWidget);
      expect(find.text('Page Not Found'), findsNothing);
      expect(t.takeException(), isNull);
    });
  }

  for (final uri in [
    'im.barechat://login-callback?loginToken=k',
    'im.barechat://chat/!r:s',
    'matrix:roomid/r:s',
  ]) {
    testWidgets('${Uri.parse(uri).scheme} link never becomes a location', (
      t,
    ) async {
      final r = _router('/bc/chat');
      await _pump(t, r);
      r.go(uri);
      await t.pumpAndSettle();
      expect(r.routerDelegate.currentConfiguration.uri.path, '/bc/chat');
      final cold = _router(uri);
      await _pump(t, cold);
      expect(cold.routerDelegate.currentConfiguration.uri.toString(), '/');
    });
  }

  testWidgets('a real route still navigates', (t) async {
    final r = _router('/bc/chat');
    await _pump(t, r);
    r.go('/bc/other');
    await t.pumpAndSettle();
    expect(find.text('other'), findsOneWidget);
  });

  testWidgets('cold start at a content uri lands on the start route', (
    t,
  ) async {
    final r = _router('content://media/external/file/1000001143');
    await _pump(t, r);
    expect(find.text('start'), findsOneWidget);
    expect(find.text('Page Not Found'), findsNothing);
    expect(t.takeException(), isNull);
  });

  group('warm app: foreign push is consumed before the router sees it', () {
    Future<void> push(WidgetTester t, String uri) async {
      // The same message the Android embedding sends for an intent's data uri.
      await t.binding.defaultBinaryMessenger.handlePlatformMessage(
        'flutter/navigation',
        const JSONMethodCodec().encodeMethodCall(
          MethodCall('pushRouteInformation', {'location': uri}),
        ),
        (_) {},
      );
      await t.pumpAndSettle();
    }

    testWidgets('pushed share page keeps its extra', (t) async {
      final obs = ForeignUriPushObserver();
      WidgetsBinding.instance.addObserver(obs);
      addTearDown(() => WidgetsBinding.instance.removeObserver(obs));
      final r = _router('/');
      await _pump(t, r);
      r.push('/share', extra: ['a.pdf']);
      await t.pumpAndSettle();
      expect(find.text('files:a.pdf'), findsOneWidget);
      await push(t, 'content://media/external/file/1');
      expect(find.text('files:a.pdf'), findsOneWidget);
      expect(find.text('Page Not Found'), findsNothing);
      expect(t.takeException(), isNull);
    });

    testWidgets('a normal location pushed the same way still navigates', (
      t,
    ) async {
      final obs = ForeignUriPushObserver();
      WidgetsBinding.instance.addObserver(obs);
      addTearDown(() => WidgetsBinding.instance.removeObserver(obs));
      final r = _router('/');
      await _pump(t, r);
      await push(t, '/b');
      expect(find.text('b-page'), findsOneWidget);
    });
  });
}
