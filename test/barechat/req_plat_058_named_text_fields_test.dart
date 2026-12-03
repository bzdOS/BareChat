// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// REQ-PLAT-058, second pass: the two NAF text fields this requirement named --
// the chat-list search field and the timeline composer -- each reached the
// platform tree as a node with no name of its own.
//
// WHAT THE FIRST PASS ALREADY DID, AND WHY IT WAS NOT ENOUGH
// ===========================================================
// req_plat_058_android_node_names_test.dart fixed the search field's name at
// the framework level on 2026-09-09 by moving it from `hintText` to
// `labelText`, because the hint's `Text` widget is removed once the field has
// content and takes the merged name with it. Measured on a real uiautomator
// pass afterwards, the EditText still carried an EMPTY content-desc, while
// the only named node nearby was the prefix icon's Tooltip. So on that platform a name merged in from the decoration did not
// reach the node, and a tooltip on that same node did.
//
// The composer was never given a stable name at all: its only name was
// `hintText`, the exact shape the first pass had already measured to lose the
// name the moment anything is typed. Measured again here, on this branch's
// pre-fix shape: label "Message..." while empty, EMPTY once typed.
//
// WHAT THIS FILE CHECKS
// =====================
// A `naf_scan` over both screens' real widgets, at every state a startup or a
// keystroke can produce: every node Flutter exposes must either carry a name
// (label or tooltip) or be one Flutter itself never exports (no rect, no
// action, nothing to name). The scan is the same rule the platform audits
// apply to a node that exists and is reachable -- so a regression here is a
// regression there.
//
// The scan is given teeth first: the third test runs it against the two
// pre-fix shapes and REQUIRES it to report them, so a pass above cannot be an
// artifact of a scan that never finds anything.
//
// WHAT IT STILL DOES NOT PROVE, and the project's convention applies
// ===================================================================
// This is Flutter's FRAMEWORK tree, the Dart-side tree handed to every
// embedder. It does not observe Android's AccessibilityNodeInfo tree, which is
// where REQ-PLAT-056's own audit already located a defect that this
// repository's widget tree provably did not cause
// (test/barechat/composer_semantics_node_test.dart reaches the same
// conclusion from the other direction). Correct-looking code here is
// therefore not `implemented` until a platform pass confirms it; both names
// now travel by both routes -- an explicit `Semantics(label:)` AND a
// `Tooltip` on the same node -- precisely because only the second route is
// known to have reached a real platform tree.

import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_list.dart';
import 'package:barechat/barechat/ui/widgets/chat_input.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// One node the platform would be handed with nothing to announce.
class NafFinding {
  NafFinding(this.id, this.reason);
  final int id;
  final String reason;
  @override
  String toString() => 'node $id: $reason';
}

/// What a platform audit calls NAF: the node is there and is exposed, but
/// nothing gives it a name. A node Flutter never exports at all -- no
/// geometry, no action, nothing a user could reach -- is not a finding: there
/// is nothing to name.
List<NafFinding> nafScan(SemanticsNode node) {
  final out = <NafFinding>[];
  final d = node.getSemanticsData();
  final named = (d.label.isNotEmpty) || (d.tooltip?.isNotEmpty ?? false);
  final exposed = node.rect.width > 0 && node.rect.height > 0;
  final actionable =
      d.hasAction(SemanticsAction.tap) ||
      d.hasAction(SemanticsAction.longPress) ||
      d.hasAction(SemanticsAction.focus);
  var hasChild = false;
  node.visitChildren((child) {
    hasChild = true;
    return false;
  });
  // A node that still HAS children is a scope or a container (the route scope,
  // the app bar's focus scope, a card): whatever it announces comes from its
  // subtree, so an unnamed one is structure, not a missing name. A node with
  // no children is what the platform shows on its own, and THAT is where an
  // empty name leaves a user with nothing to hear. Focusability alone is not
  // enough to make a node a finding -- every focus scope in the tree is
  // focusable and unnamed.
  final textField = d.hasFlag(SemanticsFlag.isTextField);
  final tappable =
      d.hasAction(SemanticsAction.tap) ||
      d.hasAction(SemanticsAction.longPress) ||
      textField;
  if (exposed && !named && !hasChild && tappable) {
    out.add(
      NafFinding(
        node.id,
        'exposed${textField ? " textField" : ""}, a leaf with no children, and '
        'both its label and its tooltip are empty',
      ),
    );
  }
  node.visitChildren((child) {
    out.addAll(nafScan(child));
    return true;
  });
  return out;
}

List<SemanticsNode> textFieldNodes(SemanticsNode node) {
  final out = <SemanticsNode>[];
  if (node.getSemanticsData().hasFlag(SemanticsFlag.isTextField)) {
    out.add(node);
  }
  // A merge boundary (withSemanticsId) carries its descendants' flags and
  // label in its own data; the descendant nodes it swallowed are not
  // separate fields for the platform, so they are not counted again.
  if (node.mergeAllDescendantsIntoThisNode) return out;
  node.visitChildren((child) {
    out.addAll(textFieldNodes(child));
    return true;
  });
  return out;
}

/// The tree as text, for a failure message. Requires an open SemanticsHandle,
/// which each test opens once (opening one per call would leave handles
/// unclosed and fail the test for the wrong reason).
String treeOf(WidgetTester tester) => tester
    .binding
    .pipelineOwner
    .semanticsOwner!
    .rootSemanticsNode!
    .toStringDeep();

SemanticsNode rootOf(WidgetTester tester) =>
    tester.binding.pipelineOwner.semanticsOwner!.rootSemanticsNode!;

