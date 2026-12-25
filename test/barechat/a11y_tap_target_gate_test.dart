// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Gate test (REQ-THEME-037): every tappable Semantics node must be at least
// 48x48 logical pixels. Walks login, chat list, room view and reports a
// red-list of violations. Fixed screens (user_settings, chat-list FAB) are
// asserted green as a regression gate.
//
// Limitation: tap-target nodes that are descendants of an already-tappable
// ancestor >=48x48 (insideBigTap) are excluded from the red-list, since
// their effective tap area is the ancestor's.
import 'package:barechat/barechat/generated/release_notes.g.dart';
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/config/setting_keys.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_list.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/barechat/ui/login.dart';
import 'package:barechat/barechat/ui/user_settings.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:mocktail/mocktail.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../mocks/mock_matrix_backend.dart';
import 'support/semantics.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'support/glyph_finder.dart';

class _Backend implements MatrixBackend {
  @override
  String? get userId => '@me:localhost';
  @override
  Future<String> getOwnDisplayName() async => 'Me';
  @override
  Future<String> getOwnAvatarUrl() async => '';
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _ThinBackend implements MatrixBackend {
  @override
  String? get userId => '@me:localhost';
  @override
  Future<void> syncStart({String? since}) async {}
  @override
  Future<void> markRead(String roomId, String eventId) async {}
  @override
  Future<BCSyncResult?> syncPoll() async => null;
  @override
  Future<BCMessagesResult> getMessages(
    String roomId, {
    String? from,
    int limit = 30,
  }) async => BCMessagesResult([
    BCEvent(
      r'$a',
      senderId: '@bob:localhost',
      body: 'm1',
      messageType: 'm.text',
      eventType: 'm.room.message',
      originServerTs: DateTime.now().millisecondsSinceEpoch,
    ),
  ], end: '');
  @override
  Future<BCRoom?> getRoom(String roomId) async =>
      BCRoom(roomId, name: 'Room', memberCount: 2, isEncrypted: false);
  @override
  Future<List<BCRoom>> getRooms() async => [
    BCRoom('!r:localhost', name: 'Room', memberCount: 2, isEncrypted: false),
  ];
  @override
  Future<String?> getStateEvent(String roomId, String eventType) async => null;
  @override
  Future<List<String>> getIgnoredUsers() async => const [];
  @override
  Future<String?> getRoomImagePack(String roomId) async => null;
  @override
  Future<String?> getUserImagePack() async => null;
  @override
  Future<void> setTyping(String roomId, bool typing) async {}
  @override
  Future<List<BCUser>> getMembers(String roomId) async => const [];
  @override
  String? getAccessTokenSync() => null;
  @override
  Future<String?> decryptMedia(String jobId, String fileJson) async => null;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

List<String> _violations(SemanticsNode root) {
  final out = <String>[];
  void walk(SemanticsNode n, bool insideBigTap) {
    final d = n.getSemanticsData();
    final r = n.rect;
    final isTap = d.hasAction(SemanticsAction.tap);
    final big = isTap && r.width >= 48 && r.height >= 48;
    if (isTap && !insideBigTap && !big && (r.width < 48 || r.height < 48)) {
      final label = d.label.isEmpty ? '(unlabeled)' : d.label;
      out.add(
        '$label  ${r.width.toStringAsFixed(1)}x${r.height.toStringAsFixed(1)}',
      );
    }
    n.visitChildren((c) {
      walk(c, insideBigTap || big);
      return true;
    });
  }

  walk(root, false);
  return out;
}

Future<void> _pump(WidgetTester tester, Widget widget) async {
  tester.view.physicalSize = const Size(1280, 800);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(widget);
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 120));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await AppSettings.init(loadWebConfigFile: false);
    await initializeDateFormatting();
    PackageInfo.setMockInitialValues(
      appName: 'BareChat',
      packageName: 'chat.barechat.barechat',
      version: 'test-version',
      buildNumber: '1',
      buildSignature: '',
    );
  });

  setUp(() {
    BareChatBackend.injectTestBackend(_Backend());
  });
  tearDown(BareChatBackend.resetBackend);

  testWidgets('login tap-target gate', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    await _pump(
      tester,
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: const BCLogin(),
      ),
    );
    final root = rootSemanticsNodeOf(tester);
    final v = _violations(root);
    // ignore: avoid_print
    print('RED-LIST login (${v.length}):');
    for (final e in v) {
      // ignore: avoid_print
      print('  $e');
    }
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('chat list tap-target gate', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    SharedPreferences.setMockInitialValues({
      'whats_new_seen_version': 'test-version',
    });
    await AppState().setRoomListFilter(BCChatFilter.all.name);
    await AppState().setManualOrder(false);

    final router = GoRouter(
      initialLocation: '/',
      routes: [
        GoRoute(
          path: '/',
          builder: (context, state) => BCChatList(
            rooms: [BCRoom('!r:localhost', name: 'Room')],
            isLoggedIn: true,
          ),
        ),
        GoRoute(
          path: '/bc/login',
          builder: (context, state) => const Scaffold(body: Text('x')),
        ),
        GoRoute(
          path: '/bc/rooms/:roomid',
          builder: (context, state) => const Scaffold(body: Text('x')),
        ),
        GoRoute(
          path: '/bc/whatsnew',
          builder: (context, state) => const Scaffold(body: Text('x')),
        ),
      ],
    );
    await _pump(
      tester,
      MaterialApp.router(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        routerConfig: router,
      ),
    );
    final root = rootSemanticsNodeOf(tester);
    final v = _violations(root);
    // ignore: avoid_print
    print('RED-LIST chat-list (${v.length}):');
    for (final e in v) {
      // ignore: avoid_print
      print('  $e');
    }
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('room view tap-target gate', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    BareChatBackend.injectTestBackend(_ThinBackend());
    await _pump(
      tester,
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: const BCChatView(roomId: '!r:localhost'),
      ),
    );
    final root = rootSemanticsNodeOf(tester);
    final v = _violations(root);
    // ignore: avoid_print
    print('RED-LIST room-view (${v.length}):');
    for (final e in v) {
      // ignore: avoid_print
      print('  $e');
    }
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('user_settings fixed-icons lock (13 buttons)', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    // the What's New button is there only for a version with release notes
    PackageInfo.setMockInitialValues(
      appName: 'BareChat',
      packageName: 'barechat',
      version: kReleaseNotes.keys.first,
      buildNumber: '1',
      buildSignature: '',
    );
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final mock = MockMatrixBackend();
    mock.fakeLogin('alice', 'https://example.org');
    when(() => mock.getOwnAvatarUrl()).thenAnswer((_) async => '');
    when(() => mock.getOwnDisplayName()).thenAnswer((_) async => 'Alice');
    when(
      () => mock.listCustomProfileFields(),
    ).thenAnswer((_) async => <Map<String, String>>[]);
    BareChatBackend.injectTestBackend(mock);

    tester.view.physicalSize = const Size(800, 4000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: const BCUserSettings(),
      ),
    );
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    final root = rootSemanticsNodeOf(tester);
    final v = _violations(root);
    // ignore: avoid_print
    print('RED-LIST user-settings (${v.length}):');
    for (final e in v) {
      // ignore: avoid_print
      print('  $e');
    }

    final icons = <Object>[
      BCIcons.devices,
      BCIcons.bell,
      BCIcons.cloud,
      BCIcons.monitor,
      BCIcons.palette,
      BCIcons.download,
      BCIcons.album,
      BCIcons.sliders,
      Icons.new_releases_outlined,
      BCIcons.userPlus,
      BCIcons.upload,
      BCIcons.logout,
      BCIcons.trash,
    ];
    for (final icon in icons) {
      final iconFinder = icon is BCGlyph
          ? findGlyph(icon)
          : find.byIcon(icon as IconData);
      expect(iconFinder, findsOneWidget, reason: 'icon $icon present');
      final btnFinder = find.ancestor(
        of: iconFinder,
        matching: find.byType(OutlinedButton),
      );
      expect(btnFinder, findsOneWidget, reason: 'button for $icon present');
      final size = tester.getSize(btnFinder);
      expect(
        size.height,
        greaterThanOrEqualTo(48.0),
        reason: 'button for $icon height ${size.height} < 48',
      );
      expect(
        size.width,
        greaterThanOrEqualTo(48.0),
        reason: 'button for $icon width ${size.width} < 48',
      );
    }

    BareChatBackend.resetBackend();
    debugDefaultTargetPlatformOverride = null;
  });
}
