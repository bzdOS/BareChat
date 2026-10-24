// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
import 'dart:typed_data';

import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/features/encrypted_media.dart';
import 'package:barechat/barechat/ui/widgets/chat_input.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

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
  group('BCInputBar paste (REQ-MEDIA-014/015/033)', () {
    testWidgets('shows a paste button only when onPasteImage is provided', (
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
      expect(find.byIcon(Icons.content_paste), findsNothing);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: BCInputBar(
              controller: controller,
              focusNode: focusNode,
              onSend: () {},
              onPickMedia: () {},
              onPasteImage: () {},
            ),
          ),
        ),
      );
      expect(find.byIcon(Icons.content_paste), findsOneWidget);
    });

    testWidgets('tapping the paste button calls onPasteImage', (tester) async {
      var pasted = 0;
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
              onPasteImage: () => pasted++,
            ),
          ),
        ),
      );

      await tester.tap(find.byIcon(Icons.content_paste));
      expect(pasted, 1);
    });

    testWidgets(
      'Ctrl+V calls onPasteImage while the composer has focus, without '
      'swallowing the keystroke (so plain text paste still works)',
      (tester) async {
        var pasted = 0;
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
                onPasteImage: () => pasted++,
              ),
            ),
          ),
        );

        await tester.tap(find.byType(TextField));
        await tester.pump();
        expect(focusNode.hasFocus, isTrue);

        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.keyV);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.keyV);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pump();

        expect(pasted, 1);
      },
    );

    testWidgets('Send button enables with a pending attachment even when the '
        'text field is empty', (tester) async {
      final controller = TextEditingController();
      final focusNode = FocusNode();
      addTearDown(controller.dispose);
      addTearDown(focusNode.dispose);

      Future<void> pumpWith(bool hasPendingAttachment) => tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: BCInputBar(
              controller: controller,
              focusNode: focusNode,
              onSend: () {},
              onPickMedia: () {},
              hasPendingAttachment: hasPendingAttachment,
            ),
          ),
        ),
      );

      await pumpWith(false);
      expect(
        tester
            .widget<IconButton>(find.widgetWithIcon(IconButton, Icons.send))
            .onPressed,
        isNull,
      );

      await pumpWith(true);
      expect(
        tester
            .widget<IconButton>(find.widgetWithIcon(IconButton, Icons.send))
            .onPressed,
        isNotNull,
      );
    });

    testWidgets('composer hint invites a caption once a single image is staged '
        '(REQ-MEDIA-044) but not for a multi-file batch (REQ-MEDIA-030/042, '
        'which has no per-file caption field)', (tester) async {
      final controller = TextEditingController();
      final focusNode = FocusNode();
      addTearDown(controller.dispose);
      addTearDown(focusNode.dispose);

      Future<void> pumpWith({bool pending = false, bool captionable = false}) =>
          tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: BCInputBar(
                  controller: controller,
                  focusNode: focusNode,
                  onSend: () {},
                  onPickMedia: () {},
                  hasPendingAttachment: pending,
                  captionableAttachment: captionable,
                ),
              ),
            ),
          );

      await pumpWith();
      expect(
        tester.widget<TextField>(find.byType(TextField)).decoration!.hintText,
        'Message...',
      );

      // A staged multi-file batch: Send is enabled (hasPendingAttachment)
      // but there's no single image to caption.
      await pumpWith(pending: true, captionable: false);
      expect(
        tester.widget<TextField>(find.byType(TextField)).decoration!.hintText,
        'Message...',
      );

      // A staged single image: captionable.
      await pumpWith(pending: true, captionable: true);
      expect(
        tester.widget<TextField>(find.byType(TextField)).decoration!.hintText,
        'Add a caption...',
      );
    });
  });

  group('BCInputBar mic control (REQ-CHAT-008: hold-and-release gesture)', () {
    // The real caller (ChatController._toggleRecording) is a plain
    // start/stop toggle: call it once to start, once to stop. The fuller
    // tests below mirror that — each onVoice call flips `isRecording` and
    // rebuilds, the same way BCChatViewState's own setState does — so they
    // exercise the actual press-start/press-end call pair, not just that a
    // callback fired.
    testWidgets(
      'a short tap does nothing — only a genuine hold starts recording',
      (tester) async {
        var calls = 0;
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
                onVoice: () => calls++,
              ),
            ),
          ),
        );

        await tester.tap(find.byIcon(Icons.mic_outlined));
        await tester.pump();
        expect(
          calls,
          0,
          reason:
              'a plain tap must not toggle recording — only hold-and-release does',
        );
      },
    );

    testWidgets(
      'pressing and holding calls onVoice once (start); releasing calls it again (stop)',
      (tester) async {
        var calls = 0;
        var recording = false;
        final controller = TextEditingController();
        final focusNode = FocusNode();
        addTearDown(controller.dispose);
        addTearDown(focusNode.dispose);

        await tester.pumpWidget(
          StatefulBuilder(
            builder: (context, setState) => MaterialApp(
              home: Scaffold(
                body: BCInputBar(
                  controller: controller,
                  focusNode: focusNode,
                  onSend: () {},
                  onPickMedia: () {},
                  isRecording: recording,
                  onVoice: () {
                    calls++;
                    setState(() => recording = !recording);
                  },
                ),
              ),
            ),
          ),
        );

        final gesture = await tester.startGesture(
          tester.getCenter(find.byIcon(Icons.mic_outlined)),
        );
        // Past kLongPressTimeout (500ms) so onLongPressStart actually fires.
        await tester.pump(const Duration(milliseconds: 600));
        expect(
          calls,
          1,
          reason:
              'holding past the threshold should start the recording exactly once',
        );

        await gesture.up();
        await tester.pump();
        expect(
          calls,
          2,
          reason:
              'releasing the hold should stop (and hand off to send) exactly once',
        );
      },
    );

    testWidgets(
      'releasing before the long-press threshold never starts a recording',
      (tester) async {
        var calls = 0;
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
                onVoice: () => calls++,
              ),
            ),
          ),
        );

        final gesture = await tester.startGesture(
          tester.getCenter(find.byIcon(Icons.mic_outlined)),
        );
        await tester.pump(
          const Duration(milliseconds: 100),
        ); // well under the 500ms threshold
        await gesture.up();
        await tester.pump();
        expect(calls, 0);
      },
    );

    testWidgets(
      'the mic icon and its Semantics label reflect the recording state',
      (tester) async {
        final controller = TextEditingController();
        final focusNode = FocusNode();
        addTearDown(controller.dispose);
        addTearDown(focusNode.dispose);

        Future<void> pumpWith(bool recording) => tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: BCInputBar(
                controller: controller,
                focusNode: focusNode,
                onSend: () {},
                onPickMedia: () {},
                onVoice: () {},
                isRecording: recording,
              ),
            ),
          ),
        );

        // Scoped to the Semantics-labeled hold-to-record control itself:
        // the adjacent Send button also swaps to Icons.mic (colored red)
        // while recording, so a bare find.byIcon(Icons.mic) would match
        // both once isRecording is true.
        Finder micIconWithin(String semanticsLabel) => find.descendant(
          of: find.bySemanticsLabel(semanticsLabel),
          matching: find.byWidgetPredicate((w) => w is Icon),
        );

        await pumpWith(false);
        expect(find.bySemanticsLabel('Record voice message'), findsOneWidget);
        expect(
          tester.widget<Icon>(micIconWithin('Record voice message')).icon,
          Icons.mic_outlined,
        );

        await pumpWith(true);
        expect(
          find.bySemanticsLabel('Recording — release to send'),
          findsOneWidget,
        );
        expect(
          tester
              .widget<Icon>(micIconWithin('Recording — release to send'))
              .icon,
          Icons.mic,
        );
      },
    );
  });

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

      await tester.tap(find.byIcon(Icons.close));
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
      expect(find.byIcon(Icons.tune), findsNothing);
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
        expect(find.byIcon(Icons.tune), findsOneWidget);
        await tester.tap(find.byIcon(Icons.tune));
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
        if (body != null) 'body': body,
        if (url != null) 'url': url,
        if (file != null) 'file': file,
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

        expect(find.byIcon(Icons.auto_stories), findsOneWidget);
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
        expect(find.byIcon(Icons.auto_stories), findsNothing);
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
  group('REQ-PLAT-039: touch target sizes', () {
    const minTarget = Size(48, 48);

    /// find.byIcon finds the small glyph itself (deliberately kept small —
    /// that's the whole point of the fix), not the tappable area around it.
    /// The actual tap target is the IconButton ancestor's own render box.
    Finder iconButtonFor(IconData icon) =>
        find.ancestor(of: find.byIcon(icon), matching: find.byType(IconButton));

    // A1: the formatting commands live in a menu whose item type is private to
    // the widget file, so they are found by predicate rather than byType —
    // `find.byType` compares the exact runtime type and would not match.
    Finder formatMenuItem(String label) => find.ancestor(
      of: find.text(label),
      matching: find.byWidgetPredicate((w) => w is PopupMenuItem),
    );

    testWidgets(
      'BCPendingAttachmentBar Edit/Remove buttons meet the 48dp minimum',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: BCPendingAttachmentBar(
                bytes: _tinyPng,
                filename: 'photo.png',
                onCancel: () {},
                onEdit: () {},
              ),
            ),
          ),
        );

        final editSize = tester.getSize(iconButtonFor(Icons.tune));
        final removeSize = tester.getSize(iconButtonFor(Icons.close));
        expect(editSize.width, greaterThanOrEqualTo(minTarget.width));
        expect(editSize.height, greaterThanOrEqualTo(minTarget.height));
        expect(removeSize.width, greaterThanOrEqualTo(minTarget.width));
        expect(removeSize.height, greaterThanOrEqualTo(minTarget.height));
      },
    );

    testWidgets('BCReplyBar cancel button meets the 48dp minimum', (
      tester,
    ) async {
      final textEvent = BCEvent(
        'm1',
        senderId: '@bob:example.org',
        body: 'hey',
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

      final size = tester.getSize(iconButtonFor(Icons.close));
      expect(size.width, greaterThanOrEqualTo(minTarget.width));
      expect(size.height, greaterThanOrEqualTo(minTarget.height));
    });

    // A1: the formatting commands moved from a permanent 48px row under the
    // input into the menu behind the "Aa" button, so this guarantee is now
    // measured on the menu rows rather than on six always-visible IconButtons.
    // The guarantee itself did not change: whatever is tappable has to be at
    // least 48dp on both axes.
    testWidgets(
      'formatting commands (e.g. Bold) meet the 48dp minimum in the menu',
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

        await tester.tap(find.byIcon(Icons.text_fields));
        await tester.pumpAndSettle();

        final bold = formatMenuItem('Bold');
        expect(
          bold,
          findsOneWidget,
          reason:
              'the formatting menu must carry the same commands the row did',
        );
        final size = tester.getSize(bold);
        expect(size.width, greaterThanOrEqualTo(minTarget.width));
        expect(size.height, greaterThanOrEqualTo(minTarget.height));
      },
    );

    // REQ-PLAT-057 + A1: the quick-reaction ROW is gone — reacting is a
    // long-press on a message, where the bubble already offers the same emoji
    // (message_bubble.dart's `_quickReactions`, sized and measured there).
    // What this file keeps guarding is the thing that actually mattered about
    // those controls: nothing tappable in the composer is under 48dp. The
    // formatting commands are the composer controls that remain reachable
    // beyond the input row, so they are measured here instead.
    // covers: REQ-PLAT-057 (moved), REQ-PLAT-039
    testWidgets('the composer keeps no tappable control under 48dp', (
      tester,
    ) async {
      final controller = TextEditingController();
      final focusNode = FocusNode();
      addTearDown(controller.dispose);
      addTearDown(focusNode.dispose);

      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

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

      // The emoji row that used to be measured here is asserted absent, so a
      // future "let's put the reactions back under the input" fails here
      // rather than quietly returning two rows to the composer's height.
      expect(
        find.text('👍'),
        findsNothing,
        reason: 'reactions belong to the message, not to the composer',
      );

      await tester.tap(find.byIcon(Icons.text_fields));
      await tester.pumpAndSettle();
      for (final command in [
        'Bold',
        'Italic',
        'Strikethrough',
        'Inline code',
        'Quote',
        'Link',
      ]) {
        final item = formatMenuItem(command);
        expect(item, findsOneWidget, reason: '$command must stay reachable');
        final size = tester.getSize(item);
        expect(
          size.height,
          greaterThanOrEqualTo(minTarget.height),
          reason: '$command row is only ${size.height}dp tall',
        );
        expect(size.width, greaterThanOrEqualTo(minTarget.width));
      }

      // A dense menu by design: raising the tap target must not introduce an
      // overflow (this is the assertion that would catch a vertical clip in
      // the menu or the surrounding Column).
      expect(tester.takeException(), isNull);
    });
  });

  // REQ-E2EE-010: self-destruct timer picker + sticky "armed" bar. See
  // ChatController.selfDestructTimer/setSelfDestructTimer for how the
  // picked duration actually reaches the outgoing message content — these
  // tests only cover the composer UI's own contract (the callback fires
  // with the right value), not the send path.
  // covers: REQ-E2EE-010
  group('REQ-E2EE-010: self-destruct timer picker', () {
    testWidgets(
      'hidden entirely when onSelfDestructTimerChanged is not provided',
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

        expect(find.byIcon(Icons.timer_outlined), findsNothing);
        expect(find.byIcon(Icons.timer), findsNothing);
      },
    );

    testWidgets(
      'shows the "off" icon when no timer is armed, picking a preset calls back with it',
      (tester) async {
        final controller = TextEditingController();
        final focusNode = FocusNode();
        addTearDown(controller.dispose);
        addTearDown(focusNode.dispose);
        Duration? picked;
        var callCount = 0;

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: BCInputBar(
                controller: controller,
                focusNode: focusNode,
                onSend: () {},
                onPickMedia: () {},
                onSelfDestructTimerChanged: (d) {
                  picked = d;
                  callCount++;
                },
              ),
            ),
          ),
        );

        expect(find.byIcon(Icons.timer_outlined), findsOneWidget);
        expect(find.byIcon(Icons.timer), findsNothing);

        await tester.tap(find.byIcon(Icons.timer_outlined));
        await tester.pumpAndSettle();

        expect(find.text('Off'), findsOneWidget);
        expect(find.text('Disappears after 1 minute'), findsOneWidget);
        await tester.tap(find.text('Disappears after 1 minute'));
        await tester.pumpAndSettle();

        expect(callCount, 1);
        expect(picked, const Duration(minutes: 1));
      },
    );

    testWidgets('picking "Off" calls back with null', (tester) async {
      final controller = TextEditingController();
      final focusNode = FocusNode();
      addTearDown(controller.dispose);
      addTearDown(focusNode.dispose);
      var callCount = 0;
      Duration? lastValue = const Duration(hours: 1); // non-null sentinel

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: BCInputBar(
              controller: controller,
              focusNode: focusNode,
              onSend: () {},
              onPickMedia: () {},
              selfDestructTimer: const Duration(hours: 1),
              onSelfDestructTimerChanged: (d) {
                lastValue = d;
                callCount++;
              },
            ),
          ),
        ),
      );

      // With a timer already armed, the icon switches to the filled variant.
      expect(find.byIcon(Icons.timer), findsOneWidget);
      expect(find.byIcon(Icons.timer_outlined), findsNothing);

      await tester.tap(find.byIcon(Icons.timer));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Off'));
      await tester.pumpAndSettle();

      expect(callCount, 1);
      expect(lastValue, isNull);
    });

    testWidgets(
      'dismissing the sheet without choosing leaves the timer untouched',
      (tester) async {
        final controller = TextEditingController();
        final focusNode = FocusNode();
        addTearDown(controller.dispose);
        addTearDown(focusNode.dispose);
        var callCount = 0;

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: BCInputBar(
                controller: controller,
                focusNode: focusNode,
                onSend: () {},
                onPickMedia: () {},
                onSelfDestructTimerChanged: (_) => callCount++,
              ),
            ),
          ),
        );

        await tester.tap(find.byIcon(Icons.timer_outlined));
        await tester.pumpAndSettle();
        // Tap outside the bottom sheet to dismiss it without picking anything.
        await tester.tapAt(const Offset(10, 10));
        await tester.pumpAndSettle();

        expect(callCount, 0);
      },
    );
  });

  // REQ-ROOM-015: "Arrow key combinations move the cursor in standard
  // expected positions on all platforms." BCInputBar's TextField is wrapped
  // in a `Focus` whose `onKeyEvent` only ever explicitly handles Enter and
  // Ctrl+V (see the Enter-key group above); every other key, including
  // plain arrow keys, must fall through as `KeyEventResult.ignored` so
  // Flutter's own default cursor-movement handling (part of `EditableText`,
  // not app code) still runs. There's no app-specific cursor-movement code
  // to write here — the OS/framework already provides it — but this proves
  // *our* wrapping key handler doesn't accidentally swallow the keystroke
  // before it gets there, which is the one thing in this file that could
  // regress independently of the framework.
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
      await tester.tap(find.byIcon(Icons.close));
      expect(cancelled, isTrue);
    });

    testWidgets("cancel button meets the REQ-PLAT-039 48dp minimum", (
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
          of: find.byIcon(Icons.close),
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
