// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// The space browser's network reads are bounded: when the server never
// answers, the page ends in an error with a retry button (not an endless
// spinner), and the retry reads again.
import 'dart:async';

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/space_browser.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

import '../mocks/mock_matrix_backend.dart';

const _spaceId = '!space:s.org';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDown(BareChatBackend.resetBackend);

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  testWidgets('children read never answers: bounded, then error with retry',
      (tester) async {
    final mock = MockMatrixBackend()..fakeLogin('tester', 'https://s.org');
    final never = Completer<List<BCSpaceChild>>();
    var calls = 0;
    when(() => mock.getSpaceChildren(_spaceId)).thenAnswer((_) {
      calls++;
      return never.future;
    });
    BareChatBackend.injectTestBackend(mock);
    await tester.pumpWidget(
      const MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: BCSpaceBrowser(spaceId: _spaceId, loadTimeout: Duration(seconds: 1)),
      ),
    );
    await settle(tester);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
    await settle(tester);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.text('Retry'), findsOneWidget);
    await tester.tap(find.text('Retry'));
    await settle(tester);
    expect(calls, 2);
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('local list seeds the child rows while the children read hangs',
      (tester) async {
    final mock = MockMatrixBackend()..fakeLogin('tester', 'https://s.org');
    when(() => mock.getSpaceChildren(_spaceId))
        .thenAnswer((_) => Completer<List<BCSpaceChild>>().future);
    BareChatBackend.injectTestBackend(mock);
    BareChatBackend().syncStoreForTest.merge([
      BCRoom(
        _spaceId,
        name: 'Hub',
        isSpace: true,
        membership: BCMembership.join,
        spaceChildren: const ['!c1:s.org', '!c2:s.org'],
      ),
      BCRoom('!c1:s.org', name: 'Alpha Room', membership: BCMembership.join),
      BCRoom('!c2:s.org', name: 'Beta Room', membership: BCMembership.join),
    ]);
    await tester.pumpWidget(
      const MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: BCSpaceBrowser(spaceId: _spaceId, loadTimeout: Duration(seconds: 1)),
      ),
    );
    await settle(tester);
    expect(find.text('Alpha Room'), findsOneWidget);
    expect(find.text('Beta Room'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    await tester.pump(const Duration(seconds: 2));
    await settle(tester);
  });
}
