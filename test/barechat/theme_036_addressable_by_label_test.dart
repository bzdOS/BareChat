// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-THEME-036: "Every interactive control carries a semantics LABEL, not
// only a tooltip." REQ-THEME-036's own audit (measured
// 2026-08-27) splits the 25 controls it found into two DIFFERENT defects,
// and this file keeps that split rather than treating them as one:
//
//   * TOOLTIP-ONLY (the room-header icons in chat_view.dart as they stood
//     when this file was written — eleven of them): the actionable
//     SemanticsNode carries a non-empty `tooltip` field but an EMPTY
//     `label` field. A screen reader already announces these fine (the
//     audit's own words: "so REQ-THEME-019 is satisfied and this is not an
//     accessibility defect") — what's broken is that `find.bySemanticsLabel`
//     and this project's own devctl `activate` cannot reach them, because
//     neither looks at the `tooltip` field. This happens because
//     `IconButton`'s own `tooltip:` param wraps an internal `Tooltip` INSIDE
//     the button's own outer `Semantics(button: true, enabled: ...)` node —
//     both merge into one node, contributing `tooltip` but never `label`.
//
//   * UNLABELED (14 controls: 7 in chat_input.dart's attachment/send row —
//     2 more than the stale "5" the 2026-08-27 count reported, since
//     Send-Later/self-destruct-timer were added to the composer afterward
//     (see this file's own header note below) — 6 in chat_input.dart's
//     formatting row, and 1 in whats_new.dart): the actionable node carries
//     NEITHER label NOR tooltip. This happens with the OPPOSITE nesting —
//     an OUTER `Tooltip(message: ..., child: IconButton(...))` where
//     IconButton's OWN `tooltip:` param is left unset — under which the
//     tooltip text lands on a different (non-actionable) node than the
//     button's own, so the button itself is genuinely nameless to every
//     finder AND every screen reader.
//
// Both classes are fixed the same way here: an outer
// `Semantics(button: true, label: ..., excludeSemantics: true)` collapses
// whatever the original subtree contributed into one node carrying a real
// label. `excludeSemantics` only touches the accessibility tree — it does
// not affect keyboard `Focus`/Tab traversal (a separate system) or the
// on-hover tooltip bubble (owned by the `Tooltip`/`IconButton` widget
// itself, not by the semantics tree) — so neither is changed by this fix.
//
// The audit's own THIRD control (a 40x40 button beside the login password
// field) turned out, on inspection, to already be fixed: git blame on
// lib/barechat/ui/login.dart's show/hide-password IconButton shows commit
// 78e9c4707 ("a11y-fix: login screen a11y and copy fixes from the
// snapshot ledger", 2026-09-04) already added a `Semantics(label: ...)`
// around its icon — AFTER the 2026-08-27 measurement this requirement's
// gap text is based on. That control had no real-semantics test of its own
// before this file; the reproduction group at the bottom adds one, but the
// fix itself is not this pass's work.
//
// Likewise, the audit's "input field wrapper" unlabeledActionable node is
// not reproduced or fixed here: it is the bare `Focus(onKeyEvent: ...)`
// wrapper chat_input.dart puts around the composer's TextField, and commit
// c73beb534 ("REQ-PLAT-056: root cause is the Android embedder, not our
// widget tree", 2026-08-28 — one day after the THEME-036 measurement)
// already set `includeSemantics: false` on it, which stops it contributing
// ANY semantics node (Flutter's Focus widget, per
// flutter/lib/src/widgets/focus_scope.dart, adds a Semantics node only when
// includeSemantics is true) — see test/barechat/composer_semantics_node_test
// .dart, which already guards this. Both are exactly the kind of drifted
// citation REQ-THEME-019's own audit entry warns about ("Audit citations
// drift across passes as line numbers shift and code gets refactored").
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/features/whats_new.dart';
import 'package:barechat/barechat/ui/chat_list.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/barechat/ui/widgets/chat_input.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:record_platform_interface/record_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'support/semantics.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';
import 'support/glyph_finder.dart';

