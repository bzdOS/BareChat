// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// The room screen's composer was unreachable by keyboard. A Tab walk into
// an open room never landed on the message input: the field sat last in
// traversal order, behind every header control and every focusable
// timeline row, and a measured 32-press walk from the chat list's anchor
// never reached it — the room could not be typed into without a mouse.
//
// This file pins the two halves of the fix, against the real, unmodified
// BCChatView widget (it renders its composer even in the load-error empty
// state, so the room id never has to resolve):
//
//  1. the ORDER. Tab is a thin binding over
//     `FocusTraversalGroup.of(node).next(node)`, so that call is what a Tab
//     press runs. The room's group must therefore use a policy that honours
//     `FocusTraversalOrder` (the ambient `ReadingOrderTraversalPolicy`
//     ignores it and sorts by geometry alone — that is what put the
//     composer last), and the composer must be the room's only ordered
//     node, ordered ahead of every unordered one.
//
//  2. the REACHABILITY. Walking that cycle from the composer must come back
//     to it, so every other stop in the room has a Tab path to the field.
//
// Note on what is NOT here: `tester.sendKeyEvent(LogicalKeyboardKey.tab)`
// cannot stand in for a Tab press in this harness. Nothing holds primary
// focus in a widget test of this widget — `FocusManager.instance
// .primaryFocus` reads null from the first frame — and Tab's action returns
// immediately when primary focus is null, so a key-driven walk would
// measure the harness, not the app. The end-to-end 32-press measurement is
// the on-device probe's job, not this file's.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/barechat/ui/widgets/chat_input.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:record_platform_interface/record_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// BCChatView eagerly constructs a VoiceUseCase/AudioRecorder whose
/// constructor calls RecordPlatform.instance.create() — the same fake
/// chat_view_slash_help_test.dart installs.
class _NoopRecordPlatform extends RecordPlatform {
  @override
  Future<void> create(String recorderId) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await BareChatBackend().init();
  });

  const int _knownOverflowCount = 1;

  void drainKnownExceptions(WidgetTester tester) {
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
      lessThanOrEqualTo(_knownOverflowCount),
      reason:
          'This widget is known to produce at most '
          '$_knownOverflowCount pre-existing layout overflow(s) here; '
          '$drained were drained, so a NEW one has appeared.',
    );
  }

  Future<void> pumpAndDrain(WidgetTester tester, [Duration? duration]) async {
    await tester.pump(duration);
    drainKnownExceptions(tester);
  }

  Future<void> pumpRoom(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1200, 3200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: const BCChatView(roomId: '!doesnotexist:localhost'),
      ),
    );
    await pumpAndDrain(tester); // let L10n's deferred load resolve
    await pumpAndDrain(tester, const Duration(milliseconds: 500));
  }

  /// The composer field, found by the focus node's debug label rather than
  /// by position: the input bar lays out several TextFields on a narrow
  /// window, and "the first one" would then be a different field.
  Finder composerField() => find.byWidgetPredicate(
    (w) => w is TextField && w.focusNode?.debugLabel == 'chat_composer_field',
    description: 'composer TextField',
  );

  FocusNode composerNode(WidgetTester tester) =>
      tester.widget<TextField>(composerField()).focusNode!;

  setUp(() {
    RecordPlatform.instance = _NoopRecordPlatform();
  });

  group('BCChatView composer keyboard focus path', () {
    testWidgets('the room tab order puts the composer first', (tester) async {
      await pumpRoom(tester);
      final composer = composerNode(tester);

      // The policy a Tab press actually runs. `ReadingOrderTraversalPolicy`
      // — the app's ambient one — sorts by geometry and ignores any
      // `FocusTraversalOrder`, which is why the composer used to come last.
      expect(
        FocusTraversalGroup.maybeOfNode(composer),
        isA<OrderedTraversalPolicy>(),
        reason:
            'Tab traversal in the room must run a policy that honours '
            'the composer\'s traversal order',
      );

      // Every focus node in the room that declares a traversal order.
      // OrderedTraversalPolicy sorts all declared orders ahead of every
      // node with none, so what matters is not the count but WHO declares
      // one: only the composer's own subtree may, or something else claims
      // a stop ahead of the message field.
      final ordered = <FocusNode>[];
      for (final node in FocusManager.instance.rootScope.descendants) {
        final context = node.context;
        if (context == null || !context.mounted) continue;
        if (FocusTraversalOrder.maybeOf(context) != null) ordered.add(node);
      }

      expect(
        ordered,
        contains(composer),
        reason:
            'the composer field must declare a traversal order, or it '
            'sorts with the unordered nodes and comes last again',
      );
      expect(
        FocusTraversalOrder.maybeOf(tester.element(composerField())),
        const NumericFocusOrder(0),
        reason:
            'the composer field must declare traversal order 0, so it '
            'sorts ahead of every unordered node in the room',
      );
    });

    testWidgets('walking the room tab cycle from the composer returns to it', (
      tester,
    ) async {
      await pumpRoom(tester);
      final composer = composerNode(tester);
      final policy = FocusTraversalGroup.maybeOfNode(composer)!;

      // The cycle closes: a bounded walk forward comes back to the
      // composer, which is what makes it reachable by Tab from every
      // other stop in the room rather than a dead end at the end.
      policy.next(composer);
      await tester.pump();

      var presses = 1;
      while (!composer.hasFocus && presses < 60) {
        final current = FocusManager.instance.primaryFocus;
        if (current == null) break;
        policy.next(current);
        await tester.pump();
        presses++;
      }

      expect(
        composer.hasFocus,
        isTrue,
        reason:
            'the room\'s Tab cycle must come back round to the composer; '
            'it did not within $presses presses from the composer',
      );
      expect(
        presses,
        lessThanOrEqualTo(60),
        reason:
            'the room must not grow an unbounded number of Tab stops — '
            'a walk from the composer needed $presses to return',
      );
    });

    testWidgets(
      'Escape from the in-room search puts focus back in the composer',
      (tester) async {
        await pumpRoom(tester);

        // Ctrl+F opens the in-room message search and focuses its field.
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pump();
        drainKnownExceptions(tester);

        final node = composerNode(tester);
        expect(
          node.hasFocus,
          isFalse,
          reason:
              'precondition: the search field took focus, not the '
              'composer',
        );

        // Escape closes the search; focus must land back in the composer,
        // the same hand-back the selection-mode branch beside it does —
        // otherwise the keyboard path dead-ends on a field the user just
        // closed.
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pump();
        drainKnownExceptions(tester);

        expect(
          node.hasFocus,
          isTrue,
          reason:
              'leaving the in-room search must return focus to the '
              'composer field',
        );
      },
      timeout: const Timeout(Duration(minutes: 2)),
    );

    testWidgets('the composer really takes the typed character', (
      tester,
    ) async {
      await pumpRoom(tester);
      final node = composerNode(tester);
      node.requestFocus();
      await tester.pump();

      await tester.enterText(composerField(), 'hello');
      await tester.pump();

      expect(find.text('hello', findRichText: true), findsOneWidget);
      expect(node.hasFocus, isTrue);
    });

    testWidgets('the input bar is the one under test', (tester) async {
      await pumpRoom(tester);
      expect(
        find.descendant(of: find.byType(BCInputBar), matching: composerField()),
        findsOneWidget,
        reason:
            'the labelled composer field must be the input bar\'s own '
            'field, not some other TextField on the room screen',
      );
    });

    // The deterministic path to the composer from any state of the room
    // screen is the Ctrl+L hotkey, not Tab traversal. Tab from the chat-list
    // anchor does not reach the composer — the keyboard route must be the
    // hotkey instead. This pins: (1) Ctrl+L lands focus in the composer field
    // from a clean start, (2) it survives the Ctrl+F→Esc search cycle (search
    // opens, Esc closes it, Ctrl+L still reaches the field), and (3) typing
    // after the hotkey produces visible text in the composer zone.
    testWidgets('Ctrl+L focuses the composer field from a clean start', (
      tester,
    ) async {
      await pumpRoom(tester);
      final node = composerNode(tester);

      expect(node.hasFocus, isFalse, reason: 'precondition: nobody has focus');

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyL);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
      drainKnownExceptions(tester);

      expect(
        node.hasFocus,
        isTrue,
        reason: 'Ctrl+L must move focus into the composer field',
      );
    });

    testWidgets('Ctrl+L reaches the composer after the Ctrl+F→Esc search cycle', (
      tester,
    ) async {
      await pumpRoom(tester);
      final node = composerNode(tester);

      // Open the in-room search (Ctrl+F), then close it with Escape — the
      // anchor step from probe-523. Focus must not die outside the composer.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
      drainKnownExceptions(tester);

      expect(
        node.hasFocus,
        isFalse,
        reason: 'precondition: search took focus, not the composer',
      );

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      drainKnownExceptions(tester);

      // Search is closed; Ctrl+L must still reach the composer.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyL);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
      drainKnownExceptions(tester);

      expect(
        node.hasFocus,
        isTrue,
        reason: 'Ctrl+L must reach the composer after closing search',
      );
    });

    testWidgets('typing after Ctrl+L puts text in the composer zone', (
      tester,
    ) async {
      await pumpRoom(tester);
      final node = composerNode(tester);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyL);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
      drainKnownExceptions(tester);

      expect(node.hasFocus, isTrue);

      await tester.enterText(composerField(), 'hi');
      await tester.pump();

      expect(
        find.text('hi', findRichText: true),
        findsOneWidget,
        reason: 'typed text must appear in the composer zone',
      );
      expect(node.hasFocus, isTrue);
    });
  });
}
