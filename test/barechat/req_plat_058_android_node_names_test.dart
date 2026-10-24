// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-PLAT-058 (split out of the REQ-THEME-036 sweep, 2026-09-09): a real
// TalkBack/uiautomator pass on the TECNO BG6 found the chat-search EditText
// and eleven composer android.widget.Button nodes reporting NAF="true" — the
// node exists and is reachable, but carries no name of its own, because the
// description sits on a Tooltip/decoration ancestor Android does not expose
// as the focusable node. Distinct from REQ-THEME-036 (a control named only
// by tooltip, still screen-reader-reachable) and REQ-PLAT-056 (a node
// absent from the tree entirely).
//
// Two DIFFERENT root causes turned up here, not one:
//
//   1. chat_list.dart's search field used `hintText` for its accessible
//      name. `InputDecorator` merges the hint `Text` widget's own semantics
//      into the field's real node, but that widget fades out and is
//      removed once the field has content — so the name Android sees
//      vanishes once a user types anything. This only shows up once the
//      fade animation actually finishes (`pumpAndSettle()`, not a single
//      `pump()` right after `enterText` — a trap in its own right, caught
//      by this file's own sanity checks below). `floatingLabelBehavior:
//      FloatingLabelBehavior.never` was tried first and looked promising
//      after one `pump()`, but a `pumpAndSettle()` check falsified it: with
//      `.never` the label sits in the exact same on-screen slot as typed
//      text, so it is hidden once there's content too, for the same
//      overlap-avoidance reason `hintText` is. Fixed instead by switching
//      to `labelText` with the DEFAULT (`.auto`) floating behavior, which
//      floats the label above the field once focused or non-empty instead
//      of hiding it — the one visible change being that floating label,
//      only while the field is actually in use.
//
//   2. chat_input.dart's composer buttons were already given a label by
//      REQ-THEME-036's `Semantics(button: true, label: ..., excludeSemantics:
//      true, child: Tooltip(child: IconButton(onPressed: ...)))` wrapper —
//      but `excludeSemantics: true` discards the IconButton's own semantics
//      contribution ENTIRELY, including the `tap` action from `onPressed`.
//      Proven with a real SemanticsNode dump during this pass: the resulting
//      merged node carried `label`/`tooltip`/`isButton` but NO actions at
//      all — reachable and NAMED, but silently inert to a screen reader's
//      activate gesture, which is worse than "NAF" and invisible to a
//      NAF-only check. Fixed by adding an explicit `onTap:` to each outer
//      Semantics wrapper, mirroring the exact enable/disable condition the
//      descendant IconButton's own `onPressed` already used.
//
// Per this project's own REQ-PLAT-056 precedent ("this project's standing
// convention is that correct-looking code without on-device confirmation is
// not `implemented`"), fixing and testing this at the Flutter-semantics
// level does not by itself confirm Android's uiautomator no longer reports
// NAF — that requires a fresh TalkBack/uiautomator pass on real hardware,
// out of scope for this code-only pass (no device/VM access). The audit
// verdict stays `missing` for that reason alone, not because the code fix
// is unproven at the level this suite CAN check.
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

  group('sanity check: both broken shapes really do lose their accessible '
      'name/action — gives the fixes below teeth (falsified in the "still '
      'broken" direction first)', () {
    testWidgets('hintText-only search field: label reads the hint while empty '
        'but is GONE the moment the field has a value AND the fade animation '
        'settles (a single pump() right after enterText is not enough to see '
        'this — its own trap, caught here rather than repeated)', (
      tester,
    ) async {
      final ctrl = TextEditingController();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: TextField(
              controller: ctrl,
              decoration: const InputDecoration(hintText: 'Search rooms…'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      var data = tester
          .getSemantics(find.byType(EditableText))
          .getSemanticsData();
      expect(
        data.label,
        'Search rooms…',
        reason: 'the pre-fix shape does carry a name while empty',
      );

      await tester.enterText(find.byType(TextField), 'hello');
      await tester.pump();
      data = tester.getSemantics(find.byType(EditableText)).getSemanticsData();
      expect(
        data.label,
        'Search rooms…',
        reason:
            'right after enterText the fade-out animation has not '
            'finished, so the stale label is still there — checking here '
            'without settling would be a false "still passes" reading',
      );

      await tester.pumpAndSettle();
      data = tester.getSemantics(find.byType(EditableText)).getSemanticsData();
      expect(
        data.label,
        isEmpty,
        reason:
            'this is the exact defect, visible only once the fade '
            'animation actually settles: hintText stops contributing '
            'anything once the field is non-empty, so the real node '
            'Android sees goes back to carrying no name of its own',
      );
    });

    testWidgets('rejected fix: labelText + floatingLabelBehavior.never has the '
        'EXACT SAME disappears-once-typed defect as hintText, once settled', (
      tester,
    ) async {
      final ctrl = TextEditingController();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: TextField(
              controller: ctrl,
              decoration: const InputDecoration(
                labelText: 'Search rooms…',
                floatingLabelBehavior: FloatingLabelBehavior.never,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'hello');
      await tester.pumpAndSettle();

      final data = tester
          .getSemantics(find.byType(EditableText))
          .getSemanticsData();
      expect(
        data.label,
        isEmpty,
        reason:
            '.never keeps the label in the same on-screen slot as '
            'typed text, so it is hidden once there is content too — this '
            'was tried first and correctly rejected, not shipped',
      );
    });

    testWidgets('excludeSemantics wrapper with no onTap: labeled, but NOT '
        'actually actionable via the semantics tree', (tester) async {
      var tapped = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: Semantics(
                button: true,
                label: 'Emoji and stickers',
                excludeSemantics: true,
                // onTap deliberately omitted -- this is the shape REQ-THEME-036
                // shipped before this pass.
                child: Tooltip(
                  message: 'Emoji and stickers',
                  child: IconButton(
                    icon: const Icon(Icons.emoji_emotions_outlined),
                    onPressed: () => tapped = true,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      final node = tester.getSemantics(
        find.bySemanticsLabel('Emoji and stickers'),
      );
      expect(
        node.getSemanticsData().hasAction(SemanticsAction.tap),
        isFalse,
        reason:
            'excludeSemantics discards the IconButton\'s own tap '
            'action along with everything else it contributed',
      );
      tester.binding.pipelineOwner.semanticsOwner!.performAction(
        node.id,
        SemanticsAction.tap,
      );
      expect(
        tapped,
        isFalse,
        reason:
            'with no action registered, a screen reader\'s activate '
            'gesture reaches nothing at all',
      );
    });
  });

  group(
    'REQ-PLAT-058 FIXED: chat_list.dart search field keeps a stable name',
    () {
      Widget chatListOf(List<BCRoom> rooms) {
        final router = GoRouter(
          initialLocation: '/',
          routes: [
            GoRoute(
              path: '/',
              builder: (context, state) =>
                  BCChatList(rooms: rooms, isLoggedIn: true),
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

      testWidgets('the real BCChatList search field carries its own label, '
          'before AND after typing', (tester) async {
        tester.view.physicalSize = const Size(400, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          chatListOf([BCRoom('!a:s.org', name: 'Alpha Room')]),
        );
        await tester.pumpAndSettle();

        // The screen's own helper line under the search field is part of this
        // label: 548b61a ("chat_list_copy_semantics: restore consolidated
        // search hint + find-open-chats hint") put back both hints on purpose,
        // and Flutter merges the helper into the field's semantics label. The
        // point of this requirement is that the field carries its OWN name and
        // keeps it while typing -- not that the name is exactly two lines long.
        final field = find.byType(EditableText);
        expect(
          field,
          findsOneWidget,
          reason: 'exactly one text field on this screen: the room search bar',
        );

        var data = tester.getSemantics(field).getSemanticsData();
        expect(
          data.label,
          'Search chats\nSearch rooms…\nFind and open your chats here.',
          reason:
              'the real android.widget.EditText-mapped node now carries its own name',
        );
        expect(data.hasAction(SemanticsAction.tap), isTrue);

        await tester.enterText(find.byType(TextField).first, 'alpha');
        // pumpAndSettle, not pump(): the label only visibly disappears once
        // the fade/float animation actually finishes (see this file's own
        // sanity-check group above) -- checking too early would be a false
        // "still passes" reading, exactly the trap that shape fell into.
        await tester.pumpAndSettle();
        data = tester.getSemantics(field).getSemanticsData();
        expect(
          data.label,
          'Search chats\nSearch rooms…\nFind and open your chats here.',
          reason:
              'unlike the pre-fix hintText shape, the label survives typing '
              'once settled, not just for one frame',
        );
      });
    },
  );

  group('REQ-PLAT-058 FIXED: the 11 composer buttons this requirement '
      'named are labeled AND actionable via the semantics tree', () {
    Widget inputBarOf({
      required TextEditingController controller,
      VoidCallback? onEmoji,
      VoidCallback? onSticker,
      VoidCallback? onPickMedia,
      VoidCallback? onPasteImage,
      void Function(Duration?)? onSelfDestructTimerChanged,
      Duration? selfDestructTimer,
    }) {
      return MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: Scaffold(
          body: BCInputBar(
            controller: controller,
            focusNode: FocusNode(),
            onSend: () {},
            onPickMedia: onPickMedia ?? () {},
            onEmoji: onEmoji,
            onSticker: onSticker,
            onPasteImage: onPasteImage,
            onSelfDestructTimerChanged: onSelfDestructTimerChanged,
            selfDestructTimer: selfDestructTimer,
          ),
        ),
      );
    }

    testWidgets(
      'Emoji and stickers / Stickers / Attach a file / Paste image: '
      'each is findable by label and its tap action invokes the real callback',
      (tester) async {
        var emojiTapped = false;
        var stickerTapped = false;
        var attachTapped = false;
        var pasteTapped = false;
        await tester.pumpWidget(
          inputBarOf(
            controller: TextEditingController(),
            onEmoji: () => emojiTapped = true,
            onSticker: () => stickerTapped = true,
            onPickMedia: () => attachTapped = true,
            onPasteImage: () => pasteTapped = true,
          ),
        );
        await tester.pumpAndSettle();

        for (final entry in {
          'Emoji and stickers': () => emojiTapped,
          'Stickers': () => stickerTapped,
          'Attach a file': () => attachTapped,
          'Paste image from clipboard': () => pasteTapped,
        }.entries) {
          final node = tester.getSemantics(find.bySemanticsLabel(entry.key));
          final data = node.getSemanticsData();
          expect(
            data.hasAction(SemanticsAction.tap),
            isTrue,
            reason:
                '"${entry.key}" must carry a real tap action, not just a label',
          );
          tester.binding.pipelineOwner.semanticsOwner!.performAction(
            node.id,
            SemanticsAction.tap,
          );
          expect(
            entry.value(),
            isTrue,
            reason:
                'performing the semantics tap action on "${entry.key}" must invoke its real callback',
          );
        }
      },
    );

    testWidgets('Self-destruct timer: labeled and actionable when enabled, '
        'and its label reflects the armed/disarmed state', (tester) async {
      await tester.pumpWidget(
        inputBarOf(
          controller: TextEditingController(),
          onSelfDestructTimerChanged: (_) {},
          selfDestructTimer: null,
        ),
      );
      await tester.pumpAndSettle();

      final off = tester.getSemantics(
        find.bySemanticsLabel('Self-destruct timer (off)'),
      );
      expect(off.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);

      await tester.pumpWidget(
        inputBarOf(
          controller: TextEditingController(),
          onSelfDestructTimerChanged: (_) {},
          selfDestructTimer: const Duration(minutes: 5),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.bySemanticsLabel('Self-destruct timer (off)'), findsNothing);
      final on = tester.getSemantics(
        find.bySemanticsLabel('Self-destruct: 5 minutes'),
      );
      expect(on.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
    });

    // A1: the six formatting buttons are no longer always-visible nodes under
    // the input — they are menu items behind one button. The guarantee this
    // group exists for is unchanged and is measured at the new place: the
    // button is named and actionable from the semantics tree, and choosing a
    // command from it really wraps the selection.
    testWidgets('the formatting button is named and actionable, and each '
        'command it opens really wraps the selected text', (tester) async {
      final ctrl = TextEditingController(text: 'hello');
      ctrl.selection = const TextSelection(baseOffset: 0, extentOffset: 5);
      await tester.pumpWidget(inputBarOf(controller: ctrl));
      await tester.pumpAndSettle();

      final node = tester.getSemantics(find.bySemanticsLabel('Formatting'));
      expect(node.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
      tester.binding.pipelineOwner.semanticsOwner!.performAction(
        node.id,
        SemanticsAction.tap,
      );
      await tester.pumpAndSettle();

      expect(
        ctrl.text,
        'hello',
        reason: 'opening the menu must not itself touch the draft',
      );

      for (final entry in const {
        'Bold': '**hello**',
        'Italic': '_hello_',
        'Strikethrough': '~~hello~~',
        'Inline code': '`hello`',
        'Quote': '> hello',
        'Link': '[hello](https://)',
      }.entries) {
        expect(
          find.text(entry.key),
          findsOneWidget,
          reason: '${entry.key} must be reachable by name',
        );
        await tester.tap(find.text(entry.key));
        await tester.pumpAndSettle();
        expect(
          ctrl.text,
          entry.value,
          reason:
              '${entry.key} must still reach the real wrapper callback, '
              'not merely exist as a menu row with nothing behind it',
        );
        // Re-open for the next command, and put the selection back.
        ctrl.text = 'hello';
        ctrl.selection = const TextSelection(baseOffset: 0, extentOffset: 5);
        await tester.tap(find.byIcon(Icons.text_fields));
        await tester.pumpAndSettle();
      }
    });

    testWidgets('Send: disabled (no tap action) with empty text, gains a real '
        'tap action once there is text to send', (tester) async {
      final ctrl = TextEditingController();
      var sent = false;
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: Scaffold(
            body: BCInputBar(
              controller: ctrl,
              focusNode: FocusNode(),
              onSend: () => sent = true,
              onPickMedia: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      var node = tester.getSemantics(find.bySemanticsLabel('Send'));
      expect(
        node.getSemanticsData().hasAction(SemanticsAction.tap),
        isFalse,
        reason:
            'an empty composer must not expose a working Send action, matching '
            'the visible IconButton\'s own disabled (onPressed: null) state',
      );

      await tester.enterText(find.byType(TextField).first, 'hi');
      await tester.pump();
      node = tester.getSemantics(find.bySemanticsLabel('Send'));
      expect(node.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
      tester.binding.pipelineOwner.semanticsOwner!.performAction(
        node.id,
        SemanticsAction.tap,
      );
      expect(sent, isTrue);
    });
  });
}