/// BCChatView eagerly constructs a VoiceUseCase/AudioRecorder whose
/// constructor calls RecordPlatform.instance.create() — same fake
/// chat_view_header_keyboard_test.dart/chat_view_camera_test.dart use.
class _NoopRecordPlatform extends RecordPlatform {
  @override
  Future<void> create(String recorderId) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const _roomId = '!doesnotexist:localhost';

/// Same drain chat_view_header_keyboard_test.dart uses for this exact
/// widget's one pre-existing, unrelated AppBar-leading layout overflow.
void _drainKnownExceptions(WidgetTester tester) {
  var drained = 0;
  var e = tester.takeException();
  while (e != null) {
    expect(
      e.toString(),
      contains('RenderFlex overflowed'),
      reason: 'Unexpected exception during BCChatView pump: $e',
    );
    drained++;
    e = tester.takeException();
  }
  expect(
    drained,
    lessThanOrEqualTo(1),
    reason:
        'This widget is known to produce at most one pre-existing '
        'layout overflow here; a NEW one has appeared.',
  );
}

/// Opens the room-options overflow menu through the control's own semantics
/// node rather than its tooltip. REQ-THEME-036's point is that these controls
/// are activatable by label (the project's devctl `activate` drives
/// `SemanticsAction.tap`), so the tooltip-only tap path must not be the one
/// under test here.
Future<void> _openRoomOptionsMenu(WidgetTester tester) async {
  final node = tester.getSemantics(find.bySemanticsLabel('Room options'));
  expect(
    node.getSemanticsData().hasAction(SemanticsAction.tap),
    isTrue,
    reason:
        'the relabelled room-options control must carry a real tap '
        'action, not just a label',
  );
  semanticsOwnerOf(tester).performAction(node.id, SemanticsAction.tap);
  await tester.pumpAndSettle();
}

/// The header and the overflow menu both stop being fully built on the
/// default test surface: the actions row is a scroll viewport there, and the
/// menu popup is a scrollable of its own, so rows past its fold are never
/// constructed. Every control this file measures is either in one of those or
/// in the other, so the surface is set where both exist in full.
void _useFullSurface(WidgetTester tester) {
  tester.view.physicalSize = const Size(1200, 3200);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await BareChatBackend().init();
    await initializeDateFormatting();
  });

  setUp(() {
    RecordPlatform.instance = _NoopRecordPlatform();
  });

  group('sanity check: the two broken shapes really are unreachable by label '
      '(gives the fix below teeth — falsified in the "still broken" '
      'direction first)', () {
    testWidgets(
      'tooltip-only shape (IconButton\'s own tooltip: set, no wrapper) '
      'is NOT findable by its tooltip text via bySemanticsLabel',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Center(
                child: IconButton(
                  icon: const BCIcon(BCIcons.refresh),
                  tooltip: 'Refresh messages (Ctrl+R)',
                  onPressed: () {},
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        expect(
          find.bySemanticsLabel('Refresh messages (Ctrl+R)'),
          findsNothing,
          reason:
              'IconButton.tooltip sets the SemanticsNode.tooltip field, '
              'not .label — this is the exact "tooltipOnly" shape the audit '
              'measured for all 11 room-header icons before this fix.',
        );
        // The screen-reader-facing field IS there, though — this is not an
        // unlabeledActionable node, matching REQ-THEME-019's own finding that
        // a screen reader already announces these fine.
        final node = tester.getSemantics(find.byType(IconButton));
        expect(node.getSemanticsData().tooltip, 'Refresh messages (Ctrl+R)');
        expect(node.getSemanticsData().label, isEmpty);
      },
    );

    testWidgets(
      'unlabeled shape (outer Tooltip wrapping a plain IconButton) is '
      'NOT findable by that tooltip text either, and carries no tooltip '
      'field on its own actionable node',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Center(
                child: Tooltip(
                  message: 'Attach a file',
                  child: IconButton(
                    icon: const BCIcon(BCIcons.clip),
                    onPressed: () {},
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        expect(
          find.bySemanticsLabel('Attach a file'),
          findsNothing,
          reason:
              'this is chat_input.dart\'s pre-fix shape: the tooltip '
              'and the actionable button end up on different nodes.',
        );
      },
    );
  });

  group('REQ-THEME-036: chat_view.dart — the slimmed header\'s labels '
      'are findable, and the controls that left it are not pretending '
      'to still be there', () {
    testWidgets('find.bySemanticsLabel finds every fixed header control, and '
        'shortcut-carrying ones keep their original tooltip text too', (
      tester,
    ) async {
      _useFullSurface(tester);
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: const BCChatView(roomId: _roomId),
        ),
      );
      await tester.pump(); // let L10n's deferred load resolve
      await tester.pump(const Duration(milliseconds: 500));
      _drainKnownExceptions(tester);

      // Default state (see chat_view.dart: _headerExpanded=true,
      // _isFavourite=false absent a real room, selectionMode/searchMode
      // both false on a fresh ChatController) for the toggle-dependent ones.
      // What the bar holds, measured against chat_view.dart at the current
      // canon head: TWO action buttons — search and room options (plus the
      // leading back button and the room-avatar settings target, which are
      // leading slots, not actions). Voice call moved into the overflow menu
      // with 11b6bb3c ("regroup header actions per proposal"), checked below
      // through the menu. The refresh button is gone
      // from the bar entirely (live sync covers it) and the spaces-jump
      // button left with it (the spaces filter is reached from the room
      // list); every other former header control lives in the overflow menu,
      // checked below through the menu — because a menu row is not a header
      // button, and asking for a header semantics label on something the
      // header no longer has is how this test ended up asserting an
      // inventory rather than the labelling rule it exists for.
      const headerLabels = <String>[
        'Search messages', // searchMode starts false
        'Room options',
      ];
      for (final label in headerLabels) {
        expect(
          find.bySemanticsLabel(label),
          findsOneWidget,
          reason: '"$label" must be reachable by find.bySemanticsLabel now',
        );
      }
      // No list stands beside this chat, so back is there however wide.
      expect(find.bySemanticsLabel('Back to rooms'), findsOneWidget);
      // The two controls that left the bar must not still be findable there.
      expect(
        find.bySemanticsLabel('Spaces'),
        findsNothing,
        reason: 'the spaces-jump button left the header',
      );
      expect(
        find.bySemanticsLabel('Refresh messages'),
        findsNothing,
        reason: 'the refresh button left the header entirely',
      );

      // The ones that moved are still reachable and still labelled — as menu
      // rows, which is where they live now. Opening the menu through the
      // relabelled control's semantics action is also what proves that
      // control still opens its menu, which is what the rest of this file
      // cares about.
      await _openRoomOptionsMenu(tester);
      for (final item in const <String>[
        'Add to favourites',
        'Collapse header (Ctrl+H)', // _headerExpanded starts true
        'Select messages',
        'Voice call', // left the bar with 11b6bb3c, now a menu row
        'Video call',
        'Copy my user ID',
      ]) {
        expect(
          find.text(item),
          findsOneWidget,
          reason: '"$item" lives in the overflow menu now and must be there',
        );
      }
      // Refresh is gone from the menu too — live sync covers it.
      expect(
        find.text('Refresh messages'),
        findsNothing,
        reason: 'the refresh action was removed, not moved into the menu',
      );

      // The shortcut suffix must survive the move into the menu. The menu is
      // already open from the semantics tap above, so these read its rows —
      // tapping the button again would close it, not reopen it.
      expect(
        find.text('Room Settings'),
        findsOneWidget,
        reason:
            'activating the relabelled control by semantics action '
            'must still open its menu, and its rows are what show it '
            'opened',
      );
    });

    testWidgets(
      'toggling collapse/expand and select-messages flips the label too',
      (tester) async {
        _useFullSurface(tester);
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            home: const BCChatView(roomId: _roomId),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        _drainKnownExceptions(tester);

        // Both toggles are menu rows now, so this drives them where they are and
        // checks the row's own title flips.
        await _openRoomOptionsMenu(tester);
        expect(
          find.text('Collapse header (Ctrl+H)'),
          findsOneWidget,
          reason: '_headerExpanded starts true, so the row offers to collapse',
        );
        await tester.tap(find.text('Collapse header (Ctrl+H)'));
        await tester.pumpAndSettle();

        await _openRoomOptionsMenu(tester);
        expect(
          find.text('Expand header (Ctrl+H)'),
          findsOneWidget,
          reason: 'after the toggle the row must offer the other direction',
        );
        expect(find.text('Collapse header (Ctrl+H)'), findsNothing);

        // Selecting from the menu puts the header into selection mode. There is
        // no "Exit selection" label anywhere in this file any more — the way out
        // is Escape — so this asserts the mechanism, which still catches the
        // thing that would matter: a selection mode with no way out of it.
        await tester.tap(find.text('Select messages'));
        await tester.pumpAndSettle();
        expect(
          find.byTooltip('Select all messages'),
          findsOneWidget,
          reason: 'selection mode shows the selection actions',
        );

        // The way out is the Escape key, not a label: no 'Exit selection'
        // semantics label exists anywhere in the tree (the l10n key is unused
        // by the selection toolbar), so a label-based exit check would be
        // checking for something that is not there.
        expect(
          find.bySemanticsLabel('Exit selection'),
          findsNothing,
          reason:
              'selection mode intentionally offers no exit label — the '
              'Escape key is the only mechanism under test',
        );

        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(
          find.byTooltip('Select all messages'),
          findsNothing,
          reason: 'Escape leaves selection mode',
        );
        expect(
          find.byTooltip('Room options'),
          findsOneWidget,
          reason:
              'Escape returns the ordinary room header, not just hides '
              'one selection tooltip',
        );
      },
    );
  });

  group('REQ-THEME-036: chat_list.dart — the refresh button is gone entirely', () {
    testWidgets('the chat list carries no refresh control (live sync covers it)', (
      tester,
    ) async {
      _useFullSurface(tester);
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: const Scaffold(
            body: BCChatList(rooms: <BCRoom>[], isLoggedIn: true),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      // The refresh button (former capture node 202) is removed entirely: live
      // sync covers it, so no replacement row or menu item should exist either.
      expect(
        find.bySemanticsLabel('Refresh'),
        findsNothing,
        reason: 'the refresh button left the chat list entirely',
      );
      expect(
        find.byTooltip('Refresh messages'),
        findsNothing,
        reason: 'no tooltip-only refresh action remains',
      );
    });
  });

  group('REQ-THEME-036: chat_input.dart — every previously-unlabeled composer '
      'control is now findable by a real label', () {
    Widget composer({bool isRecording = false, String text = ''}) =>
        MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: Scaffold(
            body: BCInputBar(
              controller: TextEditingController(text: text),
              focusNode: FocusNode(),
              onSend: () {},
              onPickMedia: () {},
              onEmoji: () {},
              onSticker: () {},
              onVoice: () {},
              isRecording: isRecording,
              onPasteImage: () {},
              onScheduleSend: () {},
              onSelfDestructTimerChanged: (_) {},
            ),
          ),
        );

    testWidgets('all 7 attachment/send-row controls (including the 2 added '
        'since the stale "5" count: Send Later, self-destruct timer) plus '
        'all 6 formatting-row controls are findable by label', (tester) async {
      // An empty field shows the mic, named for what it does; Send and its
      // Send-later tooltip belong to the state with text to send.
      await tester.pumpWidget(composer());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.bySemanticsLabel('Record voice message'), findsOneWidget);
      expect(find.bySemanticsLabel('Send'), findsNothing);
      await tester.pumpWidget(composer(text: 'hello'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      // A1: the six formatting commands are no longer permanent nodes under
      // the input — they are menu items behind one button. The guarantee this
      // test carries is "every composer control is findable by a real label",
      // so the always-visible ones are checked here and the six commands are
      // checked after the menu is opened, in the same test, at their new home.
      // 9c09f7de made the composer one row: Stickers, Paste image, Send later
      // and Self-destruct are no longer buttons of their own. Each is checked
      // at the place it lives now (5b49ef5b put Stickers back as an entry of
      // the "Emoji and stickers" menu). The rule this test carries is
      // unchanged: every composer control is reachable by a real name.
      const expectedLabels = <String>[
        'Emoji and stickers',
        'Attach a file',
        'Send',
        'Formatting',
      ];
      for (final label in expectedLabels) {
        expect(
          find.bySemanticsLabel(label),
          findsOneWidget,
          reason: '"$label" must be reachable by find.bySemanticsLabel now',
        );
      }
      // Send later is the send button's own tooltip when a schedule callback
      // is wired.
      expect(
        tester
            .getSemantics(find.bySemanticsLabel('Send'))
            .getSemanticsData()
            .tooltip,
        'Send later',
      );

      Future<void> openByLabel(String label) async {
        final node = tester.getSemantics(find.bySemanticsLabel(label));
        expect(
          node.getSemanticsData().hasAction(SemanticsAction.tap),
          isTrue,
          reason: '"$label" must be actionable, not just named',
        );
        semanticsOwnerOf(tester).performAction(node.id, SemanticsAction.tap);
        await tester.pumpAndSettle();
      }

      // Stickers: an entry of the Emoji and stickers menu.
      await openByLabel('Emoji and stickers');
      expect(find.text('Stickers'), findsOneWidget);
      expect(find.text('Emojis'), findsOneWidget);
      await tester.tapAt(const Offset(2, 2));
      await tester.pumpAndSettle();

      // Paste image: an item of the field's context menu.
      final g = await tester.startGesture(
        tester.getCenter(find.byType(TextField)),
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryMouseButton,
      );
      await g.up();
      await tester.pumpAndSettle();
      expect(find.text('Paste image from clipboard'), findsOneWidget);
      await tester.tapAt(const Offset(2, 2));
      await tester.pumpAndSettle();

      final menuNode = tester.getSemantics(find.bySemanticsLabel('Formatting'));
      expect(
        menuNode.getSemanticsData().hasAction(SemanticsAction.tap),
        isTrue,
        reason: 'the formatting button must be actionable, not just named',
      );
      semanticsOwnerOf(tester).performAction(menuNode.id, SemanticsAction.tap);
      await tester.pumpAndSettle();

      for (final label in const [
        'Bold',
        'Italic',
        'Strikethrough',
        'Inline code',
        'Quote',
        'Link',
        // Self-destruct is the last entry of this menu.
        'Self-destruct (off)',
      ]) {
        expect(
          find.text(label),
          findsOneWidget,
          reason: '"$label" must remain reachable by name, from the menu',
        );
      }
      await tester.tapAt(const Offset(2, 2));
      await tester.pumpAndSettle();
    });

    // PRODUCT DEFECT, kept red on purpose. 9c09f7de folded the dedicated voice
    // button into the send button: with an empty field and onVoice wired it
    // draws a mic and its onPressed is onVoice, but the wrapping Semantics
    // still says label "Send" and its onTap is null while the field is empty,
    // so a screen reader neither hears "Record voice message" nor gets a tap
    // action that starts recording. The property below (a voice-recording
    // control with a real name and a real action) is what the old
    // Semantics(button, label: 'Record voice message') node guaranteed.
    testWidgets('empty field with voice wired: the mic control is named '
        '"Record voice message" and its tap action starts recording', (
      tester,
    ) async {
      var voice = 0;
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: Scaffold(
            body: BCInputBar(
              controller: TextEditingController(),
              focusNode: FocusNode(),
              onSend: () {},
              onPickMedia: () {},
              onVoice: () => voice++,
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      final node = tester.getSemantics(
        find.bySemanticsLabel('Record voice message'),
      );
      expect(node.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
      semanticsOwnerOf(tester).performAction(node.id, SemanticsAction.tap);
      expect(voice, 1);
    });

    testWidgets(
      'the send button label tracks isRecording, matching its own tooltip',
      (tester) async {
        await tester.pumpWidget(composer(isRecording: true));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        expect(find.bySemanticsLabel('Stop recording'), findsOneWidget);
        expect(find.bySemanticsLabel('Send'), findsNothing);
      },
    );
  });

  group(
    'REQ-THEME-036: whats_new.dart — the dismiss "X" is now findable by label',
    () {
      testWidgets(
        'find.bySemanticsLabel finds it and tapping still pops the sheet',
        (tester) async {
          await tester.pumpWidget(
            MaterialApp(
              localizationsDelegates: L10n.localizationsDelegates,
              supportedLocales: L10n.supportedLocales,
              navigatorObservers: [],
              home: Builder(
                builder: (context) => Scaffold(
                  body: Center(
                    child: ElevatedButton(
                      onPressed: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => const WhatsNewSheet(),
                        ),
                      ),
                      child: const Text('open'),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pump(); // let L10n's deferred load resolve
          await tester.pump(const Duration(milliseconds: 100));
          await tester.tap(find.text('open'));
          await tester.pumpAndSettle();

          final dismiss = find.bySemanticsLabel('Dismiss What\'s New');
          expect(
            dismiss,
            findsOneWidget,
            reason:
                '"Dismiss What\'s New" must be reachable by find.bySemanticsLabel now',
          );

          await tester.tap(dismiss);
          await tester.pumpAndSettle();
          expect(
            find.byType(WhatsNewSheet),
            findsNothing,
            reason: 'the relabeled close button must still pop the sheet',
          );
        },
      );
    },
  );

  group('REQ-THEME-036: login.dart show/hide-password button — already fixed '
      'by an earlier pass (a11y-fix, commit 78e9c4707, 2026-09-04, after '
      'this requirement\'s 2026-08-27 measurement); this adds the real-'
      'semantics coverage that fix never got', () {
    // Faithful reproduction of login.dart's current Stack shape (the
    // password TextField wrapped in hideValueFromSemantics, sibling to a
    // Positioned IconButton whose icon carries a Semantics(label:) — see
    // login.dart ~:1680-1740) — a real BCLogin widget needs SSO deep-link/
    // url_launcher/file_picker plumbing this suite does not set up, the
    // same "state/plumbing this suite can't provide" constraint chat_view
    // _header_keyboard_test.dart already documents for its own 10
    // reproduction-based groups.
    Widget repro({required bool obscure, required VoidCallback onToggle}) {
      return MaterialApp(
        home: Scaffold(
          body: Stack(
            children: [
              TextField(obscureText: obscure),
              Positioned(
                right: 4,
                top: 0,
                bottom: 0,
                child: Center(
                  child: IconButton(
                    tooltip: 'Show/hide password',
                    icon: Semantics(
                      label: 'Show/hide password',
                      child: BCIcon(
                        obscure
                            ? BCIcons.eye
                            : BCIcons.eyeOff,
                      ),
                    ),
                    onPressed: onToggle,
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }

    testWidgets('findable by label and toggles the obscured icon on tap', (
      tester,
    ) async {
      var obscure = true;
      await tester.pumpWidget(repro(obscure: obscure, onToggle: () {}));
      await tester.pump();

      expect(find.bySemanticsLabel('Show/hide password'), findsOneWidget);
      expect(findGlyph(BCIcons.eye), findsOneWidget);

      obscure = false;
      await tester.pumpWidget(repro(obscure: obscure, onToggle: () {}));
      await tester.pump();
      expect(findGlyph(BCIcons.eyeOff), findsOneWidget);
      expect(
        find.bySemanticsLabel('Show/hide password'),
        findsOneWidget,
        reason: 'label must survive the icon swap, not just the initial state',
      );
    });
  });
}