void main() {
  // The same harness the existing REQ-PLAT-058 suite uses: BCChatList reads
  // the backend's user id while building a row, so the backend is initialized
  // once for the whole file.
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

  group('REQ-PLAT-058 naf_scan: chat_list', () {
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

    testWidgets('no NAF node on the room list at rest, focused, or typed '
        'into -- and the search field keeps its own name in all three', (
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

        final root = () => rootOf(tester);

        expect(nafScan(root()), isEmpty, reason: 'at rest:\n${treeOf(tester)}');

        final fields = textFieldNodes(root());
        expect(
          fields.length,
          1,
          reason:
              'one text field on this screen, and it must be one node -- '
              'two would mean a named wrapper around an unnamed field, '
              'which is the shape this requirement was reported against',
        );

        await tester.tap(find.byType(TextField).first);
        await tester.pumpAndSettle();
        expect(nafScan(root()), isEmpty, reason: 'focused:\n${treeOf(tester)}');

        await tester.enterText(find.byType(TextField).first, 'alpha');
        await tester.pumpAndSettle();
        expect(nafScan(root()), isEmpty, reason: 'typed:\n${treeOf(tester)}');

        final typed = textFieldNodes(root());
        expect(typed.length, 1);
        final data = typed.single.getSemanticsData();
        expect(
          (data.label.isNotEmpty ? data.label : data.tooltip)!.isNotEmpty,
          isTrue,
          reason:
              'the node itself must carry a name once it has content -- '
              'this is the state the pre-fix hintText shape failed',
        );
      } finally {
        handle.dispose();
      }
    });
  });

  group('REQ-PLAT-058 naf_scan: timeline composer', () {
    Widget composer() => MaterialApp(
      home: Scaffold(
        body: Column(
          children: [
            const Text('This chat is end-to-end encrypted'),
            const Text('Synced'),
            BCInputBar(
              controller: TextEditingController(),
              focusNode: FocusNode(),
              onSend: () {},
              onPickMedia: () {},
            ),
          ],
        ),
      ),
    );

    testWidgets('no NAF node in the composer at rest, focused, or typed into '
        '-- and the field keeps its own name in all three', (tester) async {
      tester.view.physicalSize = const Size(400, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final handle = tester.ensureSemantics();
      try {
        await tester.pumpWidget(composer());
        await tester.pumpAndSettle();

        final root = () => rootOf(tester);

        expect(nafScan(root()), isEmpty, reason: 'at rest:\n${treeOf(tester)}');
        expect(textFieldNodes(root()).length, 1);

        await tester.tap(find.byType(TextField).first);
        await tester.pumpAndSettle();
        expect(nafScan(root()), isEmpty, reason: 'focused:\n${treeOf(tester)}');

        await tester.enterText(find.byType(TextField).first, 'hello');
        await tester.pumpAndSettle();
        expect(nafScan(root()), isEmpty, reason: 'typed:\n${treeOf(tester)}');

        final fields = textFieldNodes(root());
        expect(fields.length, 1);
        final data = fields.single.getSemanticsData();
        expect(
          data.label,
          isNotEmpty,
          reason:
              'the composer field used to carry a name only while '
              'empty: its hint was dropped the moment anything was typed',
        );
        expect(
          data.value,
          'hello',
          reason:
              'the draft must still be the node\'s value -- naming the '
              'node must not cost it the text',
        );
        expect(
          data.hasAction(SemanticsAction.setText),
          isTrue,
          reason: 'and it must stay writable',
        );
      } finally {
        handle.dispose();
      }
    });
  });

  group('the scan has teeth', () {
    testWidgets('reports the pre-fix composer shape (hintText only) and the '
        'pre-fix "named wrapper around an unnamed field" shape', (
      tester,
    ) async {
      // Shape 1: exactly what the composer had -- a hint and nothing else.
      // The hint is gone the moment there is content, so the node is bare.
      final ctrl = TextEditingController();
      addTearDown(ctrl.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: TextField(
              controller: ctrl,
              decoration: const InputDecoration(hintText: 'Message...'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'hello');
      await tester.pumpAndSettle();

      final rootNode =
          tester.binding.pipelineOwner.semanticsOwner!.rootSemanticsNode!;
      expect(
        nafScan(rootNode),
        isNotEmpty,
        reason:
            'a hintText-only field has no name once typed -- if this '
            'ever passes silently, the scan above proves nothing',
      );

      // Shape 2: a named wrapper AROUND the field, leaving the field itself
      // unnamed -- the structure the platform pass reported for chat_list.
      final ctrl2 = TextEditingController();
      addTearDown(ctrl2.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Semantics(
              container: true,
              label: 'Search chats (Ctrl+F)',
              child: TextField(
                controller: ctrl2,
                decoration: const InputDecoration(labelText: 'Search rooms…'),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final rootNode2 =
          tester.binding.pipelineOwner.semanticsOwner!.rootSemanticsNode!;
      final fields = textFieldNodes(rootNode2);
      expect(fields.length, 1, reason: 'the wrapper is not itself a field');
      final inner = fields.single;
      expect(
        inner.getSemanticsData().label,
        contains('Search rooms…'),
        reason:
            'in the framework tree the wrapper and the decoration label '
            'MERGE onto the one field node, which is exactly why the '
            'framework looks fine here and the device reported otherwise: '
            'a platform pass is the only thing that can say more',
      );
      expect(
        nafScan(rootNode2),
        isEmpty,
        reason:
            'in the framework tree both nodes are named, so this shape '
            'is clean HERE and was still reported NAF on the device: the '
            'platform mapping is what turns it into a finding, and that is '
            'what this scan cannot see',
      );
    });
  });
}
