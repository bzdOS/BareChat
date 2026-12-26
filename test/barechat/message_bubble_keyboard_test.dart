// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-THEME-019 (issue #3120): part of the broader "web app can be fully
// operated using only the keyboard" sweep. Earlier passes fixed the same
// bare-GestureDetector-with-no-keyboard-path bug for theme_settings.dart's
// swatches, image_filter_editor.dart's filter chips, sticker_manager.dart's
// tiles, user_settings.dart's avatar/copy-ID rows, and gif_search_sheet.dart's
// result tiles (see test/barechat/theme_settings_keyboard_test.dart,
// image_filter_chip_keyboard_test.dart, sticker_tile_keyboard_test.dart), and
// flagged message_bubble.dart's entire tap/long-press surface — by far the
// most heavily used surface in the app — as the largest remaining instance of
// the same pattern. This pass fixes 18 of the ~22 real GestureDetector call
// sites in message_bubble.dart the same way (`Semantics(button: true,
// label: ...)` around `Material` + `InkWell`, InkWell being focusable and
// Enter/Space-activatable by default unlike a bare GestureDetector); this
// file drives real `LogicalKeyboardKey.tab`/`.enter`/`.space` events (via
// flutter_test's standard focus-traversal + key-event APIs) against the real,
// unmodified production BCMessageBubble widget tree to prove each fixed spot
// is reachable via Tab and activatable via Enter/Space — it wasn't, with the
// old GestureDetector.
//
// Four spots were deliberately NOT converted this pass; see the code
// comments at each (message_bubble.dart) and REQ-THEME-019 for why: the header/reply-quote
// sender-name "long-press to copy" actions (onLongPress-only — InkWell's
// keyboard activation only ever fires `onTap`), the image's long-press "save
// image" sheet (same reason, plus it wraps another InkWell), and the audio
// player's scrub bar (a continuous-position seek, not a discrete action).
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/image_preview.dart';
import 'package:barechat/barechat/ui/widgets/emoji_picker.dart';
import 'package:barechat/barechat/ui/widgets/message_bubble.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher_platform_interface/link.dart';
import 'package:url_launcher_platform_interface/url_launcher_platform_interface.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart' show ChatKeys;
import 'support/semantics.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'support/finders.g.dart';
import 'support/glyph_finder.dart';
import 'support/fake_media_download.dart';

/// Same fake as message_bubble_test.dart's REQ-CHAT-037 group — real
/// platform channels don't exist in a `flutter test` sandbox.
class _FakeUrlLauncher extends UrlLauncherPlatform {
  final List<String> launchCalls = [];

  @override
  LinkDelegate? get linkDelegate => null;

  @override
  Future<bool> canLaunch(String url) async => true;

