// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-PLAT-058 (semantic-label pass): the chat-list search field
// had no accessible name on the platform in any state. Measured on a fresh
// uiautomator pass (TSV 460-a11y-search-{rest,focus,typed}): with `labelText`
// alone the real EditText's content-desc AND text are empty at rest, in focus
// and after typing -- a name merged in from the decoration does not reach the
// Android node -- while the only named node in the neighbourhood is the prefix
// icon's own Tooltip ("Поиск чатов (Ctrl+F)").
//
// THE FIX (lib/barechat/ui/chat_list.dart, _searchBar): the same shape the
// composer already uses for the identical defect (chat_input.dart) --
// `MergeSemantics` + an explicit `Semantics(label:)` around the field. That
// folds the name into the field's OWN node: one text-field node, not a named
// wrapper around an unnamed field, the name present in every state, the draft
// kept as the node's value with every action intact. `labelText` (the floating
// label) and the prefix icon's tooltip are untouched, so the merged node's
// label is the semantic name first, then the visible label.
//
// WHAT THIS FILE CHECKS: the field's own semantics node carries the name
// "Search chats" at rest, focused and after typing; there is exactly one
// text-field node on the screen; the node keeps its tap action and its value;
// the prefix icon's tooltip node still exists as a separate, untouched node.
//
// WHAT IT DOES NOT PROVE: this is Flutter's FRAMEWORK tree, the Dart-side tree
// handed to every embedder. It does not observe Android's AccessibilityNodeInfo
// tree, where the defect was measured -- the device dump (acceptance (b) of
// the device dump is the only thing that can confirm the name reaches the
// android.widget.EditText node itself.
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_list.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'support/semantics.dart';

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

  setUp(() async {
    SharedPreferences.setMockInitialValues({
      'whats_new_seen_version': 'test-version',
    });
    await AppState().setRoomListFilter(BCChatFilter.all.name);
    await AppState().setManualOrder(false);
  });

  group('REQ-PLAT-058 semantic-label pass: chat_list search field', () {
    Widget chatList() {
      final router = GoRouter(
        initialLocation: '/',
        routes: [
          GoRoute(
            path: '/',
            builder: (context, state) => BCChatList(
              rooms: [BCRoom('!a:s.org', name: 'Alpha Room')],
              isLoggedIn: true,
            ),
          ),
          GoRoute(
            path: '/bc/login',
            builder: (context, state) =>
                const Scaffold(body: Text('fake login screen')),
          ),
          GoRoute(
            path: '/bc/rooms/:roomid',
            builder: (context, state) =>
                const Scaffold(body: Text('fake room screen')),
          ),
          GoRoute(
            path: '/bc/whatsnew',
            builder: (context, state) =>
                const Scaffold(body: Text('fake whatsnew screen')),
          ),
        ],
      );
      return MaterialApp.router(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        routerConfig: router,
      );
    }

    SemanticsNode rootOf(WidgetTester tester) => rootSemanticsNodeOf(tester);

    List<SemanticsNode> textFieldNodes(SemanticsNode node) {
      final out = <SemanticsNode>[];
      if (node.getSemanticsData().hasSemanticsFlag(SemanticsFlag.isTextField)) {
        out.add(node);
      }
      node.visitChildren((child) {
        out.addAll(textFieldNodes(child));
        return true;
      });
      return out;
    }

    testWidgets('the search field\'s OWN node carries the name "Search chats" '
        'at rest, focused and after typing -- one field node, not a named '
        'wrapper around an unnamed field', (tester) async {
      tester.view.physicalSize = const Size(400, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final handle = tester.ensureSemantics();
      try {
        await tester.pumpWidget(chatList());
        await tester.pumpAndSettle();

        // Rest: the field's own node (the one Android maps to the EditText)
        // already carries the name -- this is the state the device pass
        // reported as content-desc empty.
        var fields = textFieldNodes(rootOf(tester));
        expect(
          fields.length,
          1,
          reason:
              'exactly one text-field node on this screen: a named '
              'wrapper around an unnamed field is the defect shape itself',
        );
        var data = fields.single.getSemanticsData();
        expect(
          data.label,
          contains('Search chats'),
          reason: 'the field\'s own node must carry the semantic name',
        );
        expect(
          data.hasAction(SemanticsAction.tap),
          isTrue,
          reason: 'naming the node must not cost it its tap action',
        );

        // Focused: the name survives focus.
        await tester.tap(find.byType(TextField).first);
        await tester.pumpAndSettle();
        fields = textFieldNodes(rootOf(tester));
        expect(fields.length, 1);
        data = fields.single.getSemanticsData();
        expect(
          data.label,
          contains('Search chats'),
          reason: 'the name must survive focus',
        );

        // Typed: the name survives typing once settled (pumpAndSettle, not
        // pump() -- the fade/float animation is the trap the earlier passes
        // of this requirement already documented), and the draft is still the
        // node's value.
        await tester.enterText(find.byType(TextField).first, 'alpha');
        await tester.pumpAndSettle();
        fields = textFieldNodes(rootOf(tester));
        expect(fields.length, 1);
        data = fields.single.getSemanticsData();
        expect(
          data.label,
          contains('Search chats'),
          reason: 'the name must survive typing once settled',
        );
        expect(
          data.value,
          'alpha',
          reason: 'the draft must still be the node\'s value',
        );
        expect(data.hasAction(SemanticsAction.tap), isTrue);
      } finally {
        handle.dispose();
      }
    });

    testWidgets('the prefix icon\'s tooltip node is untouched: still a '
        'separate node with its own name, not merged into the field', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(400, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final handle = tester.ensureSemantics();
      try {
        await tester.pumpWidget(chatList());
        await tester.pumpAndSettle();

        final root = rootOf(tester);
        final fields = textFieldNodes(root);
        expect(fields.length, 1);

        // The tooltip node the device pass measured as the only named node
        // next to the field must still exist as its own node: the fix adds
        // the field's name, it does not move or consume the icon's tooltip.
        bool found = false;
        void walk(SemanticsNode node) {
          final d = node.getSemanticsData();
          if (d.tooltip?.contains('Search chats (Ctrl+F)') ?? false) {
            found = true;
            expect(
              node.id,
              isNot(fields.single.id),
              reason: 'the tooltip node and the field node must be distinct',
            );
            expect(
              d.hasSemanticsFlag(SemanticsFlag.isTextField),
              isFalse,
              reason:
                  'the tooltip node is the prefix icon\'s, not the field\'s',
            );
          }
          node.visitChildren((child) {
            walk(child);
            return true;
          });
        }

        walk(root);
        expect(
          found,
          isTrue,
          reason: 'the prefix icon\'s tooltip node must still be in the tree',
        );
      } finally {
        handle.dispose();
      }
    });
  });
}
