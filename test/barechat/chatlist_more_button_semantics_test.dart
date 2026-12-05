// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// The chat list's "more" button as the platform accessibility layer sees it:
// ONE merged node with identifier chatlist.popup-room-options, label and
// tooltip l10n.more, the button flag and a tap action. The Windows scenario
// finds the button by that name when MSAA carries no automation ids.
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:barechat/barechat/ui/chat_list.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'b3_chat_view_harness.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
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
    await BareChatBackend().init();
  });

  testWidgets('more button is one node: identifier, label, tooltip, button, tap',
      (tester) async {
    final handle = tester.ensureSemantics();
    BareChatBackend.injectTestBackend(B3ChatBackend());
    addTearDown(BareChatBackend.resetBackend);
    final r = GoRouter(
      initialLocation: '/bc/rooms',
      routes: [
        GoRoute(
          path: '/bc/rooms',
          builder: (context, state) => BCChatList(isLoggedIn: true),
        ),
        GoRoute(path: '/bc/login', builder: (_, _) => const Text('login')),
        GoRoute(path: '/bc/whatsnew', builder: (_, _) => const Text('whatsnew')),
      ],
    );
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp.router(
        theme: ThemeData(extensions: const [BCTokens.light]),
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        routerConfig: r,
      ),
    );
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 500));

    final nodes = <SemanticsNode>[];
    void walk(SemanticsNode n) {
      if (!n.isMergedIntoParent &&
          n.getSemanticsData().identifier == ChatlistIds.popupRoomOptions) {
        nodes.add(n);
      }
      n.visitChildren((c) {
        walk(c);
        return true;
      });
    }

    walk(tester.binding.pipelineOwner.semanticsOwner!.rootSemanticsNode!);
    expect(nodes, hasLength(1), reason: 'exactly one node carries the id');
    final d = nodes.single.getSemanticsData();
    // ignore: avoid_print
    print('MORE-NODE label=${d.label.replaceAll('\n', '\\n')} '
        'tooltip=${d.tooltip.replaceAll('\n', '\\n')} '
        'isButton=${d.flagsCollection.isButton} '
        'tap=${d.hasAction(SemanticsAction.tap)}');
    final more = L10n.of(tester.element(find.byType(BCChatList))).more;
    expect(d.identifier, 'chatlist.popup-room-options');
    expect(d.label, more);
    expect(d.tooltip, more);
    expect(d.flagsCollection.isButton, isTrue);
    expect(d.hasAction(SemanticsAction.tap), isTrue);
    BareChatBackend().stopSync();
    await tester.pumpWidget(const SizedBox());
    handle.dispose();
  });
}
