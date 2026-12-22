// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// The chat list's DM presence refresh is display only: it must read the
// other member from the local store and fall back to the full (network)
// read only when the local store has nobody.
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/barechat_backend.dart';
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

/// Counts the two member reads; `getMembers` stands for the network read.
class _CountingBackend extends MockMatrixBackend implements LocalMembersSource {
  _CountingBackend(this.localMembers);
  final List<BCUser> localMembers;
  int full = 0;
  int local = 0;
  int presence = 0;

  @override
  Future<List<BCUser>> getMembers(String roomId) async {
    full++;
    return [BCUser('@bob:example.org')];
  }

  @override
  Future<List<BCUser>> getMembersLocal(String roomId) async {
    local++;
    return localMembers;
  }

  @override
  Future<Map<String, dynamic>?> getPresence(String userId) async {
    presence++;
    return {'presence': 'online'};
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<_CountingBackend> run(
    WidgetTester tester,
    List<BCUser> localMembers,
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
    final mock = _CountingBackend(localMembers);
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
              BCRoom('!dm:example.org', name: 'Bob', isDirectChat: true),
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
    // A sync tick: the list's data listener starts the presence refresh.
    // ignore: invalid_use_of_protected_member
    BareChatBackend().notifyListeners();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));
    return mock;
  }

  testWidgets('local read has members: the full getMembers is never called', (
    tester,
  ) async {
    final mock = await run(tester, [
      BCUser('@alice:example.org'),
      BCUser('@bob:example.org'),
    ]);
    expect(mock.local, 1);
    expect(mock.full, 0, reason: 'display-only read must not hit the network');
    expect(mock.presence, 1, reason: 'the presence lookup did run');
  });

  testWidgets('local read has nobody: the full read is called once', (
    tester,
  ) async {
    final mock = await run(tester, const []);
    expect(mock.local, 1);
    expect(mock.full, 1);
    expect(mock.presence, 1);
  });
}
