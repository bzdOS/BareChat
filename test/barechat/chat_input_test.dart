// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/features/encrypted_media.dart';
import 'package:barechat/barechat/ui/widgets/chat_input.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'support/glyph_finder.dart';

// Smallest valid 1x1 transparent PNG, used so Image.memory in
// BCPendingAttachmentBar decodes without erroring in the test harness.
final Uint8List _tinyPng = Uint8List.fromList(<int>[
  0x89,
  0x50,
  0x4E,
  0x47,
  0x0D,
  0x0A,
  0x1A,
  0x0A,
  0x00,
  0x00,
  0x00,
  0x0D,
  0x49,
  0x48,
  0x44,
  0x52,
  0x00,
  0x00,
  0x00,
  0x01,
  0x00,
  0x00,
  0x00,
  0x01,
  0x08,
  0x06,
  0x00,
  0x00,
  0x00,
  0x1F,
  0x15,
  0xC4,
  0x89,
  0x00,
  0x00,
  0x00,
  0x0A,
  0x49,
  0x44,
  0x41,
  0x54,
  0x78,
  0x9C,
  0x63,
  0x00,
  0x01,
  0x00,
  0x00,
  0x05,
  0x00,
  0x01,
  0x0D,
  0x0A,
  0x2D,
  0xB4,
  0x00,
  0x00,
  0x00,
  0x00,
  0x49,
  0x45,
  0x4E,
  0x44,
  0xAE,
  0x42,
  0x60,
  0x82,
]);

