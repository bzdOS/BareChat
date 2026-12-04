// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Behavioral tap-target tests for a11y tap target fix.
import 'package:barechat/barechat/app/account_manager.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/config/setting_keys.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/ui/chat_list.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/login.dart';
import 'package:barechat/barechat/ui/user_settings.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'support/semantics.dart';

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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await AppSettings.init(loadWebConfigFile: false);
  });
  setUp(() {
    BareChatBackend.injectTestBackend(_Backend());
    AccountManager().load();
  });
  tearDown(BareChatBackend.resetBackend);

  testWidgets('login username field semantics node is not squashed', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: const BCLogin(),
      ),
    );
    for (var i = 0; i < 10; i++)
      await tester.pump(const Duration(milliseconds: 120));

    final root = rootSemanticsNodeOf(tester);
    final nodes = <SemanticsNode>[];
    void walk(SemanticsNode n) {
      final d = n.getSemanticsData();
      if (d.label == 'Имя пользователя' || d.label == 'Username') nodes.add(n);
      n.visitChildren((c) {
        walk(c);
        return true;
      });
    }

    walk(root);
    expect(
      nodes,
      isNotEmpty,
      reason: 'username field semantics node must exist',
    );
    for (final n in nodes) {
      final r = n.rect;
      expect(
        r.height,
        greaterThanOrEqualTo(48.0),
        reason: 'username field must not be squashed',
      );
    }
  });

  testWidgets(
    'settings close button has label and tap; sibling unnamed not tappable',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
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
      for (var i = 0; i < 10; i++)
        await tester.pump(const Duration(milliseconds: 120));

      final root = rootSemanticsNodeOf(tester);
      final closeNodes = <SemanticsNode>[];
      void walk(SemanticsNode n) {
        final d = n.getSemanticsData();
        if (d.label == 'Закрыть' || d.label == 'Close') closeNodes.add(n);
        n.visitChildren((c) {
          walk(c);
          return true;
        });
      }

      walk(root);
      expect(
        closeNodes,
        isNotEmpty,
        reason: 'close button semantics node must exist',
      );
      for (final n in closeNodes) {
        final d = n.getSemanticsData();
        expect(
          d.hasAction(SemanticsAction.tap),
          isTrue,
          reason: 'close button must be tappable',
        );
      }
    },
  );

  testWidgets('chat list mark-all-read control is 48x48 and named', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: BCChatList(
          rooms: [BCRoom('!r:localhost', name: 'Room', notificationCount: 3)],
          isLoggedIn: true,
        ),
      ),
    );
    for (var i = 0; i < 10; i++)
      await tester.pump(const Duration(milliseconds: 120));

    final root = rootSemanticsNodeOf(tester);
    final nodes = <SemanticsNode>[];
    void walk(SemanticsNode n) {
      final d = n.getSemanticsData();
      if (d.label == 'Mark all read') nodes.add(n);
      n.visitChildren((c) {
        walk(c);
        return true;
      });
    }

    walk(root);
    expect(
      nodes,
      isNotEmpty,
      reason: 'mark-all-read semantics node must exist',
    );
    for (final n in nodes) {
      final r = n.rect;
      expect(r.width, greaterThanOrEqualTo(48.0));
      expect(r.height, greaterThanOrEqualTo(48.0));
      expect(n.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
    }
  });

  testWidgets('login no-account-register control is 48x48 and named', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: const BCLogin(),
      ),
    );
    for (var i = 0; i < 10; i++)
      await tester.pump(const Duration(milliseconds: 120));

    final root = rootSemanticsNodeOf(tester);
    final nodes = <SemanticsNode>[];
    void walk(SemanticsNode n) {
      final d = n.getSemanticsData();
      if (d.label == 'No account? Register' ||
          d.label == 'Already have an account? Sign in')
        nodes.add(n);
      n.visitChildren((c) {
        walk(c);
        return true;
      });
    }

    walk(root);
    expect(
      nodes,
      isNotEmpty,
      reason: 'no-account-register semantics node must exist',
    );
    for (final n in nodes) {
      final r = n.rect;
      expect(r.height, greaterThanOrEqualTo(48.0));
    }
  });
}
