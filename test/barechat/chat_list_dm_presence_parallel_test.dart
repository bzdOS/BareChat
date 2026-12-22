// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// The chat list's DM presence refresh asks the server for rooms whose local
// member list is empty. With many direct rooms those requests go out in a
// bounded parallel batch, never one room after another.
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/bounded_parallel.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/generated/settings.g.dart';
import 'package:barechat/barechat/ui/chat_list.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../mocks/mock_matrix_backend.dart';

/// Every network read (`getMembers`) takes 100 ms and records how many run
/// at once.
class _SlowBackend extends MockMatrixBackend implements LocalMembersSource {
  int full = 0;
  int inFlight = 0;
  int peak = 0;

  @override
  Future<List<BCUser>> getMembers(String roomId) async {
    full++;
    inFlight++;
    if (inFlight > peak) peak = inFlight;
    await Future<void>.delayed(const Duration(milliseconds: 100));
    inFlight--;
    return [BCUser('@bob:example.org')];
  }

  @override
  Future<List<BCUser>> getMembersLocal(String roomId) async => const [];

  @override
  Future<Map<String, dynamic>?> getPresence(String userId) async => {
    'presence': 'online',
  };
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('forEachBounded never runs more than the limit at once', () async {
    var now = 0;
    var peak = 0;
    final seen = <int>[];
    await forEachBounded(List.generate(20, (i) => i), 4, (i) async {
      now++;
      if (now > peak) peak = now;
      await Future<void>.delayed(const Duration(milliseconds: 5));
      now--;
      seen.add(i);
    });
    expect(seen.length, 20);
    expect(peak, 4);
  });

  testWidgets('30 DMs with empty local members: bounded parallel reads', (
    tester,
  ) async {
    PackageInfo.setMockInitialValues(
      appName: 'BareChat',
      packageName: 'chat.barechat.barechat',
      version: 'test-version',
      buildNumber: '1',
      buildSignature: '',
    );
    SharedPreferences.setMockInitialValues({
      'whats_new_seen_version': 'test-version',
    });
    await AppState().setBool(SettingKeys.showOnlineStatusInChatList, true);
    final mock = _SlowBackend();
    mock.fakeLogin('alice', 'https://example.org');
    BareChatBackend.injectTestBackend(mock);
    addTearDown(BareChatBackend.resetBackend);
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.runAsync(() => L10n.delegate.load(const Locale('en')));
    final router = GoRouter(
      routes: [
        GoRoute(
          path: '/',
          builder: (context, state) => BCChatList(
            isLoggedIn: true,
            rooms: [
              for (var i = 0; i < 30; i++)
                BCRoom('!dm$i:example.org', name: 'Bob $i', isDirectChat: true),
            ],
          ),
        ),
      ],
    );
    await tester.pumpWidget(
      MaterialApp.router(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        routerConfig: router,
      ),
    );
    await tester.pumpAndSettle();
    // ignore: invalid_use_of_protected_member
    BareChatBackend().notifyListeners();
    // Fake time: 30 sequential reads would need 3000 ms, 8 at once ~400 ms.
    await tester.pump(const Duration(milliseconds: 1000));
    await tester.pump(const Duration(milliseconds: 100));
    expect(mock.full, 30, reason: 'all 30 rooms were read within 1.1 s');
    expect(mock.peak, greaterThan(1));
    expect(mock.peak, lessThanOrEqualTo(8));
  });
}