void main() {
  // covers: REQ-MEDIA-014
  // covers: REQ-MEDIA-015
  // covers: REQ-MEDIA-033
  // covers: REQ-MEDIA-014
  // covers: REQ-MEDIA-015
  // covers: REQ-MEDIA-033
  // covers: REQ-CHAT-012
  // covers: REQ-PLAT-015
  group('BCInputBar Enter key (REQ-PLAT-015)', () {
    testWidgets('plain Enter (no IME composition) sends, as before', (
      tester,
    ) async {
      var sent = 0;
      final controller = TextEditingController(text: 'hello');
      final focusNode = FocusNode();
      addTearDown(controller.dispose);
      addTearDown(focusNode.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: BCInputBar(
              controller: controller,
              focusNode: focusNode,
              onSend: () => sent++,
              onPickMedia: () {},
            ),
          ),
        ),
      );
      focusNode.requestFocus();
      await tester.pump();

      await tester.sendKeyDownEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.enter);
      await tester.pump();

      expect(sent, 1);
    });

    testWidgets('Enter while an IME composition is active does not send '
        '(confirming the composition, not asking to send)', (tester) async {
      var sent = 0;
      // TextEditingValue.composing marks [2, 6) as the in-progress IME
      // composition region — the state Flutter reports while e.g. a
      // pinyin/hiragana candidate is still being picked.
      final controller = TextEditingController.fromValue(
        const TextEditingValue(
          text: 'nihao',
          composing: TextRange(start: 0, end: 5),
        ),
      );
      final focusNode = FocusNode();
      addTearDown(controller.dispose);
      addTearDown(focusNode.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: BCInputBar(
              controller: controller,
              focusNode: focusNode,
              onSend: () => sent++,
              onPickMedia: () {},
            ),
          ),
        ),
      );
      focusNode.requestFocus();
      await tester.pump();

      await tester.sendKeyDownEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.enter);
      await tester.pump();

      expect(
        sent,
        0,
        reason:
            'Enter should confirm the IME composition, not also send the message',
      );
      // The composing text itself is untouched by this handler — it isn't
      // the composer's job to resolve the composition, just to not
      // interfere with it.
      expect(controller.value.text, 'nihao');
    });

    testWidgets('once composing ends, a later Enter sends normally', (
      tester,
    ) async {
      var sent = 0;
      final controller = TextEditingController.fromValue(
        const TextEditingValue(
          text: 'nihao',
          composing: TextRange(start: 0, end: 5),
        ),
      );
      final focusNode = FocusNode();
      addTearDown(controller.dispose);
      addTearDown(focusNode.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: BCInputBar(
              controller: controller,
              focusNode: focusNode,
              onSend: () => sent++,
              onPickMedia: () {},
            ),
          ),
        ),
      );
      focusNode.requestFocus();
      await tester.pump();

      // Composition confirmed (e.g. by the IME itself, or a later
      // keystroke) — composing is no longer a valid range.
      controller.value = controller.value.copyWith(composing: TextRange.empty);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.enter);
      await tester.pump();

      expect(sent, 1);
    });
  });

  group('BCPendingAttachmentBar', () {
    testWidgets('shows the filename and calls onCancel', (tester) async {
      var cancelled = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: BCPendingAttachmentBar(
              bytes: _tinyPng,
              filename: 'pasted.png',
              onCancel: () => cancelled = true,
            ),
          ),
        ),
      );

      expect(find.text('Pasted image'), findsOneWidget);
      expect(find.text('pasted.png'), findsOneWidget);

      await tester.tap(findGlyph(BCIcons.x));
      expect(cancelled, isTrue);
    });

    testWidgets('has no Edit button when onEdit is not provided', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: BCPendingAttachmentBar(
              bytes: _tinyPng,
              filename: 'pasted.png',
              onCancel: () {},
            ),
          ),
        ),
      );
      expect(findGlyph(BCIcons.sliders), findsNothing);
    });

    // covers: REQ-MEDIA-047
    testWidgets(
      'REQ-MEDIA-047: shows an Edit button that calls onEdit when provided',
      (tester) async {
        var edited = false;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: BCPendingAttachmentBar(
                bytes: _tinyPng,
                filename: 'photo.png',
                onCancel: () {},
                onEdit: () => edited = true,
              ),
            ),
          ),
        );
        expect(findGlyph(BCIcons.sliders), findsOneWidget);
        await tester.tap(findGlyph(BCIcons.sliders));
        expect(edited, isTrue);
      },
    );
  });

  // REQ-CHAT-016/FC #276: "Story responses only refer to timezone/language
  // on responder time without other hint what the original story was" —
  // covers: REQ-CHAT-006
  // before this, BCReplyBar treated a story event like any other message
  // and showed a bare/possibly-empty body. It should now show the story's
  // actual content (thumbnail + caption), the same real-context treatment
  // an image reply already gets. These are fake BCEvent objects, not a live
  // Matrix session — BCReplyBar itself has no BareChatBackend dependency,
  // so this doesn't need any backend/native setup.
  group('BCReplyBar (FC #276: story reply context)', () {
    BCEvent storyEvent({
      String? body,
      String? url,
      Map<String, dynamic>? file,
    }) => BCEvent(
      'story1',
      senderId: '@alice:example.org',
      body: body,
      messageType: 'im.barechat.story',
      eventType: 'm.room.message',
      originServerTs: DateTime.now().millisecondsSinceEpoch,
      content: {
        'msgtype': 'im.barechat.story',
        'body': ?body,
        'url': ?url,
        'file': ?file,
        'info': {'mimetype': 'image/jpeg'},
      },
    );

    testWidgets('shows the story caption instead of a blank/generic preview', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: BCReplyBar(
              event: storyEvent(body: 'Sunset at the beach!'),
              onCancel: () {},
              label: 'Replying to',
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.text('Sunset at the beach!'), findsOneWidget);
      expect(find.text('Unsupported message type'), findsNothing);
      expect(find.textContaining('Replying to'), findsOneWidget);
    });

    testWidgets(
      'falls back to a plain "Story" caption when the event has no body',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: BCReplyBar(
                event: storyEvent(),
                onCancel: () {},
                label: 'Replying to',
              ),
            ),
          ),
        );
        await tester.pump();

        expect(find.text('Story'), findsOneWidget);
      },
    );

    testWidgets(
      'runs the story url through resolveMxc and hands it to a real media widget',
      (tester) async {
        String? resolvedWith;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: BCReplyBar(
                event: storyEvent(
                  body: 'Hiking today',
                  url: 'mxc://example.org/abc123',
                ),
                onCancel: () {},
                label: 'Replying to',
                // Deliberately not a real reachable host/URL: this test's job is
                // to prove the wiring (mxc:// goes through resolveMxc, the result
                // reaches BCMediaImage), not to exercise a real network fetch —
                // an actual Image.network attempt in a widget test would depend
                // on this sandbox's network/proxy reachability, which would make
                // the test flaky for reasons that have nothing to do with the
                // code under test.
                resolveMxc: (mxc) {
                  resolvedWith = mxc;
                  return '';
                },
              ),
            ),
          ),
        );
        await tester.pump();

        expect(resolvedWith, 'mxc://example.org/abc123');
        expect(find.byType(BCMediaImage), findsOneWidget);
      },
    );

    testWidgets(
      'with no url/file and no resolveMxc, shows the story fallback icon (never crashes)',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: BCReplyBar(
                event: storyEvent(body: 'No image here'),
                onCancel: () {},
                label: 'Replying to',
              ),
            ),
          ),
        );
        await tester.pump();

        expect(findGlyph(BCIcons.book), findsOneWidget);
        expect(find.byType(BCMediaImage), findsNothing);
      },
    );

    testWidgets(
      'a plain text reply is unaffected (no story chrome, no regression)',
      (tester) async {
        final textEvent = BCEvent(
          'm1',
          senderId: '@bob:example.org',
          body: 'hey there',
          messageType: 'm.text',
          eventType: 'm.room.message',
          originServerTs: DateTime.now().millisecondsSinceEpoch,
        );
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: BCReplyBar(
                event: textEvent,
                onCancel: () {},
                label: 'Replying to',
              ),
            ),
          ),
        );
        await tester.pump();

        expect(find.text('hey there'), findsOneWidget);
        expect(find.text('Replying to'), findsOneWidget);
        expect(findGlyph(BCIcons.book), findsNothing);
        expect(find.byType(BCMediaImage), findsNothing);
      },
    );
  });

  // REQ-PLAT-039: these IconButtons used to set `constraints: const
  // BoxConstraints()`, which removes Material's default 48dp minimum tap
  // target — combined with their small icon size and tight/zero padding,
  // the effective tap target was well under the 48dp (Material) / 44pt
  // (iOS) accessibility minimum. Assert the real rendered size instead of
  // just checking the constraints value, since a `visualDensity` left in
  // place could silently shrink an explicit constraint back down (this bit
  // the fix for the formatting toolbar below — visualDensity.compact was
  // removed there for exactly this reason).
  // covers: REQ-PLAT-039
  // covers: REQ-ROOM-015
  group('REQ-ROOM-015: arrow-key cursor navigation is not intercepted', () {
    testWidgets(
      'Left/Right arrow keys move the cursor through the real composer widget',
      (tester) async {
        final controller = TextEditingController(text: 'hello world');
        final focusNode = FocusNode();
        addTearDown(controller.dispose);
        addTearDown(focusNode.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: BCInputBar(
                controller: controller,
                focusNode: focusNode,
                onSend: () {},
                onPickMedia: () {},
              ),
            ),
          ),
        );
        focusNode.requestFocus();
        await tester.pump();
        controller.selection = const TextSelection.collapsed(
          offset: 11,
        ); // end of "hello world"
        await tester.pump();

        await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowLeft);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowLeft);
        await tester.pump();
        expect(
          controller.selection.baseOffset,
          10,
          reason:
              'a stray `handled` return for arrow keys would freeze the cursor in place',
        );

        await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowLeft);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowLeft);
        await tester.pump();
        expect(controller.selection.baseOffset, 9);

        await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowRight);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowRight);
        await tester.pump();
        expect(controller.selection.baseOffset, 10);

        // The keystrokes are cursor-only: no side effect like sending or
        // mutating the typed text.
        expect(controller.text, 'hello world');
      },
    );

    testWidgets('Home/End jump the cursor to the start/end of the text', (
      tester,
    ) async {
      final controller = TextEditingController(text: 'hello world');
      final focusNode = FocusNode();
      addTearDown(controller.dispose);
      addTearDown(focusNode.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: BCInputBar(
              controller: controller,
              focusNode: focusNode,
              onSend: () {},
              onPickMedia: () {},
            ),
          ),
        ),
      );
      focusNode.requestFocus();
      await tester.pump();
      controller.selection = const TextSelection.collapsed(
        offset: 5,
      ); // after "hello"
      await tester.pump();

      await tester.sendKeyDownEvent(LogicalKeyboardKey.home);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.home);
      await tester.pump();
      expect(controller.selection.baseOffset, 0);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.end);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.end);
      await tester.pump();
      expect(controller.selection.baseOffset, controller.text.length);
    });
  });

  group('selfDestructDurationLabel', () {
    test('formats seconds/minutes/hours/days with correct pluralization', () {
      expect(selfDestructDurationLabel(const Duration(seconds: 1)), '1 second');
      expect(
        selfDestructDurationLabel(const Duration(seconds: 10)),
        '10 seconds',
      );
      expect(selfDestructDurationLabel(const Duration(minutes: 1)), '1 minute');
      expect(
        selfDestructDurationLabel(const Duration(minutes: 5)),
        '5 minutes',
      );
      expect(selfDestructDurationLabel(const Duration(hours: 1)), '1 hour');
      expect(selfDestructDurationLabel(const Duration(hours: 2)), '2 hours');
      expect(selfDestructDurationLabel(const Duration(days: 1)), '1 day');
    });
  });

  group('BCSelfDestructBar', () {
    testWidgets('shows the armed duration and calls onCancel', (tester) async {
      var cancelled = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: BCSelfDestructBar(
              duration: const Duration(hours: 1),
              onCancel: () => cancelled = true,
            ),
          ),
        ),
      );

      expect(find.textContaining('1 hour'), findsOneWidget);
      await tester.tap(findGlyph(BCIcons.x));
      expect(cancelled, isTrue);
    });

    testWidgets('cancel button meets the REQ-PLAT-039 48dp minimum', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: BCSelfDestructBar(
              duration: const Duration(minutes: 1),
              onCancel: () {},
            ),
          ),
        ),
      );
      final size = tester.getSize(
        find.ancestor(
          of: findGlyph(BCIcons.x),
          matching: find.byType(IconButton),
        ),
      );
      expect(size.width, greaterThanOrEqualTo(48));
      expect(size.height, greaterThanOrEqualTo(48));
    });
  });

  // covers: REQ-CHAT-043
  group('REQ-CHAT-043: composer applies RTL direction while typing', () {
    testWidgets(
      'typing Arabic switches the TextField to RTL, not just the sent message',
      (tester) async {
        final controller = TextEditingController();
        final focusNode = FocusNode();
        addTearDown(controller.dispose);
        addTearDown(focusNode.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: BCInputBar(
                controller: controller,
                focusNode: focusNode,
                onSend: () {},
                onPickMedia: () {},
              ),
            ),
          ),
        );

        TextField fieldOf() => tester.widget<TextField>(find.byType(TextField));
        expect(fieldOf().textDirection, TextDirection.ltr);

        controller.text = 'مرحبا بالعالم'; // "Hello world" in Arabic
        await tester.pump();

        expect(fieldOf().textDirection, TextDirection.rtl);
        expect(fieldOf().textAlign, TextAlign.right);
      },
    );

    testWidgets('plain English/Latin text keeps the composer LTR', (
      tester,
    ) async {
      final controller = TextEditingController();
      final focusNode = FocusNode();
      addTearDown(controller.dispose);
      addTearDown(focusNode.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: BCInputBar(
              controller: controller,
              focusNode: focusNode,
              onSend: () {},
              onPickMedia: () {},
            ),
          ),
        ),
      );

      controller.text = 'hello world';
      await tester.pump();

      final field = tester.widget<TextField>(find.byType(TextField));
      expect(field.textDirection, TextDirection.ltr);
      expect(field.textAlign, TextAlign.left);
    });
  });

  // covers: REQ-CHAT-018
  // covers: REQ-PLAT-004 C1
  group('REQ-CHAT-018: input text survives device rotation', () {
    testWidgets(
      'text typed into the composer persists after a rotation-triggered rebuild',
      (tester) async {
        tester.view.physicalSize = const Size(800, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final controller = TextEditingController();
        final focusNode = FocusNode();
        addTearDown(controller.dispose);
        addTearDown(focusNode.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: BCInputBar(
                controller: controller,
                focusNode: focusNode,
                onSend: () {},
                onPickMedia: () {},
              ),
            ),
          ),
        );

        // Focus the text field and type a partial message.
        await tester.tap(find.byType(TextField));
        await tester.pump();
        await tester.enterText(find.byType(TextField), 'hello world');
        await tester.pump();
        expect(controller.text, 'hello world');

        // Simulate rotation by resizing the view (portrait → landscape).
        tester.view.physicalSize = const Size(1200, 500);
        await tester.pump();

        // The text must survive the rebuild triggered by the size change.
        expect(
          controller.text,
          'hello world',
          reason: 'rotation must not clear the composer text',
        );
        // The TextField must still show the same text.
        expect(find.text('hello world'), findsOneWidget);
      },
    );
  });

  // A1: the composer's last permanent summary strip. It named, in English,
  // the things the row below it already shows as buttons, and it took a row of
  // the feed's height to say so. This asserts it is gone rather than asserting
  // the height, because the height is a symptom that a future row could hide
  // behind: the strip itself is the thing that was wrong.
  testWidgets('the input row carries no summary strip of its own', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: BCInputBar(
            controller: TextEditingController(),
            focusNode: FocusNode(),
            onSend: () {},
            onPickMedia: () {},
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.textContaining('Attach a file'), findsNothing);
    expect(
      find.textContaining('voice message'),
      findsNothing,
      reason:
          'the recording hint belongs to the mic button\'s own tooltip, '
          'not to a line of permanent text under the field',
    );
  });
}