  @override
  Future<bool> launchUrl(String url, LaunchOptions options) async {
    launchCalls.add(url);
    return true;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await BareChatBackend().init();
    await initializeDateFormatting();
  });

  BCEvent event(
    String id, {
    String? body,
    String? msgType,
    Map<String, dynamic>? content,
    String senderId = '@alice:example.org',
    String senderName = 'Alice',
  }) => BCEvent(
    id,
    senderId: senderId,
    senderName: senderName,
    body: body,
    messageType: msgType ?? 'm.text',
    eventType: 'm.room.message',
    content: content,
    originServerTs: DateTime.now().millisecondsSinceEpoch,
  );

  BCEvent reactionEvent(String emoji, {String senderId = '@bob:example.org'}) =>
      BCEvent(
        'reaction-$emoji-$senderId',
        senderId: senderId,
        eventType: 'm.reaction',
        content: {
          'm.relates_to': {'key': emoji},
        },
        originServerTs: DateTime.now().millisecondsSinceEpoch,
      );

  Widget bubbleOf(
    BCEvent e, {
    bool outgoing = false,
    List<BCEvent> reactions = const [],
    bool isImage = false,
    String? imageUrl,
    bool autoLoadImage = false,
    VoidCallback? onRetry,
    VoidCallback? onViewProfile,
    VoidCallback? onHoverSelect,
  }) {
    final bubble = BCMessageBubble(
      event: e,
      roomId: '!room:example.org',
      outgoing: outgoing,
      reactions: reactions,
      resolveMxc: (s) => s,
      isImage: isImage,
      imageUrl: imageUrl,
      autoLoadImage: autoLoadImage,
      onReact: (_) {},
      onDelete: () {},
      onRetry: onRetry,
      onViewProfile: onViewProfile,
      onHoverSelect: onHoverSelect,
    );
    return MaterialApp(home: Scaffold(body: bubble));
  }

  bool primaryFocusIsWithin(Finder subtreeRoot) {
    final primaryContext = FocusManager.instance.primaryFocus?.context;
    if (primaryContext == null) return false;
    return find
        .descendant(
          of: subtreeRoot,
          matching: find.byElementPredicate((e) => e == primaryContext),
        )
        .evaluate()
        .isNotEmpty;
  }

  Future<bool> tabUntilFocusedWithin(
    WidgetTester tester,
    Finder subtreeRoot, {
    int maxTabs = 40,
  }) async {
    for (var i = 0; i < maxTabs; i++) {
      if (primaryFocusIsWithin(subtreeRoot)) return true;
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
    }
    return primaryFocusIsWithin(subtreeRoot);
  }

  // covers: REQ-THEME-019
  group('REQ-THEME-019: sender avatar (view profile)', () {
    testWidgets('reachable via Tab and activatable via Enter', (tester) async {
      var called = 0;
      await tester.pumpWidget(
        bubbleOf(event('1', body: 'hi'), onViewProfile: () => called++),
      );
      await tester.pump();

      final avatarArea = find.bySemanticsLabel('Alice — tap to view profile');
      expect(avatarArea, findsOneWidget);

      final reached = await tabUntilFocusedWithin(tester, avatarArea);
      expect(
        reached,
        isTrue,
        reason: 'a GestureDetector-based avatar would never accept focus',
      );

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(called, 1);
    });
  });

  // covers: REQ-THEME-019
  group('REQ-THEME-019: footer timestamp (tap to reveal send time/id)', () {
    testWidgets('reachable via Tab and activatable via Space', (tester) async {
      await tester.pumpWidget(bubbleOf(event('1', body: 'hi')));
      await tester.pump();

      final timestampArea = find.ancestor(
        of: find.byKey(ChatKeys.bcTimestampText),
        matching: find.byType(InkWell),
      );
      expect(timestampArea, findsOneWidget);

      final reached = await tabUntilFocusedWithin(tester, timestampArea);
      expect(reached, isTrue);

      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pump();
      expect(find.byType(SnackBar), findsOneWidget);
    });
  });

  // covers: REQ-THEME-019
  group('REQ-THEME-019: copy message ID / copy permalink actions', () {
    testWidgets('the footer icons are gone (B4) and the actions live in the '
        'long-press sheet', (tester) async {
      // B4 removed the footer's "#" (copy message ID) and "🔗"
      // (copy permalink) icons — the same actions are offered as
      // focusable ListTiles in the long-press sheet instead, so the
      // keyboard path is covered there, not in the timeline footer.
      await tester.binding.setSurfaceSize(const Size(1200, 2400));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(bubbleOf(event('1', body: 'hi')));
      await tester.pump();

      expect(find.bySemanticsLabel('Copy message ID'), findsNothing);
      expect(find.bySemanticsLabel('Copy permalink'), findsNothing);

      final semantics = tester.ensureSemantics();
      final node = tester.getSemantics(find.text('hi'));
      // ignore: deprecated_member_use — same accessor the existing
      // openBubbleMenu helper in this file already uses.
      semanticsOwnerOf(
        tester,
      ).performAction(node.id, SemanticsAction.longPress);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      // Pre-existing overflow in the sheet, not under test.
      tester.takeException();
      semantics.dispose();

      expect(find.text('Copy message ID'), findsOneWidget);
      expect(find.text('Permalink'), findsOneWidget);
    });
  });

  // covers: REQ-THEME-019
  group('REQ-THEME-019: retry-on-error status icon', () {
    testWidgets('reachable via Tab and activatable via Enter', (tester) async {
      var retried = 0;
      final e = event('1', body: 'failed');
      e.status = BCEventStatus.error;
      await tester.pumpWidget(
        bubbleOf(e, outgoing: true, onRetry: () => retried++),
      );
      await tester.pump();

      final retryArea = find.bySemanticsLabel('Not sent — tap to retry');
      expect(retryArea, findsOneWidget);
      expect(await tabUntilFocusedWithin(tester, retryArea), isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(retried, 1);
    });
  });

  // covers: REQ-THEME-019
  group('REQ-THEME-019: "View source" for an unsupported message type', () {
    testWidgets('reachable via Tab and activatable via Enter', (tester) async {
      await tester.pumpWidget(
        bubbleOf(event('1', msgType: 'x.custom.unknown')),
      );
      await tester.pump();

      final viewSourceArea = find.bySemanticsLabel('View source');
      expect(viewSourceArea, findsOneWidget);
      expect(await tabUntilFocusedWithin(tester, viewSourceArea), isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.text('Event source'), findsOneWidget);
    });
  });

  // covers: REQ-THEME-019
  group('REQ-THEME-019: @mention pill (tap to copy)', () {
    testWidgets('reachable via Tab and activatable via Enter', (tester) async {
      await tester.pumpWidget(
        bubbleOf(event('1', body: 'hey @bob check this out')),
      );
      await tester.pump();

      // Found by ancestor (not find.bySemanticsLabel): this pill sits
      // inside a WidgetSpan within a SelectionArea-wrapped RichText
      // (REQ-CHAT-031), which merges its Semantics label into the whole
      // paragraph's node rather than keeping it separately addressable by
      // exact label — the same reason message_bubble_test.dart's own pill
      // test looks the widget up structurally instead of by label.
      final pill = find.ancestor(
        of: find.text('@bob'),
        matching: find.byType(InkWell),
      );
      expect(pill, findsOneWidget);
      expect(
        await tabUntilFocusedWithin(tester, pill),
        isTrue,
        reason: 'a GestureDetector-based pill would never accept focus',
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.text('Copied @bob'), findsOneWidget);
    });
  });

  // covers: REQ-THEME-019
  group('REQ-THEME-019: a bare link in message text', () {
    late _FakeUrlLauncher fakeLauncher;
    setUp(() {
      fakeLauncher = _FakeUrlLauncher();
      UrlLauncherPlatform.instance = fakeLauncher;
    });

    testWidgets('reachable via Tab and activatable via Enter', (tester) async {
      await tester.pumpWidget(
        bubbleOf(event('1', body: 'see https://example.org/x now')),
      );
      await tester.pump();

      // Same WidgetSpan/SelectionArea reasoning as the mention pill above —
      // found by ancestor, not by exact Semantics label.
      final link = find.ancestor(
        of: find.text('https://example.org/x'),
        matching: find.byType(InkWell),
      );
      expect(link, findsOneWidget);
      expect(
        await tabUntilFocusedWithin(tester, link),
        isTrue,
        reason: 'a GestureDetector-based link would never accept focus',
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(fakeLauncher.launchCalls, ['https://example.org/x']);
    });
  });

  // covers: REQ-THEME-019
  group('REQ-THEME-019: per-message reaction chip', () {
    testWidgets(
      'reachable via Tab and activatable via Enter, and reports selected state',
      (tester) async {
        var reacted = '';
        final bubble = BCMessageBubble(
          event: event('1', body: 'hi'),
          roomId: '!room:example.org',
          outgoing: false,
          reactions: [reactionEvent('👍')],
          resolveMxc: (s) => s,
          onReact: (e) => reacted = e,
          onDelete: () {},
        );
        await tester.pumpWidget(MaterialApp(home: Scaffold(body: bubble)));
        await tester.pump();

        final chip = find.byWidgetPredicate(
          (w) => w is Semantics && (w.properties.label ?? '').contains('👍'),
        );
        expect(chip, findsOneWidget);
        // Not the current user's reaction (no logged-in session in this test
        // harness), so this chip isn't reported as selected.
        expect(
          tester.getSemantics(chip).hasSemanticsFlag(SemanticsFlag.isSelected),
          isFalse,
        );

        expect(await tabUntilFocusedWithin(tester, chip), isTrue);
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();
        expect(reacted, '👍');
      },
    );
  });

  // covers: REQ-THEME-019
  group('REQ-THEME-019: "+N more" reaction chip', () {
    testWidgets(
      'reachable via Tab and activatable via Enter, opens the reaction picker',
      (tester) async {
        final reactions = [
          for (final emoji in ['👍', '❤️', '😂', '😮', '😢', '🔥', '🎉'])
            reactionEvent(emoji, senderId: '@user-$emoji:example.org'),
        ];
        final bubble = BCMessageBubble(
          event: event('1', body: 'hi'),
          roomId: '!room:example.org',
          outgoing: false,
          reactions: reactions,
          resolveMxc: (s) => s,
          onReact: (_) {},
          onDelete: () {},
        );
        await tester.pumpWidget(MaterialApp(home: Scaffold(body: bubble)));
        await tester.pump();

        final moreChip = find.bySemanticsLabel('Show all reactions (1 more)');
        expect(moreChip, findsOneWidget);
        expect(await tabUntilFocusedWithin(tester, moreChip), isTrue);
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();
        expect(find.byType(BCEmojiPicker), findsOneWidget);
      },
    );
  });

  // covers: REQ-THEME-019
  group('REQ-THEME-019: sticker name caption', () {
    testWidgets('reachable via Tab and activatable via Enter', (tester) async {
      await tester.pumpWidget(
        bubbleOf(
          event('1', body: 'party-parrot', msgType: 'm.sticker'),
          isImage: true,
          imageUrl: 'mxc://example.org/parrot.png',
        ),
      );
      await tester.pump();
      // No real network in a widget test — consume the resulting
      // NetworkImageLoadException (same pattern sticker_tile_keyboard_test
      // .dart documents), unrelated to what this test verifies.
      tester.takeException();

      final caption = find.bySemanticsLabel('Copy sticker name: party-parrot');
      expect(caption, findsOneWidget);
      expect(await tabUntilFocusedWithin(tester, caption), isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(find.text('Sticker name copied'), findsOneWidget);
    });
  });

  // covers: REQ-THEME-019
  group('REQ-THEME-019: audio filename caption', () {
    testWidgets('reachable via Tab and activatable via Enter', (tester) async {
      await tester.pumpWidget(
        bubbleOf(
          event(
            '1',
            body: 'song.mp3',
            msgType: 'm.audio',
            content: {'url': 'mxc://example.org/song.mp3'},
          ),
        ),
      );
      await tester.pump();
      tester
          .takeException(); // benign, unrelated audio-player init noise, if any

      final caption = find.bySemanticsLabel('Copy audio file name: song.mp3');
      expect(caption, findsOneWidget);
      expect(await tabUntilFocusedWithin(tester, caption), isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(find.text('Audio name copied'), findsOneWidget);
    });
  });

  // covers: REQ-THEME-019
  group('REQ-THEME-019: spoiler reveal', () {
    testWidgets('reachable via Tab; Enter reveals, Enter again re-hides', (
      tester,
    ) async {
      await tester.pumpWidget(
        bubbleOf(event('1', body: 'look: ||secret content|| ok?')),
      );
      await tester.pump();

      // Same WidgetSpan/SelectionArea reasoning as the mention pill/link
      // tests above — found by ancestor, not by exact Semantics label.
      final spoiler = find.ancestor(
        of: find.text('secret content'),
        matching: find.byType(InkWell),
      );
      expect(spoiler, findsOneWidget);
      expect(
        await tabUntilFocusedWithin(tester, spoiler),
        isTrue,
        reason: 'a GestureDetector-based spoiler would never accept focus',
      );

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      final revealedText = tester.widget<Text>(find.text('secret content'));
      expect(revealedText.style!.color, isNot(Colors.transparent));
      expect(revealedText.style!.backgroundColor, isNot(Colors.black));

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      final rehiddenText = tester.widget<Text>(find.text('secret content'));
      expect(rehiddenText.style!.color, Colors.transparent);
      expect(rehiddenText.style!.backgroundColor, Colors.black);
    });
  });

  // covers: REQ-THEME-019
  group('REQ-THEME-019: image thumbnail (view full image)', () {
    Widget routedBubble(BCEvent e) {
      final router = GoRouter(
        routes: [
          GoRoute(
            path: '/',
            builder: (context, state) => Scaffold(
              body: BCMessageBubble(
                event: e,
                roomId: '!room:example.org',
                outgoing: false,
                reactions: const [],
                resolveMxc: (s) => s,
                isImage: true,
                imageUrl: 'https://example.invalid/photo.jpg',
                autoLoadImage: true,
                onReact: (_) {},
                onDelete: () {},
              ),
            ),
          ),
          GoRoute(
            path: '/bc/image',
            builder: (context, state) {
              final extra = state.extra is Map
                  ? state.extra! as Map
                  : const <String, dynamic>{};
              return BCImagePreview(imageUrl: extra['url'] as String?);
            },
          ),
        ],
      );
      return MaterialApp.router(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        routerConfig: router,
      );
    }

    testWidgets('reachable via Tab and activatable via Enter', (tester) async {
      await tester.pumpWidget(routedBubble(event('img1', msgType: 'm.image')));
      await tester.pumpAndSettle();

      // REQ-THEME-037: this is the one Tab stop for what's visually one
      // image (the outer long-press "save image" GestureDetector and the
      // inner tap/double-tap InkWell were deliberately kept as a single
      // focusable control, see REQ-THEME-019's own reasoning) — it now also
      // carries a real label for its long-press action (previously
      // undiscoverable by any label-based finder, the exact class of defect
      // REQ-THEME-037 covers), which merges onto this same node ahead of
      // "View full image" rather than replacing it, so an exact-string match
      // no longer applies to the combined label.
      final imageArea = find.bySemanticsLabel(RegExp('View full image'));
      expect(imageArea, findsOneWidget);
      expect(await tabUntilFocusedWithin(tester, imageArea), isTrue);

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.byType(BCImagePreview), findsOneWidget);
    });
  });

  // covers: REQ-THEME-019
  group('REQ-THEME-019: video thumbnail (open video)', () {
    late _FakeUrlLauncher fakeLauncher;
    setUp(() {
      fakeLauncher = _FakeUrlLauncher();
      UrlLauncherPlatform.instance = fakeLauncher;
    });

    testWidgets('reachable via Tab and activatable via Enter', (tester) async {
      // inAppVideoSupported is false on the Linux/`flutter test` host this
      // suite runs on, so activating this falls back to the pre-existing
      // external-launch path (_openVideo) — verified via the fake launcher,
      // same as the REQ-CHAT-037 link tests elsewhere in this file/suite.
      final media = FakeMediaDownload();
      await tester.pumpWidget(
        bubbleOf(
          event(
            '1',
            msgType: 'm.video',
            // Media with neither a name nor a type is not opened.
            content: {
              'url': 'mxc://example.org/clip.mp4',
              'info': {'mimetype': 'video/mp4'},
            },
          ),
          autoLoadImage: true,
        ),
      );
      await tester.pump();

      final videoArea = find.bySemanticsLabel('Open video');
      expect(videoArea, findsOneWidget);
      expect(await tabUntilFocusedWithin(tester, videoArea), isTrue);

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      for (var i = 0; i < 5; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }
      expect(media.asked, ['mxc://example.org/clip.mp4']);
      expect(fakeLauncher.launchCalls.single, startsWith('file://'));
    });
  });

  // covers: REQ-THEME-019
  group('REQ-THEME-019: hover-select checkbox (desktop/mouse)', () {
    testWidgets(
      'once revealed by a real mouse hover, is reachable via Tab and activatable via Enter',
      (tester) async {
        var calls = 0;
        await tester.pumpWidget(
          bubbleOf(event('1', body: 'hi'), onHoverSelect: () => calls++),
        );
        await tester.pump();
        expect(findGlyph(BCIcons.circle), findsNothing);

        final gesture = await tester.createGesture(
          kind: PointerDeviceKind.mouse,
        );
        addTearDown(gesture.removePointer);
        await gesture.addPointer(location: Offset.zero);
        await tester.pump();
        await gesture.moveTo(tester.getCenter(find.text('hi')));
        await tester.pump();
        expect(findGlyph(BCIcons.circle), findsOneWidget);

        final checkbox = ChatFinders.hoverSelect;
        expect(checkbox, findsOneWidget);
        expect(
          await tabUntilFocusedWithin(tester, checkbox),
          isTrue,
          reason:
              'a GestureDetector-based checkbox would never accept focus, even while shown',
        );

        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();
        expect(calls, 1);
      },
    );
  });

  group(
    'REQ-THEME-019: quick-reaction row + "more reactions" in the long-press menu',
    () {
      Future<void> openBubbleMenu(WidgetTester tester, Finder target) async {
        final semantics = tester.ensureSemantics();
        final node = tester.getSemantics(target);
        semanticsOwnerOf(
          tester,
        ).performAction(node.id, SemanticsAction.longPress);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        tester
            .takeException(); // pre-existing overflow in the sheet, not under test (see message_bubble_test.dart)
        semantics.dispose();
      }

      Future<void> withBigSurface(WidgetTester tester) async {
        await tester.binding.setSurfaceSize(const Size(1200, 2400));
        addTearDown(() => tester.binding.setSurfaceSize(null));
      }

      testWidgets(
        'a quick-reaction emoji is reachable via Tab and activatable via Enter',
        (tester) async {
          await withBigSurface(tester);
          var reacted = '';
          final bubble = BCMessageBubble(
            event: event('1', body: 'hi'),
            roomId: '!room:example.org',
            outgoing: false,
            reactions: const [],
            resolveMxc: (s) => s,
            onReact: (e) => reacted = e,
            onDelete: () {},
          );
          await tester.pumpWidget(MaterialApp(home: Scaffold(body: bubble)));
          await openBubbleMenu(tester, find.text('hi'));

          final thumbsUp = find.bySemanticsLabel('React with 👍');
          expect(thumbsUp, findsOneWidget);
          expect(await tabUntilFocusedWithin(tester, thumbsUp), isTrue);
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          await tester.pumpAndSettle();
          expect(reacted, '👍');
        },
      );

      testWidgets(
        '"More reactions" is reachable via Tab and activatable via Enter, opens the full picker',
        (tester) async {
          await withBigSurface(tester);
          final bubble = BCMessageBubble(
            event: event('1', body: 'hi'),
            roomId: '!room:example.org',
            outgoing: false,
            reactions: const [],
            resolveMxc: (s) => s,
            onReact: (_) {},
            onDelete: () {},
          );
          await tester.pumpWidget(MaterialApp(home: Scaffold(body: bubble)));
          await openBubbleMenu(tester, find.text('hi'));

          final more = find.bySemanticsLabel('More reactions');
          expect(more, findsOneWidget);
          expect(await tabUntilFocusedWithin(tester, more), isTrue);
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          await tester.pumpAndSettle();
          expect(find.byType(BCEmojiPicker), findsOneWidget);
        },
      );
    },
  );
}
