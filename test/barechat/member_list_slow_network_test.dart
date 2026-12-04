// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// The member list must not sit behind a full-page spinner while the network
// member read is slow: the local list shows at once, the network read replaces
// it, a failed or timed-out read leaves the list and shows a retry row, and
// with no local list the wait is bounded and ends in an error with retry.
import 'dart:async';

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/member_list.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../mocks/mock_matrix_backend.dart';

const _roomId = '!room:example.org';

class _Backend extends MockMatrixBackend implements LocalMembersSource {
  _Backend({required this.local, required this.full});
  final Future<List<BCUser>> Function() local;
  final Future<List<BCUser>> Function() full;
  @override
  Future<List<BCUser>> getMembers(String roomId) => full();
  @override
  Future<List<BCUser>> getMembersLocal(String roomId) => local();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => SharedPreferences.setMockInitialValues({}));
  tearDown(BareChatBackend.resetBackend);

  // Bounded pumps: pumpAndSettle would hang on the inline progress bar, and
  // the deferred l10n load needs a few frames.
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> pumpPage(WidgetTester tester, _Backend b) async {
    BareChatBackend.injectTestBackend(b);
    await tester.pumpWidget(
      const MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: BCMemberList(
          roomId: _roomId,
          refreshTimeout: Duration(seconds: 1),
        ),
      ),
    );
    await settle(tester);
  }

  final localList = [
    BCUser('@a:example.org', displayName: 'Alice Local', powerLevel: 100),
  ];
  const refreshing = ValueKey('members-refreshing');
  const refreshError = ValueKey('members-refresh-error');

  testWidgets('a: network never completes, local names show, no full-page spinner',
      (tester) async {
    final never = Completer<List<BCUser>>();
    await pumpPage(tester, _Backend(local: () async => localList, full: () => never.future));
    expect(find.text('Alice Local'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.byKey(refreshing), findsOneWidget);
    await tester.pump(const Duration(seconds: 2)); // let the bound fire
    await settle(tester);
  });

  testWidgets('b: refresh arrives with a changed list and replaces it',
      (tester) async {
    final c = Completer<List<BCUser>>();
    await pumpPage(tester, _Backend(local: () async => localList, full: () => c.future));
    expect(find.text('Alice Local'), findsOneWidget);
    c.complete([
      BCUser('@a:example.org', displayName: 'Alice Local', powerLevel: 100),
      BCUser('@b:example.org', displayName: 'Bob Network', powerLevel: 0),
    ]);
    await settle(tester);
    expect(find.text('Bob Network'), findsOneWidget);
    expect(find.byKey(refreshing), findsNothing);
    expect(find.byKey(refreshError), findsNothing);
  });

  testWidgets('c: refresh fails, local list stays with an error and retry row',
      (tester) async {
    var calls = 0;
    await pumpPage(
      tester,
      _Backend(
        local: () async => localList,
        full: () async {
          calls++;
          throw Exception('boom');
        },
      ),
    );
    expect(find.text('Alice Local'), findsOneWidget);
    expect(find.byKey(refreshError), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    await tester.tap(find.text('Retry'));
    await settle(tester);
    expect(calls, 2);
  });

  testWidgets('d: no local list and network never completes: bounded, then error with retry',
      (tester) async {
    final never = Completer<List<BCUser>>();
    await pumpPage(tester, _Backend(local: () async => [], full: () => never.future));
    expect(find.byType(CircularProgressIndicator), findsOneWidget); // bounded wait
    await tester.pump(const Duration(seconds: 2));
    await settle(tester);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.text('Retry'), findsOneWidget);
  });
}
