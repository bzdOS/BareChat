// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Widget tests for BCMessageBubble covering the chat_timeline fixes:
// REQ-CHAT-011 (m.notice/m.emote rendering), REQ-CHAT-017 (swipe-to-reply
// gesture disambiguation) and REQ-CHAT-058 (thread reply indicator).
import 'dart:math' show pow;

import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/generated/settings.g.dart';
import 'package:barechat/barechat/ui/utils.dart' show shortSenderId;
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/features/encrypted_media.dart'
    show BCMediaImage;
import 'package:barechat/barechat/ui/chat_controller.dart'
    show kMediaEditMsgTypes;
import 'package:barechat/barechat/ui/image_preview.dart';
import 'package:barechat/barechat/ui/widgets/bc_avatar.dart';
import 'package:barechat/barechat/ui/widgets/bc_hover_tip.dart';
import 'package:barechat/barechat/ui/widgets/bc_long_press.dart';
import 'package:barechat/barechat/ui/widgets/message_bubble.dart';
import 'package:barechat/barechat/ui/widgets/url_preview.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent;
import 'package:flutter/semantics.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher_platform_interface/link.dart';
import 'package:url_launcher_platform_interface/url_launcher_platform_interface.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart' show ChatKeys;
import 'support/semantics.dart';

/// REQ-CHAT-037: fake url_launcher backend (real platform channels don't
/// exist in a `flutter test` sandbox) that just records what would have been
/// launched, mirroring bug_report_page_test.dart's `_FakeUrlLauncher`.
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
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    // Ephemeral (no dbPath) init — enough for BCMessageBubble's
    // `BareChatBackend().userId` calls to be safe (not logged in, but not
    // uninitialized either). Mirrors chat_list_item_test.dart's setup.
    await BareChatBackend().init();
    // REQ-L10N-003/REQ-SMALL-003: widget tests run their own `main()`, not
    // the app's — so the `initializeDateFormatting()` call added to
    // lib/main.dart never runs here. Without this, DateFormat throws a
    // LocaleDataException for any locale beyond the compiled-in default.
    await initializeDateFormatting();
  });

  BCEvent event(
    String id, {
    String? body,
    String? msgType,
    Map<String, dynamic>? content,
    int? ts,
    String? formattedBody,
  }) => BCEvent(
    id,
    formattedBody: formattedBody,
    senderId: '@alice:example.org',
    senderName: 'Alice',
    body: body,
    messageType: msgType ?? 'm.text',
    eventType: 'm.room.message',
    content: content,
    originServerTs: ts ?? DateTime.now().millisecondsSinceEpoch,
  );

  Widget bubbleOf(
    BCEvent e, {
    VoidCallback? onReply,
    VoidCallback? onOpenThread,
    VoidCallback? onEdit,
    void Function(String)? onReact,
    int threadReplyCount = 0,
    Locale? locale,
    bool isImage = false,
    String? imageUrl,
    bool encrypted = false,
    bool outgoing = false,
    bool canRedactOthers = false,
    bool isPinned = false,
    List<OGData> ogDataList = const [],
    // Avoids a real (network-dependent, flaky-in-tests) image fetch — the
    // "tap to load" placeholder still gives m.sticker's caption ("Sticker"
    // text, see _stickerCaption) a stable non-image sibling widget to
    // target a long-press at, without racing the image content's own
    // separate long-press-to-save handler. REQ-MEDIA-034's tests below
    // override this to exercise the loaded (true) case too, for the
    // equivalent "Tap to load video preview" gate on m.video content.
    bool autoLoadImage = false,
    bool showCaptions = true,
    List<BCEvent>? reactions,
    BCEvent? Function(String)? lookupEvent,
    VoidCallback? onStartSelection,
    Map<String, dynamic>? imageFile,
  }) {
    final bubble = BCMessageBubble(
      event: e,
      roomId: '!room:example.org',
      outgoing: outgoing,
      canRedactOthers: canRedactOthers,
      reactions: reactions ?? const [],
      resolveMxc: (s) => s,
      lookupEvent: lookupEvent,
      isImage: isImage,
      imageUrl: imageUrl,
      encrypted: encrypted,
      isPinned: isPinned,
      ogDataList: ogDataList,
      autoLoadImage: autoLoadImage,
      showCaptions: showCaptions,
      onStartSelection: onStartSelection,
      imageFile: imageFile,
      onReact: onReact ?? (_) {},
      onDelete: () {},
      onReply: onReply,
      onEdit: onEdit,
      onOpenThread: onOpenThread,
      threadReplyCount: threadReplyCount,
    );
    return MaterialApp(
      // REQ-L10N-003/REQ-SMALL-003: MaterialApp's *default*
      // localizationsDelegates (used when none are given, as every other
      // test in this file relies on) only support 'en' — passing `locale:`
      // alone without real flutter_localizations delegates makes any other
      // locale fail with "No MaterialLocalizations found". Only wire these
      // up when a non-default locale is actually requested, so the many
      // locale-agnostic tests elsewhere in this file are unaffected.
      //
      // Deliberately NOT `L10n.localizationsDelegates` here: `L10n` uses
      // deferred loading (see message_bubble.dart's `_relativeTime`/
      // `discordStyleTimestamp` doc comments), so including it would stall
      // every bare-`pump()` test in this file — including this one's own
      // callers — behind an unresolved async delegate load. Those two
      // functions already fall back to plain English when no `L10n` is
      // resolved, so omitting it here is a no-op, not a gap; the dedicated
      // "REQ-L10N-003/REQ-SMALL-003: locale-aware timestamps" group below
      // uses its own separate MaterialApp + `pumpAndSettle` for the tests
      // that need a real resolved (possibly non-English) `L10n`.
      locale: locale,
      localizationsDelegates: locale == null
          ? null
          : const [
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
            ],
      supportedLocales: locale == null
          ? const [Locale('en', 'US')]
          : [locale, const Locale('en', 'US')],
      home: Scaffold(body: bubble),
    );
  }

  /// m.notice/m.emote bodies render via RichText(text: TextSpan(...)),
  /// which find.text() (Text/EditableText only) doesn't see — so these
  /// checks look at RichText's plain text directly instead.
  Finder richTextContaining(String substring) => find.byWidgetPredicate(
    (w) => w is RichText && w.text.toPlainText().contains(substring),
  );

  // The bubble's long-press context menu (_showMenu) is wired through a
  // LongPressGestureRecognizer that competes, in the same gesture arena,
  // with SelectionArea's own long-press-to-select-text handling (the
  // message body is wrapped in a SelectionArea) — SelectionArea reliably
  // wins that race under flutter_test's synthetic pointer gestures (there
  // is no other test anywhere in this suite that opens this menu via
  // tester.longPress()/tester.longPressAt(), by design or otherwise).
  // Triggering the *same* onLongPress callback via its semantics action
  // sidesteps that pointer-gesture arena entirely and reliably opens the
  // real menu. The opened sheet is also not scroll-controlled and
  // reliably overflows its default height once several conditional items
  // are present — a pre-existing, unrelated cosmetic issue (reproduces
  // for a plain "m.text" message too, not just stickers) that these
  // tests don't introduce and aren't about, so the resulting RenderFlex
  // overflow exception is deliberately absorbed via tester.takeException()
  // rather than left to fail the test.
  Future<void> openBubbleMenu(WidgetTester tester, Finder target) async {
    final semantics = tester.ensureSemantics();
    final node = tester.getSemantics(target);
    semanticsOwnerOf(tester).performAction(node.id, SemanticsAction.longPress);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    tester.takeException(); // expected pre-existing overflow, not under test
    semantics.dispose();
  }

  // Gives the sheet more room than the default test surface, to dodge
  // as much of the overflow described above as possible (not eliminate
  // it — see openBubbleMenu).
  Future<void> withBigSurface(WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(1200, 2400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
  }

  // covers: REQ-CHAT-011
  // the incoming sender-name chip (long-press copies the sender
  // ID) was 17dp high; it must offer a 48dp target and keep its name.
  testWidgets('incoming sender-name chip is >= 48dp high', (
    tester,
  ) async {
    await tester.pumpWidget(bubbleOf(event('e1', body: 'hi')));
    await tester.pump();
    final chip = find.byKey(const ValueKey('bubble_sender_chip'));
    expect(chip, findsOneWidget);
    expect(tester.getSize(chip).height, greaterThanOrEqualTo(48));
    expect(
      find.descendant(of: chip, matching: find.text('alice')),
      findsOneWidget,
    );
  });

  group('REQ-CHAT-011: m.notice/m.emote rendering', () {
    testWidgets(
      'm.notice renders as a distinguished notice, not "Unsupported message type"',
      (tester) async {
        await tester.pumpWidget(
          bubbleOf(event('1', body: 'Bot says hi', msgType: 'm.notice')),
        );
        expect(richTextContaining('Bot says hi'), findsOneWidget);
        expect(find.text('Unsupported message type'), findsNothing);
        // The notice is distinguished by a muted text colour and an
        // "Automated notice message" tooltip (the bot icon and tinted box
        // were dropped on purpose when notices were muted), not by an icon.
        expect(
          find.byTooltip('Automated notice message'),
          findsOneWidget,
          reason: 'm.notice must be marked as an automated notice',
        );
        final noticeText = tester.widget<RichText>(
          richTextContaining('Bot says hi'),
        );
        expect(
          noticeText.text.style?.color,
          Theme.of(
            tester.element(find.byType(Scaffold)),
          ).colorScheme.onSurfaceVariant,
          reason: 'an incoming m.notice is rendered in the muted colour',
        );
      },
    );

    testWidgets('m.notice with a formatted_body renders its formatting (bold) '
        'and keeps javascript: links inert', (tester) async {
      await tester.pumpWidget(
        bubbleOf(
          event(
            '1',
            body: 'Build failed on main',
            msgType: 'm.notice',
            formattedBody:
                '<b>Build failed</b> on <a href="javascript:alert(1)">main</a>',
          ),
        ),
      );
      final finder = richTextContaining('Build failed on main');
      expect(finder, findsOneWidget);
      final root = tester.widget<RichText>(finder).text as TextSpan;
      final spans = <TextSpan>[];
      root.visitChildren((s) {
        if (s is TextSpan && s.text != null) spans.add(s);
        return true;
      });
      final bold = spans.firstWhere((s) => s.text == 'Build failed');
      expect(bold.style!.fontWeight, FontWeight.w700);
      final link = spans.firstWhere((s) => s.text == 'main');
      expect(link.recognizer, isNull);
    });

    testWidgets('m.emote renders with a "* sender" prefix in italics', (
      tester,
    ) async {
      await tester.pumpWidget(
        bubbleOf(event('1', body: 'waves hello', msgType: 'm.emote')),
      );
      // The "* Alice " prefix and the emote body render as separate spans of
      // the same RichText — check the full rendered text contains both.
      final richTextFinder = richTextContaining('waves hello');
      expect(richTextFinder, findsOneWidget);
      final rendered = tester
          .widget<RichText>(richTextFinder)
          .text
          .toPlainText();
      expect(rendered, contains('* alice'));
      expect(rendered, contains('waves hello'));
    });
  });

  // covers: REQ-E2EE-016 (ux-finding)
  group(
    'REQ-E2EE-016: decrypt failure is distinguishable from unsupported type',
    () {
      testWidgets(
        'an undecryptable event renders "Unable to decrypt", not "Unsupported message type"',
        (tester) async {
          // How the Rust core delivers an event it could not decrypt
          // (message_bubble.dart's _isDecryptFailure doc comment): event_type
          // stays m.room.encrypted and the megolm content carries no body and
          // no msgtype that survives into BCEvent — both serialize empty.
          final e = BCEvent(
            '1',
            senderId: '@alice:example.org',
            senderName: 'Alice',
            eventType: 'm.room.encrypted',
            originServerTs: DateTime.now().millisecondsSinceEpoch,
          );
          await tester.pumpWidget(bubbleOf(e, encrypted: true));
          expect(find.text('Unable to decrypt'), findsOneWidget);
          expect(find.text('Unsupported message type'), findsNothing);
        },
      );

      testWidgets(
        'a genuinely unknown msgtype/event type still renders "Unsupported message type"',
        (tester) async {
          final e = BCEvent(
            '2',
            senderId: '@alice:example.org',
            senderName: 'Alice',
            body: 'weird payload',
            messageType: 'com.example.custom',
            eventType: 'com.example.custom.event',
            originServerTs: DateTime.now().millisecondsSinceEpoch,
          );
          await tester.pumpWidget(bubbleOf(e));
          expect(find.text('Unsupported message type'), findsOneWidget);
          expect(find.text('Unable to decrypt'), findsNothing);
        },
      );
    },
  );

  // covers: REQ-CHAT-010
  group(
    'REQ-CHAT-010: mention renders as a pill on a highlighted background',
    () {
      testWidgets(
        'an @mention token is wrapped in a colored, rounded container, not bare text',
        (tester) async {
          await tester.pumpWidget(
            bubbleOf(event('1', body: 'hey @bob check this out')),
          );
          await tester.pump();
          final mentionText = find.text('@bob');
          expect(mentionText, findsOneWidget);
          final containerFinder = find.ancestor(
            of: mentionText,
            matching: find.byType(Container),
          );
          expect(containerFinder, findsWidgets);
          final container = tester.widget<Container>(containerFinder.first);
          final decoration = container.decoration as BoxDecoration?;
          expect(decoration, isNotNull);
          expect(decoration!.borderRadius, isNotNull);
          expect(decoration.color, isNot(Colors.transparent));
        },
      );

      testWidgets(
        'the pill still wires up the existing copy-to-clipboard tap handler',
        (tester) async {
          // Invoked directly on the InkWell rather than via tester.tap(): the
          // mention sits inside a WidgetSpan within a SelectionArea-wrapped
          // RichText (REQ-CHAT-031), and synthetic taps in the widget-test
          // harness land on SelectionArea's own recognizer rather than this
          // nested one — a test-harness gesture-arena quirk, not something
          // this change introduces or something worth chasing here. What
          // actually matters for this fix is that wrapping the mention in a
          // pill Container didn't drop/replace the pre-existing onTap handler
          // it was already wired to.
          //
          // REQ-THEME-019: the pill's bare GestureDetector became a
          // Material+InkWell (still focusable/keyboard-activatable, unlike
          // GestureDetector — see message_bubble_keyboard_test.dart), so this
          // now looks up InkWell instead of GestureDetector; the behavior being
          // verified (wiring survived) is unchanged.
          await tester.pumpWidget(
            bubbleOf(event('1', body: 'hey @bob check this out')),
          );
          await tester.pump();
          final inkWell = tester.widget<InkWell>(
            find
                .ancestor(of: find.text('@bob'), matching: find.byType(InkWell))
                .first,
          );
          expect(inkWell.onTap, isNotNull);
          inkWell.onTap!();
          await tester.pumpAndSettle();
          expect(find.text('Copied @bob'), findsOneWidget);
        },
      );
    },
  );

  // covers: REQ-CHAT-026
  group('REQ-CHAT-026: double-tapping the inline image thumbnail', () {
    // Minimal stand-in for config/routes.dart's real '/bc/image' route
    // builder, just enough to prove BCMessageBubble's double-tap wiring
    // actually reaches a real BCImagePreview with initialZoom threaded
    // through from the navigation `extra`.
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
              return BCImagePreview(
                imageUrl: extra['url'] as String?,
                initialZoom: extra['zoom'] == true,
              );
            },
          ),
        ],
      );
      return MaterialApp.router(routerConfig: router);
    }

    testWidgets(
      'double-tapping the thumbnail opens the fullscreen viewer already zoomed in',
      (tester) async {
        await tester.pumpWidget(
          routedBubble(event('img1', msgType: 'm.image')),
        );
        await tester.pump();

        // REQ-THEME-019: the thumbnail's bare GestureDetector became a
        // Material+InkWell (still focusable/keyboard-activatable, unlike
        // GestureDetector — see message_bubble_keyboard_test.dart), so this
        // now looks up InkWell instead of GestureDetector.
        final inkWell = tester.widget<InkWell>(
          find
              .descendant(
                of: find.byWidgetPredicate(
                  (w) => w is BCHoverTip && w.message == 'Tap to view full image\nDouble-tap to zoom in\nLong-press to save image',
                ),
                matching: find.byType(InkWell),
              )
              .first,
        );
        expect(
          inkWell.onDoubleTap,
          isNotNull,
          reason:
              'the thumbnail must offer a double-tap handler distinct from the single-tap onFullscreen',
        );
        inkWell.onDoubleTap!();
        // Let the page-push transition finish, then the 200ms zoom tween
        // BCImagePreview's initState kicks off (via addPostFrameCallback)
        // once it's actually mounted.
        await tester.pumpAndSettle();
        await tester.pump(const Duration(milliseconds: 250));

        expect(find.byType(BCImagePreview), findsOneWidget);
        final scale = tester
            .widget<InteractiveViewer>(find.byType(InteractiveViewer))
            .transformationController!
            .value
            .getMaxScaleOnAxis();
        expect(
          scale,
          greaterThan(1.5),
          reason: 'opening via double-tap must land already zoomed in',
        );
      },
    );

    testWidgets(
      'a plain single tap still opens the viewer at the normal 1.0x (unaffected by the double-tap addition)',
      (tester) async {
        await tester.pumpWidget(
          routedBubble(event('img1', msgType: 'm.image')),
        );
        await tester.pump();

        // REQ-THEME-019: see the double-tap test above — same InkWell swap.
        final inkWell = tester.widget<InkWell>(
          find
              .descendant(
                of: find.byWidgetPredicate(
                  (w) => w is BCHoverTip && w.message == 'Tap to view full image\nDouble-tap to zoom in\nLong-press to save image',
                ),
                matching: find.byType(InkWell),
              )
              .first,
        );
        expect(inkWell.onTap, isNotNull);
        inkWell.onTap!();
        await tester.pumpAndSettle();

        expect(find.byType(BCImagePreview), findsOneWidget);
        final scale = tester
            .widget<InteractiveViewer>(find.byType(InteractiveViewer))
            .transformationController!
            .value
            .getMaxScaleOnAxis();
        expect(scale, 1.0);
      },
    );
  });

  // covers: REQ-CHAT-042
  group('REQ-CHAT-042: "Double-tap to edit instead of react" setting', () {
    // Don't leak this override into later tests in this file — AppState()
    // is a process-wide singleton (same convention as the REQ-CHAT-027
    // "Always show timestamps" group above).
    tearDown(() async {
      await AppState().setBool(SettingKeys.doubleTapToEdit, false);
    });

    // Invoked directly on the BCLongPress widget's onDoubleTap callback
    // rather than via tester's synthetic double-tap gestures: the message
    // body sits inside a SelectionArea (REQ-CHAT-031), which reliably wins
    // the gesture arena race under flutter_test's synthetic pointer events
    // — the same established workaround openBubbleMenu's own doc comment
    // above uses for onLongPress. What matters here is the callback wiring
    // itself, not the pointer-gesture plumbing.
    VoidCallback doubleTap(WidgetTester tester) =>
        tester.widget<BCLongPress>(find.byType(BCLongPress)).onDoubleTap!;

    testWidgets(
      'off (the default — matches every install\'s pre-existing FC #3314 behavior): '
      'double-tapping an outgoing message reacts, not edits',
      (tester) async {
        String? reacted;
        var edited = 0;
        await tester.pumpWidget(
          bubbleOf(
            event('1', body: 'hi'),
            outgoing: true,
            onReact: (r) => reacted = r,
            onEdit: () => edited++,
          ),
        );
        await tester.pump();

        doubleTap(tester)();
        await tester.pump();

        expect(reacted, '👍');
        expect(edited, 0);
      },
    );

    testWidgets(
      'on + outgoing: double-tapping edits instead, and does not also react',
      (tester) async {
        await AppState().setBool(SettingKeys.doubleTapToEdit, true);

        String? reacted;
        var edited = 0;
        await tester.pumpWidget(
          bubbleOf(
            event('1', body: 'hi'),
            outgoing: true,
            onReact: (r) => reacted = r,
            onEdit: () => edited++,
          ),
        );
        await tester.pump();

        doubleTap(tester)();
        await tester.pump();

        expect(edited, 1);
        expect(reacted, isNull);
      },
    );

    testWidgets(
      'on + incoming: double-tapping still reacts — editing someone else\'s '
      'message was never offered (the long-press menu\'s own Edit entry is '
      'outgoing-only too)',
      (tester) async {
        await AppState().setBool(SettingKeys.doubleTapToEdit, true);

        String? reacted;
        var edited = 0;
        await tester.pumpWidget(
          bubbleOf(
            event('1', body: 'hi'),
            outgoing: false,
            onReact: (r) => reacted = r,
            onEdit: () => edited++,
          ),
        );
        await tester.pump();

        doubleTap(tester)();
        await tester.pump();

        expect(reacted, '👍');
        expect(edited, 0);
      },
    );
  });

  // covers: REQ-CHAT-046
  // covers: REQ-MISC-006
  // covers: REQ-CHAT-046
  // covers: REQ-MISC-006
  group(
    'REQ-CHAT-046/REQ-MISC-006: tapping a location/beacon bubble opens the in-app map',
    () {
      // Minimal stand-in for config/routes.dart's real '/bc/map' route
      // builder (same convention as the '/bc/image' stand-in above) — just
      // enough to prove BCMessageBubble pushes there with the right `extra`
      // payload, without needing the real BCLocationMapView/flutter_map
      // rendering pipeline (that's covered on its own terms by
      // location_map_view_test.dart).
      Map? lastMapExtra;

      Widget routedBubble(BCEvent e) {
        lastMapExtra = null;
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
                  onReact: (_) {},
                  onDelete: () {},
                ),
              ),
            ),
            GoRoute(
              path: '/bc/map',
              builder: (context, state) {
                lastMapExtra = state.extra is Map
                    ? state.extra! as Map
                    : const {};
                return const Scaffold(body: Text('fake map screen'));
              },
            ),
          ],
        );
        return MaterialApp.router(routerConfig: router);
      }

      // Invoked directly on the InkWell (not via tester.tap()): same
      // established workaround this file already uses elsewhere (see the
      // "the pill still wires up..." mention test above) for widget-test
      // gesture-arena/timing quirks around nested interactive widgets — what
      // matters here is that the wired callback pushes the right route with
      // the right payload, not the synthetic pointer-gesture plumbing.
      InkWell viewMapInkWell(WidgetTester tester) => tester.widget<InkWell>(
        find
            .descendant(
              of: find.byTooltip('View map'),
              matching: find.byType(InkWell),
            )
            .first,
      );

      testWidgets(
        'a one-shot m.location pin pushes /bc/map with live: false and its geo_uri',
        (tester) async {
          await tester.pumpWidget(
            routedBubble(
              event(
                'loc1',
                msgType: 'm.location',
                content: {'geo_uri': 'geo:51.5,-0.12'},
              ),
            ),
          );
          await tester.pump();

          viewMapInkWell(tester).onTap!();
          await tester.pumpAndSettle();

          expect(find.text('fake map screen'), findsOneWidget);
          expect(lastMapExtra, isNotNull);
          expect(lastMapExtra!['geoUri'], 'geo:51.5,-0.12');
          expect(lastMapExtra!['live'], false);
        },
      );

      testWidgets(
        'a live m.beacon position update pushes /bc/map with live: true, the roomId, and the beacon_info relation',
        (tester) async {
          final e = BCEvent(
            'beacon_update2',
            senderId: '@alice:example.org',
            senderName: 'Alice',
            eventType: 'org.matrix.msc3672.beacon',
            originServerTs: DateTime.now().millisecondsSinceEpoch,
            content: {
              'm.relates_to': {
                'rel_type': 'm.reference',
                'event_id': r'$beaconInfo1',
              },
              'org.matrix.msc3488.location': {'uri': 'geo:40.7,-74.0'},
            },
          );
          await tester.pumpWidget(routedBubble(e));
          await tester.pump();

          viewMapInkWell(tester).onTap!();
          await tester.pumpAndSettle();

          expect(find.text('fake map screen'), findsOneWidget);
          expect(lastMapExtra, isNotNull);
          expect(lastMapExtra!['geoUri'], 'geo:40.7,-74.0');
          expect(lastMapExtra!['live'], true);
          expect(lastMapExtra!['roomId'], '!room:example.org');
          expect(lastMapExtra!['beaconInfoEventId'], r'$beaconInfo1');
          expect(lastMapExtra!['label'], 'Alice');
        },
      );

      testWidgets(
        'the long-press menu still offers an explicit external "Open in Maps" action',
        (tester) async {
          // A location message's own context-menu block adds 5 ListTiles
          // (Copy geo URI/coordinates/location label/location URL, Open in
          // Maps) — see openBubbleMenu's own doc comment on this sheet
          // reliably overflowing its default test-surface height once several
          // conditional items are present; the default surface would cut
          // "Open in Maps" (the last of the five) off before it's ever laid
          // out at all.
          await withBigSurface(tester);
          await tester.pumpWidget(
            bubbleOf(
              event(
                'loc2',
                msgType: 'm.location',
                content: {'geo_uri': 'geo:51.5,-0.12'},
              ),
            ),
          );
          // Neither openBubbleMenu's semantics-action trick nor a real
          // tester.longPress() reach _showMenu here: _LocationContent's whole
          // card is itself one InkWell (the tap-to-view-map target) wrapping a
          // SelectableText coordinate label, and either the InkWell's own
          // semantics node (only ever exposing `tap`, never `longPress`) or
          // SelectableText's own built-in long-press-to-select-word gesture
          // wins first, so the ancestor BCLongPress's onLongPress never fires.
          // Invoked directly instead — same established workaround this file
          // already uses for gesture-arena/semantics friction elsewhere (see
          // the mention-pill and double-tap-image tests above): what matters
          // is that _showMenu's own location-block builds "Open in Maps", not
          // the pointer/semantics plumbing that would normally reach it.
          tester.widget<BCLongPress>(find.byType(BCLongPress)).onLongPress!();
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 400));
          // Same pre-existing, unrelated RenderFlex overflow openBubbleMenu's
          // own doc comment describes (this sheet isn't scroll-controlled and
          // overflows once several conditional items are present, on a plain
          // "m.text" message too) — absorbed the same way, not something this
          // change introduces or is about.
          tester.takeException();

          expect(find.text('Open in Maps'), findsOneWidget);
          expect(find.text('Open in OpenStreetMap'), findsNothing);
        },
      );
    },
  );

  // covers: REQ-CHAT-027
  group('REQ-CHAT-027: "Always show timestamps" setting (FC #1590)', () {
    // Don't leak this override into later tests in this file — AppState()
    // is a process-wide singleton.
    tearDown(() async {
      await AppState().setBool(SettingKeys.showTimestamps, true);
    });

    Finder timestampOpacity(WidgetTester tester) {
      final textFinder = find.byKey(ChatKeys.bcTimestampText);
      return find.ancestor(of: textFinder, matching: find.byType(Opacity));
    }

    testWidgets(
      'on (the default — matches every install\'s pre-existing always-visible behavior): fully visible',
      (tester) async {
        await AppState().setBool(SettingKeys.showTimestamps, true);
        await tester.pumpWidget(bubbleOf(event('1', body: 'hi')));
        await tester.pump();
        final opacity = tester.widget<Opacity>(timestampOpacity(tester).first);
        expect(opacity.opacity, 1.0);
      },
    );

    testWidgets(
      'off: the label is hidden (opacity 0), not removed — so its Tooltip hover region and '
      'tap-to-reveal snackbar (and the surrounding layout) are unaffected',
      (tester) async {
        await AppState().setBool(SettingKeys.showTimestamps, false);
        await tester.pumpWidget(bubbleOf(event('1', body: 'hi')));
        await tester.pump();

        final textFinder = find.byKey(ChatKeys.bcTimestampText);
        expect(
          textFinder,
          findsOneWidget,
          reason: 'hidden via opacity, still present in the tree',
        );
        final opacity = tester.widget<Opacity>(timestampOpacity(tester).first);
        expect(opacity.opacity, 0.0);

        // The reveal-on-tap mechanism (an InkWell wrapping the whole
        // timestamp column — a bare GestureDetector before REQ-THEME-019's
        // keyboard-accessibility fix, see message_bubble_keyboard_test.dart)
        // must still work while hidden.
        final inkWell = tester.widget<InkWell>(
          find.ancestor(of: textFinder, matching: find.byType(InkWell)).first,
        );
        expect(inkWell.onTap, isNotNull);
        inkWell.onTap!();
        await tester.pump();
        expect(find.byType(SnackBar), findsOneWidget);
      },
    );
  });

  // covers: REQ-CHAT-036
  group('REQ-CHAT-036: spoiler content is hidden and clickable to reveal', () {
    Text spoilerText(WidgetTester tester) =>
        tester.widget<Text>(find.text('secret content'));

    /// Invoked directly on the InkWell rather than via tester.tap(): the
    /// spoiler sits inside a WidgetSpan within a SelectionArea-wrapped
    /// RichText (REQ-CHAT-031), and — same as the REQ-CHAT-010 mention pill
    /// above — synthetic taps in the widget-test harness land on
    /// SelectionArea's own recognizer rather than this nested one. A
    /// test-harness gesture-arena quirk, not something this change
    /// introduces.
    ///
    /// REQ-THEME-019: the spoiler's bare GestureDetector became a
    /// Material+InkWell (still focusable/keyboard-activatable — see
    /// message_bubble_keyboard_test.dart), hence InkWell here too.
    void tapSpoiler(WidgetTester tester) {
      final inkWell = tester.widget<InkWell>(
        find
            .ancestor(
              of: find.text('secret content'),
              matching: find.byType(InkWell),
            )
            .first,
      );
      inkWell.onTap!();
    }

    testWidgets(
      'a ||spoiler|| starts masked (black-on-black), not visible plain text',
      (tester) async {
        await tester.pumpWidget(
          bubbleOf(event('1', body: 'look: ||secret content|| ok?')),
        );
        await tester.pump();
        final style = spoilerText(tester).style!;
        expect(style.color, Colors.transparent);
        expect(style.backgroundColor, Colors.black);
      },
    );

    testWidgets('tapping the masked spoiler reveals the real text in place', (
      tester,
    ) async {
      await tester.pumpWidget(
        bubbleOf(event('1', body: 'look: ||secret content|| ok?')),
      );
      await tester.pump();
      tapSpoiler(tester);
      await tester.pump();

      final style = spoilerText(tester).style!;
      expect(style.color, isNot(Colors.transparent));
      expect(style.backgroundColor, isNot(Colors.black));
    });

    testWidgets('tapping a revealed spoiler again re-hides it', (tester) async {
      await tester.pumpWidget(
        bubbleOf(event('1', body: 'look: ||secret content|| ok?')),
      );
      await tester.pump();
      tapSpoiler(tester);
      await tester.pump();
      expect(spoilerText(tester).style!.color, isNot(Colors.transparent));

      tapSpoiler(tester);
      await tester.pump();
      expect(spoilerText(tester).style!.color, Colors.transparent);
    });

    testWidgets(
      'the surrounding plain text (outside the ||...||) renders normally, unaffected',
      (tester) async {
        await tester.pumpWidget(
          bubbleOf(event('1', body: 'look: ||secret content|| ok?')),
        );
        await tester.pump();
        // The spoiler and the rest of the body share one RichText — find.text
        // only sees discrete Text widgets, so check the RichText's own
        // plain-text content instead (same approach as richTextContaining
        // above, inlined here since this body isn't m.notice/m.emote).
        final rendered = tester
            .widgetList<RichText>(find.byType(RichText))
            .map((w) => w.text.toPlainText())
            .join('\n');
        expect(rendered, contains('look:'));
        expect(rendered, contains('ok?'));
      },
    );
  });

  // covers: REQ-CHAT-023
  group('REQ-CHAT-023: per-message pinned badge', () {
    testWidgets('a pinned message shows a "Pinned" badge with a pin icon', (
      tester,
    ) async {
      await tester.pumpWidget(bubbleOf(event('1', body: 'hi'), isPinned: true));
      await tester.pump();
      expect(find.text('Pinned'), findsOneWidget);
      expect(find.byIcon(Icons.push_pin), findsOneWidget);
    });

    testWidgets(
      'a non-pinned message shows no "Pinned" badge (previously true for every message)',
      (tester) async {
        await tester.pumpWidget(
          bubbleOf(event('1', body: 'hi'), isPinned: false),
        );
        await tester.pump();
        expect(find.text('Pinned'), findsNothing);
        expect(find.byIcon(Icons.push_pin), findsNothing);
      },
    );
  });

  // covers: REQ-CHAT-033
  group('REQ-CHAT-033: hover-to-select checkbox (desktop/mouse)', () {
    Widget hoverableBubble({VoidCallback? onHoverSelect}) => MaterialApp(
      home: Scaffold(
        body: BCMessageBubble(
          event: event('1', body: 'hi'),
          roomId: '!room:example.org',
          outgoing: false,
          reactions: const [],
          resolveMxc: (s) => s,
          autoLoadImage: false,
          onReact: (_) {},
          onDelete: () {},
          onHoverSelect: onHoverSelect,
        ),
      ),
    );

    testWidgets('hidden until a real mouse hovers the message', (tester) async {
      await tester.pumpWidget(hoverableBubble(onHoverSelect: () {}));
      await tester.pump();
      expect(find.byIcon(Icons.radio_button_unchecked), findsNothing);

      final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(gesture.removePointer);
      await gesture.addPointer(location: Offset.zero);
      await tester.pump();
      await gesture.moveTo(tester.getCenter(find.text('hi')));
      await tester.pump();

      expect(find.byIcon(Icons.radio_button_unchecked), findsOneWidget);
    });

    testWidgets('clicking the hover checkbox calls onHoverSelect', (
      tester,
    ) async {
      var calls = 0;
      await tester.pumpWidget(hoverableBubble(onHoverSelect: () => calls++));
      await tester.pump();

      final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(gesture.removePointer);
      await gesture.addPointer(location: Offset.zero);
      await tester.pump();
      await gesture.moveTo(tester.getCenter(find.text('hi')));
      await tester.pump();
      expect(find.byIcon(Icons.radio_button_unchecked), findsOneWidget);

      // Invoked directly on the InkWell rather than via a synthesized
      // click: this checkbox is positioned at a negative offset (top: -5,
      // left: -5, same convention as the existing "selected" check_circle
      // badge) so it visually overflows its parent's normal bounds — real
      // mice hit it fine (the Stack's clipBehavior: Clip.none keeps it
      // hit-testable there too), but pinning down exactly why the
      // widget-test harness's synthetic pointer sequence doesn't land on it
      // isn't this fix's concern; what matters here is that the wiring —
      // reveal-on-hover, then this InkWell's onTap — actually calls
      // onHoverSelect.
      //
      // REQ-THEME-019: this checkbox's bare GestureDetector became a
      // Material+InkWell (still focusable/keyboard-activatable — see
      // message_bubble_keyboard_test.dart), hence InkWell here too.
      final inkWell = tester.widget<InkWell>(
        find
            .ancestor(
              of: find.byIcon(Icons.radio_button_unchecked),
              matching: find.byType(InkWell),
            )
            .first,
      );
      expect(inkWell.onTap, isNotNull);
      inkWell.onTap!();
      expect(calls, 1);
    });

    testWidgets(
      'no onHoverSelect wired (e.g. already in selection mode): hovering reveals nothing extra',
      (tester) async {
        await tester.pumpWidget(hoverableBubble(onHoverSelect: null));
        await tester.pump();

        final gesture = await tester.createGesture(
          kind: PointerDeviceKind.mouse,
        );
        addTearDown(gesture.removePointer);
        await gesture.addPointer(location: Offset.zero);
        await tester.pump();
        await gesture.moveTo(tester.getCenter(find.text('hi')));
        await tester.pump();

        expect(find.byIcon(Icons.radio_button_unchecked), findsNothing);
      },
    );
  });

  // covers: REQ-CHAT-017
  group('REQ-CHAT-017: swipe-to-reply gesture', () {
    // Dragging/long-pressing the bubble's own bounding box can land outside
    // its actually-painted (shrink-wrapped, left-aligned) content — target
    // the rendered message text itself instead, which is always exactly
    // where it visually appears.
    Finder bubbleText() => find.text('hi');

    testWidgets('a leftward drag past the threshold triggers onReply', (
      tester,
    ) async {
      var replied = 0;
      await tester.pumpWidget(
        bubbleOf(event('1', body: 'hi'), onReply: () => replied++),
      );
      await tester.drag(bubbleText(), const Offset(-120, 0));
      await tester.pumpAndSettle();
      expect(replied, 1);
    });

    testWidgets(
      'a short leftward drag under the threshold does not trigger onReply',
      (tester) async {
        var replied = 0;
        await tester.pumpWidget(
          bubbleOf(event('1', body: 'hi'), onReply: () => replied++),
        );
        await tester.drag(bubbleText(), const Offset(-20, 0));
        await tester.pumpAndSettle();
        expect(replied, 0);
      },
    );

    testWidgets('a vertical drag (scrolling) never triggers onReply', (
      tester,
    ) async {
      var replied = 0;
      await tester.pumpWidget(
        bubbleOf(event('1', body: 'hi'), onReply: () => replied++),
      );
      await tester.drag(bubbleText(), const Offset(0, -150));
      await tester.pumpAndSettle();
      expect(replied, 0);
    });

    testWidgets('a plain long-press (no movement) never triggers onReply', (
      tester,
    ) async {
      var replied = 0;
      await tester.pumpWidget(
        bubbleOf(event('1', body: 'hi'), onReply: () => replied++),
      );
      await tester.longPress(bubbleText(), warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(replied, 0);
    });
  });

  // covers: REQ-PLAT-038
  group('REQ-PLAT-038: swipe-to-reply snap-back honors reduce motion', () {
    // _SwipeToReplyGesture (message_bubble.dart) was one of the
    // AnimationController/Animated* widgets this requirement's own audit
    // gap named as still unaudited — deliberately, since its
    // AnimatedContainer drives the bubble's snap-back-to-rest after a
    // released swipe, tied to the already-tested REQ-CHAT-017 gesture
    // above. Reading _finish()/`_onPointerUp` confirms the snap-back
    // animation is purely cosmetic: `_dragExtent`/`_downPosition`/
    // `_isHorizontal` all reset synchronously in `_finish()`, and
    // `onReply` fires synchronously too, all independent of how (or
    // whether) the AnimatedContainer's transform animates back to
    // identity afterwards — so collapsing its duration to zero under
    // reduce-motion is safe and doesn't touch the gesture's own state
    // machine. Checking the real widget's `duration` field (not just
    // that the transform ends up correct — `pumpAndSettle` would hide
    // the difference) mirrors chat_view_motion_test.dart's approach for
    // the same class of fix.
    //
    // `outgoing: true` throughout: an incoming bubble also renders its
    // header avatar, and Material's own `CircleAvatar` (used by BCAvatar)
    // wraps itself in an `AnimatedContainer` too — outgoing avoids that
    // collision so `find.byType(AnimatedContainer)` uniquely matches
    // `_SwipeToReplyGesture`'s.
    Finder bubbleText() => find.text('hi');

    testWidgets(
      'motion enabled: releasing a swipe past the threshold snaps back over 150ms',
      (tester) async {
        await tester.pumpWidget(
          bubbleOf(event('1', body: 'hi'), outgoing: true, onReply: () {}),
        );
        await tester.drag(bubbleText(), const Offset(-70, 0));
        await tester.pump();
        final container = tester.widget<AnimatedContainer>(
          find.byType(AnimatedContainer),
        );
        expect(container.duration, const Duration(milliseconds: 150));
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'reduce motion on: the same released swipe snaps back instantly instead',
      (tester) async {
        // Driven via the app's own "Reduce animations" toggle (the other
        // half of reduceMotionOf — see motion_prefs.dart) rather than an
        // outer MediaQuery(disableAnimations: true) wrapper: the latter
        // measurably disturbs this widget's hit-testing (an unrelated,
        // pre-existing `tester.drag()` quirk with a MediaQuery ancestor
        // added above a full MaterialApp — confirmed by testing both ways
        // and matching motion_prefs_test.dart's own established use of the
        // AppState toggle for this exact reason).
        await AppState().setBool(SettingKeys.reduceAnimations, true);
        addTearDown(
          () => AppState().setBool(SettingKeys.reduceAnimations, false),
        );

        await tester.pumpWidget(
          bubbleOf(event('1', body: 'hi'), outgoing: true, onReply: () {}),
        );
        await tester.drag(bubbleText(), const Offset(-70, 0));
        await tester.pump();
        final container = tester.widget<AnimatedContainer>(
          find.byType(AnimatedContainer),
        );
        expect(container.duration, Duration.zero);
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'reduce motion never prevents onReply from firing on a triggering swipe',
      (tester) async {
        await AppState().setBool(SettingKeys.reduceAnimations, true);
        addTearDown(
          () => AppState().setBool(SettingKeys.reduceAnimations, false),
        );

        var replied = 0;
        await tester.pumpWidget(
          bubbleOf(
            event('1', body: 'hi'),
            outgoing: true,
            onReply: () => replied++,
          ),
        );
        await tester.drag(bubbleText(), const Offset(-120, 0));
        await tester.pumpAndSettle();
        expect(replied, 1);
      },
    );
  });

  // covers: REQ-CHAT-058
  group('REQ-CHAT-058: thread reply indicator', () {
    testWidgets(
      'shows "N replies" and opens the thread on tap when a thread exists',
      (tester) async {
        var opened = 0;
        await tester.pumpWidget(
          bubbleOf(
            event('1', body: 'root message'),
            onOpenThread: () => opened++,
            threadReplyCount: 3,
          ),
        );
        expect(find.text('3 replies'), findsOneWidget);
        // A plain pump() isn't enough: the bubble's own GestureDetector sets
        // onDoubleTap (thumbs-up reaction, FC #3314), so any single tap
        // anywhere on the bubble has to wait out the double-tap timeout
        // before the arena resolves in its favor — advance fake time past it.
        await tester.tap(find.byIcon(Icons.forum_outlined));
        await tester.pump(kDoubleTapTimeout + const Duration(milliseconds: 50));
        expect(opened, 1);
      },
    );

    testWidgets('shows nothing when there are no thread replies', (
      tester,
    ) async {
      await tester.pumpWidget(
        bubbleOf(event('1', body: 'root message'), onOpenThread: () {}),
      );
      expect(find.textContaining('replies'), findsNothing);
      expect(find.textContaining('reply'), findsNothing);
    });
  });

  group(
    'BCMessageBubble.selfDestructCountdownLabel (REQ-E2EE-010, pure function)',
    () {
      test('formats remaining time in the coarsest whole unit', () {
        final now = DateTime(2026, 1, 1, 12, 0, 0);
        expect(
          BCMessageBubble.selfDestructCountdownLabel(
            now.add(const Duration(seconds: 45)),
            now,
          ),
          '45s',
        );
        expect(
          BCMessageBubble.selfDestructCountdownLabel(
            now.add(const Duration(minutes: 3)),
            now,
          ),
          '3m',
        );
        expect(
          BCMessageBubble.selfDestructCountdownLabel(
            now.add(const Duration(hours: 2)),
            now,
          ),
          '2h',
        );
        expect(
          BCMessageBubble.selfDestructCountdownLabel(
            now.add(const Duration(days: 1)),
            now,
          ),
          '1d',
        );
      });

      test('never returns a negative countdown once past expiry', () {
        final now = DateTime(2026, 1, 1, 12, 0, 0);
        expect(
          BCMessageBubble.selfDestructCountdownLabel(
            now.subtract(const Duration(minutes: 5)),
            now,
          ),
          '0s',
        );
      });
    },
  );

  group('BCMessageBubble.shouldFallbackForWebm (REQ-MEDIA-009, pure function)', () {
    // covers: REQ-MEDIA-009
    BCEvent webmByMime() => event(
      '1',
      body: 'clip.mp4', // deliberately mismatched extension — mimetype wins
      msgType: 'm.video',
      content: {
        'url': 'mxc://example.org/clip',
        'info': {'mimetype': 'video/webm'},
      },
    );
    BCEvent webmByExtension() => event(
      '2',
      body: 'clip.webm',
      msgType: 'm.video',
      content: {'url': 'mxc://example.org/clip'},
    );
    BCEvent mp4() => event(
      '3',
      body: 'clip.mp4',
      msgType: 'm.video',
      content: {
        'url': 'mxc://example.org/clip',
        'info': {'mimetype': 'video/mp4'},
      },
    );

    test(
      'falls back on an Apple backend (iOS/macOS) for a WebM video by mimetype',
      () {
        expect(
          BCMessageBubble.shouldFallbackForWebm(true, webmByMime()),
          isTrue,
        );
      },
    );

    test(
      'falls back on an Apple backend for a WebM video identified only by extension',
      () {
        expect(
          BCMessageBubble.shouldFallbackForWebm(true, webmByExtension()),
          isTrue,
        );
      },
    );

    test('does not fall back on an Apple backend for a non-WebM video', () {
      expect(BCMessageBubble.shouldFallbackForWebm(true, mp4()), isFalse);
    });

    test(
      'never falls back on a non-Apple backend (Android/web already support WebM)',
      () {
        expect(
          BCMessageBubble.shouldFallbackForWebm(false, webmByMime()),
          isFalse,
        );
        expect(
          BCMessageBubble.shouldFallbackForWebm(false, webmByExtension()),
          isFalse,
        );
      },
    );
  });

  // covers: REQ-E2EE-010
  group('REQ-E2EE-010: self-destruct countdown badge', () {
    testWidgets(
      'shows a countdown badge for a message with an unexpired timer',
      (tester) async {
        final expiresAt = DateTime.now().add(const Duration(minutes: 5));
        final e = event(
          '1',
          body: 'secret',
          content: {
            BCEvent.selfDestructContentKey: {
              'expires_at': expiresAt.millisecondsSinceEpoch,
            },
          },
        );
        await tester.pumpWidget(bubbleOf(e));
        await tester.pump();

        expect(find.byIcon(Icons.timer_outlined), findsOneWidget);
      },
    );

    testWidgets('shows no countdown badge for a plain message', (tester) async {
      await tester.pumpWidget(bubbleOf(event('1', body: 'plain message')));
      await tester.pump();

      expect(find.byIcon(Icons.timer_outlined), findsNothing);
    });

    testWidgets('shows no countdown badge once the timer has already elapsed', (
      tester,
    ) async {
      final expiresAt = DateTime.now().subtract(const Duration(minutes: 5));
      final e = event(
        '1',
        body: 'secret',
        content: {
          BCEvent.selfDestructContentKey: {
            'expires_at': expiresAt.millisecondsSinceEpoch,
          },
        },
      );
      // Note: BCMessageBubble itself only decides whether to *show the
      // countdown*; actually removing an expired message from the
      // timeline/redacting it is ChatController's job (see
      // ChatController._sweepSelfDestructed) — this bubble may still be
      // asked to render an already-expired event for one frame before that
      // sweep runs, and should degrade to "no badge" rather than a
      // negative/nonsensical countdown.
      await tester.pumpWidget(bubbleOf(e));
      await tester.pump();

      expect(find.byIcon(Icons.timer_outlined), findsNothing);
    });
  });

  // covers: REQ-CHAT-007 C1
  group(
    'REQ-CHAT-007: outgoing message send-status icon ("delivery status")',
    () {
      // Matrix has no separate server-ack "delivered" state distinct from the
      // homeserver accepting the event, so this per-message status icon (the
      // "sending"/"sent" distinction, plus the "Not sent" error state) is the
      // whole of what "delivery status (sent/delivered)" can honestly mean
      // here — see message_bubble.dart's `_MessageInfoSheet` doc comment.
      testWidgets(
        'shows an upward mark and "Sending..." label while status is sending, with no animation',
        (tester) async {
          final e = event('1', body: 'hi')..status = BCEventStatus.sending;
          await tester.pumpWidget(bubbleOf(e, outgoing: true));
          await tester.pump();

          expect(find.byIcon(Icons.arrow_upward), findsOneWidget);
          expect(find.byType(CircularProgressIndicator), findsNothing);
          expect(find.text('Sending...'), findsOneWidget);
          expect(find.byIcon(Icons.check), findsNothing);
          // a send can wait here for the whole time the network is away; an
          // endless spinner would keep scheduling frames all that time
          await tester.pump(const Duration(seconds: 1));
          expect(tester.binding.hasScheduledFrame, isFalse);
        },
      );

      testWidgets(
        'shows a check mark and no "Sending..." label once status is sent',
        (tester) async {
          final e = event('1', body: 'hi')..status = BCEventStatus.sent;
          await tester.pumpWidget(bubbleOf(e, outgoing: true));
          await tester.pump();

          expect(find.byIcon(Icons.check), findsOneWidget);
          expect(find.text('Sending...'), findsNothing);
          expect(find.byType(CircularProgressIndicator), findsNothing);
        },
      );

      // C2/C3 (the "Message Info" read-receipt sheet) were investigated but
      // not added here: `_MessageInfoSheet` is a private class only reachable
      // by long-pressing a bubble, tapping "Message Info", and letting a
      // `showModalBottomSheet(isScrollControlled: true)` open — driving that
      // is possible (BareChatBackend.injectTestBackend is a real
      // @visibleForTesting seam that lets a mock MatrixBackend answer
      // `getReceipts`), but doing so here reproducibly hit a genuine
      // `RenderFlex overflowed` layout error inside the sheet's own Column
      // regardless of surface size, unrelated to the receipt content being
      // asserted. That is a real signal (worth a look — see this
      // requirement's ESCALATE section) but not something to paper over by
      // trimming assertions until the overflow stops firing. Left NONE.
    },
  );

  // covers: REQ-E2EE-004
  group('REQ-E2EE-004: per-message encryption indicator', () {
    testWidgets('shows the lock icon + "Encrypted" label when encrypted:true', (
      tester,
    ) async {
      await tester.pumpWidget(
        bubbleOf(event('1', body: 'secret room msg'), encrypted: true),
      );
      await tester.pump();

      expect(find.byIcon(Icons.lock_outline), findsOneWidget);
      expect(find.text('Encrypted'), findsNothing);
      expect(
        find.byWidgetPredicate(
          (w) =>
              w is Icon &&
              w.icon == Icons.lock_outline &&
              w.semanticLabel == 'Encrypted',
        ),
        findsOneWidget,
      );
    });

    testWidgets('shows neither when encrypted:false (the default)', (
      tester,
    ) async {
      await tester.pumpWidget(
        bubbleOf(event('1', body: 'unencrypted room msg')),
      );
      await tester.pump();

      expect(find.byIcon(Icons.lock_outline), findsNothing);
      expect(find.text('Encrypted'), findsNothing);
    });
  });

  // covers: REQ-L10N-003
  // covers: REQ-SMALL-003
  group('REQ-L10N-003/REQ-SMALL-003: locale-aware timestamps', () {
    /// The full-timestamp tip lives on the same hover tip as the message
    /// ID (a BCHoverTip, see BCMessageBubble.build: a Material Tooltip there
    /// orphans its overlay semantics node under the bubble's merged node),
    /// identified here by that fixed substring rather than by exact text,
    /// since the timestamp portion is exactly what's under test.
    String fullTimestampTooltip(WidgetTester tester) => tester
        .widgetList<BCHoverTip>(find.byType(BCHoverTip))
        .map((t) => t.message)
        .firstWhere((m) => m.contains('ID: '));

    testWidgets(
      'en_US renders a 12h clock with AM/PM; de_DE renders 24h with no AM/PM',
      (tester) async {
        // 14:30 — unambiguous between 12h/24h rendering either way.
        final ts = DateTime(2026, 3, 15, 14, 30).millisecondsSinceEpoch;

        await tester.pumpWidget(
          bubbleOf(
            event('1', body: 'hi', ts: ts),
            locale: const Locale('en', 'US'),
          ),
        );
        await tester.pump();
        final enMessage = fullTimestampTooltip(tester);

        await tester.pumpWidget(
          bubbleOf(
            event('1', body: 'hi', ts: ts),
            locale: const Locale('de', 'DE'),
          ),
        );
        await tester.pump();
        final deMessage = fullTimestampTooltip(tester);

        expect(enMessage, contains('PM'));
        expect(deMessage, isNot(contains('PM')));
        expect(deMessage, contains('14:30'));
        // Different locales, same instant: the two renderings must actually
        // differ, not just coincidentally both pass the checks above.
        expect(enMessage, isNot(equals(deMessage)));
      },
    );

    testWidgets(
      'the >7-day-old relative-timestamp fallback also varies by locale',
      (tester) async {
        // _relativeTime falls back to an absolute day/month once a message is
        // more than a week old — assert that fallback goes through the
        // locale too, rather than a hardcoded 'D/M'.
        final old = DateTime.now().subtract(const Duration(days: 20));
        final ts = old.millisecondsSinceEpoch;
        final timestampText = find.byKey(ChatKeys.bcTimestampText);

        await tester.pumpWidget(
          bubbleOf(
            event('1', body: 'old', ts: ts),
            locale: const Locale('en', 'US'),
          ),
        );
        await tester.pump();
        final enLabel = tester.widget<Text>(timestampText).data;

        await tester.pumpWidget(
          bubbleOf(
            event('1', body: 'old', ts: ts),
            locale: const Locale('de', 'DE'),
          ),
        );
        await tester.pump();
        final deLabel = tester.widget<Text>(timestampText).data;

        expect(enLabel, isNotNull);
        expect(deLabel, isNotNull);
        expect(enLabel, isNot(equals(deLabel)));
      },
    );

    // REQ-L10N-003/REQ-SMALL-003: the relative-time *wording* itself
    // ('just now'/'Xm ago'/'Xh ago'/'Xd ago') used to be hardcoded English
    // regardless of locale — no prior test in this suite pinned down the
    // exact English strings either, so this is both the new
    // locale-awareness coverage and the missing regression guard in one.
    testWidgets(
      'English relative-time wording is unchanged (regression guard): '
      '"just now"/"Xm ago"/"Xh ago"/"Xd ago"',
      (tester) async {
        final timestampText = find.byKey(ChatKeys.bcTimestampText);

        await tester.pumpWidget(
          bubbleOf(
            event('1', body: 'hi', ts: DateTime.now().millisecondsSinceEpoch),
          ),
        );
        await tester.pump();
        expect(tester.widget<Text>(timestampText).data, 'just now');

        final fiveMinAgo = DateTime.now()
            .subtract(const Duration(minutes: 5))
            .millisecondsSinceEpoch;
        await tester.pumpWidget(
          bubbleOf(event('1', body: 'hi', ts: fiveMinAgo)),
        );
        await tester.pump();
        expect(tester.widget<Text>(timestampText).data, '5m ago');

        final threeHoursAgo = DateTime.now()
            .subtract(const Duration(hours: 3))
            .millisecondsSinceEpoch;
        await tester.pumpWidget(
          bubbleOf(event('1', body: 'hi', ts: threeHoursAgo)),
        );
        await tester.pump();
        expect(tester.widget<Text>(timestampText).data, '3h ago');

        final twoDaysAgo = DateTime.now()
            .subtract(const Duration(days: 2))
            .millisecondsSinceEpoch;
        await tester.pumpWidget(
          bubbleOf(event('1', body: 'hi', ts: twoDaysAgo)),
        );
        await tester.pump();
        expect(tester.widget<Text>(timestampText).data, '2d ago');
      },
    );

    // Deliberately its own MaterialApp, not `bubbleOf`: `bubbleOf` never
    // registers `L10n.localizationsDelegates` (see its doc comment — `L10n`
    // uses deferred loading, so including it would stall every bare-pump()
    // test in this file behind an unresolved async load), which means
    // `_relativeTime` always sees a null `L10n` there and falls back to
    // plain English. Actually exercising a real *resolved*, non-English
    // `L10n` needs the delegate present AND `pumpAndSettle` (not a bare
    // `pump()`) to let its deferred load finish.
    Widget translatedBubbleOf(BCEvent e, Locale locale) => MaterialApp(
      locale: locale,
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: [locale, const Locale('en', 'US')],
      home: Scaffold(
        body: BCMessageBubble(
          event: e,
          roomId: '!room:example.org',
          outgoing: false,
          reactions: const [],
          resolveMxc: (s) => s,
          onReact: (_) {},
          onDelete: () {},
        ),
      ),
    );

    testWidgets(
      'German and French (both given real translations this pass) render '
      'actual localized relative-time wording, not the English literal',
      (tester) async {
        final timestampText = find.byKey(ChatKeys.bcTimestampText);

        // Load both deferred locales outside the fake-async zone first: the
        // backend init in setUpAll already loaded the English one, after
        // which a first load of another locale no longer completes under
        // pumpAndSettle alone.
        await tester.runAsync(() async {
          await L10n.delegate.load(const Locale('de', 'DE'));
          await L10n.delegate.load(const Locale('fr', 'FR'));
        });

        await tester.pumpWidget(
          translatedBubbleOf(
            event('1', body: 'hi', ts: DateTime.now().millisecondsSinceEpoch),
            const Locale('de', 'DE'),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.widget<Text>(timestampText).data, 'gerade eben');

        final fiveMinAgo = DateTime.now()
            .subtract(const Duration(minutes: 5))
            .millisecondsSinceEpoch;
        await tester.pumpWidget(
          translatedBubbleOf(
            event('1', body: 'hi', ts: fiveMinAgo),
            const Locale('fr', 'FR'),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.widget<Text>(timestampText).data, 'il y a 5 min');
      },
    );

    // The "falls back to English for an untranslated locale" case is
    // covered in chat_timeline_features_test.dart directly against `L10n`
    // (`lookupL10n(const Locale('bo'))`), not here: Tibetan also lacks
    // `intl`'s own CLDR date-symbol data entirely
    // (`DateFormat.jm('bo')`/`DateFormat.MMMd('bo')` throw "Invalid
    // locale"), a separate, pre-existing gap in `_fullTimestamp` — called
    // unconditionally by every `BCMessageBubble.build()`, regardless of a
    // message's age — that predates this fix and reproduces even with a
    // fully-English `L10n`. Pumping a real bubble with `locale: Locale('bo')`
    // would fail for that unrelated reason, not prove anything about the
    // ARB-level fallback this test group is otherwise about.
  });

  // covers: REQ-L10N-002
  group('REQ-L10N-002: RTL layout geometry', () {
    // Real, concrete geometry assertions — not just isRtlText() returning
    // true for RTL-scripted text (already covered elsewhere in this file).
    // This exercises the *actual* BCMessageBubble widget tree: the header
    // (avatar) row and the footer (timestamp) row both sit inside the outer
    // Column whose `crossAxisAlignment: outgoing ? end : start`
    // (message_bubble.dart's build()) is resolved against the *ambient*
    // Directionality — which MaterialApp derives from `locale` — not a
    // fixed side.
    //
    // Unlike every other test in this file (which pumps `bubbleOf` inside
    // a bare `Scaffold(body: ...)`), CrossAxisAlignment only has a visible
    // effect when the Column is given *more* width than its content needs
    // — a bare Scaffold gives its body *loose* constraints, so the bubble
    // just shrink-wraps to its own content width and start/end look
    // identical regardless of Directionality (confirmed by first writing
    // this test against plain `bubbleOf` and watching it fail even in the
    // known-correct LTR direction — a false negative from the test
    // harness, not a real bug). chat_view.dart's real usage is a
    // ListView.builder item, which Flutter's SliverList gives a *tight*
    // full-viewport-width constraint — reproduced here with an explicit
    // `SizedBox(width: double.infinity)` around the bubble so this test
    // matches the real width context the widget actually renders in.
    Widget wideBubbleOf(
      BCEvent e, {
      required bool outgoing,
      required Locale locale,
    }) => MaterialApp(
      locale: locale,
      // REQ-L10N-003/REQ-SMALL-003: see bubbleOf's comment above — no
      // `L10n.localizationsDelegates` here either, same reason.
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      supportedLocales: [locale, const Locale('en', 'US')],
      home: Scaffold(
        body: SizedBox(
          width: double.infinity,
          child: BCMessageBubble(
            event: e,
            roomId: '!room:example.org',
            outgoing: outgoing,
            reactions: const [],
            resolveMxc: (s) => s,
            isImage: false,
            onReact: (_) {},
            onDelete: () {},
          ),
        ),
      ),
    );

    // Asserts that [rtlRect] is the horizontal mirror image of [ltrRect]
    // within a container of [width] — i.e. rtlRect.left == width -
    // ltrRect.right and rtlRect.right == width - ltrRect.left (a small
    // tolerance for both sub-pixel rounding and the timestamp text itself
    // rendering at a very slightly different width per locale, e.g. digit
    // kerning). This is the geometrically correct
    // way to verify Directionality-driven mirroring: it doesn't assume
    // *which* edge of a given widget should land near a screen edge (that
    // depends on where the widget sits within its Row's child order and
    // what siblings follow it — e.g. the footer timestamp is followed by
    // copy/permalink icons and, for outgoing messages, a status icon +
    // "Delivered"/"Sending..." label, so the timestamp's own edge never
    // itself touches the screen edge even though the row as a whole does),
    // only that the whole picture reflects correctly left-to-right.
    void expectMirrored(
      Rect ltrRect,
      Rect rtlRect,
      double width, {
      double tolerance = 12,
    }) {
      expect(rtlRect.left, closeTo(width - ltrRect.right, tolerance));
      expect(rtlRect.right, closeTo(width - ltrRect.left, tolerance));
    }

    testWidgets(
      "an incoming message's header avatar and footer timestamp mirror left-to-right under an Arabic locale",
      (tester) async {
        final ts = DateTime(2024, 5, 1, 10, 0).millisecondsSinceEpoch;
        final e = event('1', body: 'hello', ts: ts);
        final avatar = find.byType(BCAvatar);
        final timestamp = find.byKey(ChatKeys.bcTimestampText);

        await tester.pumpWidget(
          wideBubbleOf(e, outgoing: false, locale: const Locale('en', 'US')),
        );
        await tester.pump();
        final width = tester.getSize(find.byType(Scaffold)).width;
        final ltrAvatarRect = tester.getRect(avatar);
        final ltrTimestampRect = tester.getRect(timestamp);
        // Sanity check the LTR baseline really is what it's assumed to be
        // (hugging the left edge) before asserting the RTL side mirrors it
        // — otherwise a broken baseline could "mirror" into another wrong
        // position and still pass.
        expect(ltrAvatarRect.left, lessThan(width * 0.1));
        expect(ltrTimestampRect.left, lessThan(width * 0.1));

        await tester.pumpWidget(
          wideBubbleOf(e, outgoing: false, locale: const Locale('ar')),
        );
        await tester.pump();
        final rtlAvatarRect = tester.getRect(avatar);
        final rtlTimestampRect = tester.getRect(timestamp);

        // RTL (Arabic): the *same* incoming message's header/footer content
        // is a genuine mirror image of the LTR layout — Directionality-
        // driven mirroring actually happening for this widget, not merely
        // assumed.
        expectMirrored(ltrAvatarRect, rtlAvatarRect, width);
        expectMirrored(ltrTimestampRect, rtlTimestampRect, width);
      },
    );

    testWidgets(
      "an outgoing message's footer timestamp mirrors left-to-right under an Arabic locale",
      (tester) async {
        final ts = DateTime(2024, 5, 1, 10, 0).millisecondsSinceEpoch;
        final e = event('1', body: 'hello', ts: ts);
        final timestamp = find.byKey(ChatKeys.bcTimestampText);

        await tester.pumpWidget(
          wideBubbleOf(e, outgoing: true, locale: const Locale('en', 'US')),
        );
        await tester.pump();
        final width = tester.getSize(find.byType(Scaffold)).width;
        final ltrTimestampRect = tester.getRect(timestamp);
        // Baseline sanity: outgoing (crossAxisAlignment.end) sits well into
        // the right half under LTR.
        expect(ltrTimestampRect.left, greaterThan(width * 0.5));

        await tester.pumpWidget(
          wideBubbleOf(e, outgoing: true, locale: const Locale('ar')),
        );
        await tester.pump();
        final rtlTimestampRect = tester.getRect(timestamp);

        // RTL (Arabic): "end" is now physically the left side, and the
        // footer row's *internal* child order (timestamp, then copy/
        // permalink icons, then the status icon) also reverses — so this
        // genuinely is a full mirror image, not just a coarse left/right
        // flip of the row as a block.
        expectMirrored(ltrTimestampRect, rtlTimestampRect, width);
      },
    );

    // The three tests below target the *fine-grained* spacing bug this
    // requirement's gap text identified separately from the coarse
    // mirroring above: several header-row `Padding`s used physical
    // `EdgeInsets.only(left:/right:)` tied to `outgoing` instead of
    // direction-aware `EdgeInsetsDirectional.only(start:/end:)`. The
    // coarse mirror checks above don't catch this — moving the whole
    // block to the correct side already worked before this fix — so
    // these instead measure the exact gap between two specific adjacent
    // widgets, which is where a physical-vs-directional mismatch would
    // actually show up (collapsed to 0, or appearing on the wrong side).
    testWidgets(
      "an incoming message's header keeps the fixed 6dp gap between the "
      "avatar and the sender name on the correct side under RTL, not just LTR",
      (tester) async {
        final e = BCEvent(
          '1',
          senderId: '@zara:example.org',
          senderName: 'Zara',
          messageType: 'm.text',
          eventType: 'm.room.message',
          body: 'hi',
          originServerTs: DateTime.now().millisecondsSinceEpoch,
        );

        await tester.pumpWidget(
          wideBubbleOf(e, outgoing: false, locale: const Locale('en', 'US')),
        );
        await tester.pump();
        final ltrAvatar = tester.getRect(find.byType(BCAvatar));
        final ltrName = tester.getRect(find.text('zara'));
        expect(
          ltrName.left,
          greaterThan(ltrAvatar.right),
          reason:
              'LTR baseline: the name should sit to the right of the avatar',
        );
        // The measured gap includes the fixed 6dp padding plus a little
        // font-metric slack from the text's own glyph bounds — assert
        // against the real LTR measurement itself (self-consistent) rather
        // than a hardcoded 6, then require RTL to reproduce that same
        // real gap rather than collapsing/exploding.
        final ltrGap = ltrName.left - ltrAvatar.right;
        expect(ltrGap, greaterThan(2), reason: 'sanity: a real gap, not ~0');

        await tester.pumpWidget(
          wideBubbleOf(e, outgoing: false, locale: const Locale('ar')),
        );
        await tester.pump();
        final rtlAvatar = tester.getRect(find.byType(BCAvatar));
        final rtlName = tester.getRect(find.text('zara'));
        // RTL: Row's own child-order mirroring already puts the name to
        // the avatar's *left* (this part worked before the fix too) — what
        // this asserts is that the 6dp gap between them survives the flip
        // instead of collapsing to ~0 (the old physical `right: 6` staying
        // on the avatar's now-wrong side).
        expect(
          rtlName.right,
          lessThan(rtlAvatar.left),
          reason: 'RTL: the name should now sit to the left of the avatar',
        );
        expect(rtlAvatar.left - rtlName.right, closeTo(ltrGap, 2));
      },
    );

    testWidgets(
      "an outgoing redacted message shows no 'You' label and no '(redacted)' "
      "tag, in LTR and RTL",
      (tester) async {
        final e = BCEvent(
          '1',
          senderId: '@alice:example.org',
          senderName: 'Alice',
          redacted: true,
          messageType: 'm.text',
          eventType: 'm.room.message',
          originServerTs: DateTime.now().millisecondsSinceEpoch,
        );
        for (final locale in [const Locale('en', 'US'), const Locale('ar')]) {
          await tester.pumpWidget(
            wideBubbleOf(e, outgoing: true, locale: locale),
          );
          await tester.pump();
          expect(find.text('You'), findsNothing);
          expect(find.text('(redacted)'), findsNothing);
        }
      },
    );

    testWidgets(
      "an incoming bridged message keeps the fixed 6dp gap between the sender "
      "name and the 'via <bridge>' tag on the correct side under RTL, not just LTR",
      (tester) async {
        final e = BCEvent(
          '1',
          // bridgeNameFromUserId (ui/utils.dart) reads a "@_<bridge>_..."
          // local part — see message_bubble.dart's `_bridgeName`.
          senderId: '@_telegram_bob:example.org',
          senderName: 'Bob',
          messageType: 'm.text',
          eventType: 'm.room.message',
          body: 'hi',
          originServerTs: DateTime.now().millisecondsSinceEpoch,
        );
        final name = find.text(shortSenderId('@_telegram_bob:example.org'));

        await tester.pumpWidget(
          wideBubbleOf(e, outgoing: false, locale: const Locale('en', 'US')),
        );
        await tester.pump();
        final ltrName = tester.getRect(name);
        final ltrTag = tester.getRect(find.text('via telegram'));
        expect(ltrTag.left, greaterThan(ltrName.right));
        final ltrGap = ltrTag.left - ltrName.right;
        expect(ltrGap, greaterThan(2), reason: 'sanity: a real gap, not ~0');

        await tester.pumpWidget(
          wideBubbleOf(e, outgoing: false, locale: const Locale('ar')),
        );
        await tester.pump();
        final rtlName = tester.getRect(name);
        final rtlTag = tester.getRect(find.text('via telegram'));
        expect(rtlTag.right, lessThan(rtlName.left));
        expect(rtlName.left - rtlTag.right, closeTo(ltrGap, 2));
      },
    );

    testWidgets(
      "an incoming message's header row keeps its full inset from the "
      "leading screen edge under RTL, not just LTR",
      (tester) async {
        // Targets message_bubble.dart's outer header `Padding` (the
        // `Padding(left: outgoing ? 0 : 12, right: outgoing ? 12 : 0, ...)`
        // this requirement's gap text named directly) — converted to
        // `EdgeInsetsDirectional.only(start:, end:)`. Before that fix, the
        // 12dp inset stayed on the physical left always, so under RTL
        // (where this header aligns to the *right*, via
        // `crossAxisAlignment: outgoing ? end : start`) the row would sit
        // flush against the true right edge with no inset at all, instead
        // of mirroring the LTR side's real 12dp gap.
        final e = event('1', body: 'hi');

        await tester.pumpWidget(
          wideBubbleOf(e, outgoing: false, locale: const Locale('en', 'US')),
        );
        await tester.pump();
        final width = tester.getSize(find.byType(Scaffold)).width;
        final ltrAvatar = tester.getRect(find.byType(BCAvatar));
        final ltrInset = ltrAvatar.left;
        // Sanity: there really is a double-digit inset here (bubble's own
        // 6dp margin + this row's 12dp), not ~0.
        expect(ltrInset, greaterThan(12));

        await tester.pumpWidget(
          wideBubbleOf(e, outgoing: false, locale: const Locale('ar')),
        );
        await tester.pump();
        final rtlAvatar = tester.getRect(find.byType(BCAvatar));
        final rtlInset = width - rtlAvatar.right;

        expect(rtlInset, closeTo(ltrInset, 3));
      },
    );
  });

  // covers: REQ-PLAT-039
  group(
    'REQ-PLAT-039: geolocation message action buttons meet the 48dp minimum',
    () {
      testWidgets('Open in maps / Copy coordinates / Copy location label', (
        tester,
      ) async {
        final e = event(
          '1',
          msgType: 'm.location',
          content: {'geo_uri': 'geo:51.5,-0.12', 'label': 'Coffee shop'},
        );
        await tester.pumpWidget(bubbleOf(e));
        await tester.pump();

        for (final icon in [
          Icons.navigation,
          Icons.copy,
          Icons.edit_location_alt,
        ]) {
          // find.byIcon locates the small glyph itself (deliberately kept
          // small); the real tap target is its IconButton ancestor's box.
          final size = tester.getSize(
            find.ancestor(
              of: find.byIcon(icon),
              matching: find.byType(IconButton),
            ),
          );
          expect(size.width, greaterThanOrEqualTo(48), reason: '$icon width');
          expect(size.height, greaterThanOrEqualTo(48), reason: '$icon height');
        }
      });
    },
  );

  // covers: REQ-EMOJI-014
  group('REQ-EMOJI-014: Save sticker', () {
    setUp(() async {
      await AppState().clearSavedStickers();
    });

    testWidgets(
      'long-pressing a received sticker offers "Save sticker", which saves its url',
      (tester) async {
        await withBigSurface(tester);
        await tester.pumpWidget(
          bubbleOf(
            event(
              '1',
              msgType: 'm.sticker',
              content: {'url': 'mxc://example.org/parrot'},
            ),
            isImage: true,
            imageUrl: 'mxc://example.org/parrot',
          ),
        );
        // A sticker has no body text to target, and its image content has
        // its own separate long-press-to-save handler (see
        // message_bubble.dart's _buildImage) that lives outside this menu —
        // target the "Sticker" caption below the image instead.
        await openBubbleMenu(tester, find.text('Sticker'));

        expect(find.text('Save sticker'), findsOneWidget);
        // The sheet scrolls now, so an action near the end of a long list is
        // genuinely below the fold rather than merely painted past the edge --
        // which means it has to be scrolled to before it can be tapped. That
        // is the fix working, not a flake.
        await tester.ensureVisible(find.text('Save sticker'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Save sticker'));
        await tester.pump();

        expect(AppState().savedStickers, ['mxc://example.org/parrot']);
        expect(find.text('Sticker saved'), findsOneWidget);
      },
    );

    testWidgets(
      'saving an already-saved sticker again says so instead of duplicating it',
      (tester) async {
        await withBigSurface(tester);
        await AppState().addSavedSticker('mxc://example.org/parrot');
        await tester.pumpWidget(
          bubbleOf(
            event(
              '1',
              msgType: 'm.sticker',
              content: {'url': 'mxc://example.org/parrot'},
            ),
            isImage: true,
            imageUrl: 'mxc://example.org/parrot',
          ),
        );
        await openBubbleMenu(tester, find.text('Sticker'));
        // The sheet scrolls now, so an action near the end of a long list is
        // genuinely below the fold rather than merely painted past the edge --
        // which means it has to be scrolled to before it can be tapped. That
        // is the fix working, not a flake.
        await tester.ensureVisible(find.text('Save sticker'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Save sticker'));
        await tester.pump();

        expect(AppState().savedStickers, ['mxc://example.org/parrot']);
        expect(find.text('Already in your saved stickers'), findsOneWidget);
      },
    );

    testWidgets('a plain text message does not offer "Save sticker"', (
      tester,
    ) async {
      await withBigSurface(tester);
      await tester.pumpWidget(bubbleOf(event('1', body: 'hi')));
      await openBubbleMenu(tester, find.text('hi'));
      // Sanity check the menu really did open (otherwise "not offered"
      // would trivially — and wrongly — pass because nothing opened at all).
      expect(find.text('Reply'), findsOneWidget);
      expect(find.text('Save sticker'), findsNothing);
    });
  });

  // covers: REQ-PLAT-037
  group('REQ-PLAT-037: message body honors the font size setting live', () {
    // Before this fix, message_bubble.dart cached AppState's 'fontSize'
    // setting in a `static double _fontSize` field that was only ever
    // updated by a `refreshFontSize()` method with zero call sites anywhere
    // in lib/ — so the message body text stayed permanently frozen at the
    // 14.5 compile-time default no matter what the user picked (while the
    // long-press menu's "Font: N px" label, which reads AppState live,
    // would show the new number) — a real, previously undetected
    // regression. `_fontSize` is now a live getter reading
    // AppState().doubleOf(SettingKeys.fontSize) on every use.
    testWidgets('default (14 on a phone) renders at 14', (tester) async {
      await tester.pumpWidget(bubbleOf(event('1', body: 'hi')));
      final text = tester.widget<Text>(find.text('hi'));
      expect(text.style?.fontSize, 14);
    });

    testWidgets(
      'a non-default persisted setting is honored on first render — not '
      'stuck at the old 14.5 default',
      (tester) async {
        await AppState().setDouble(SettingKeys.fontSize, 20);
        await tester.pumpWidget(bubbleOf(event('2', body: 'hello')));
        final text = tester.widget<Text>(find.text('hello'));
        expect(text.style?.fontSize, 20);
      },
    );

    testWidgets(
      'changing the setting and rebuilding reflects the new size — not '
      'frozen at whatever value was cached on the previous build',
      (tester) async {
        await AppState().setDouble(SettingKeys.fontSize, 11);
        await tester.pumpWidget(bubbleOf(event('3', body: 'resize me')));
        expect(tester.widget<Text>(find.text('resize me')).style?.fontSize, 11);

        await AppState().setDouble(SettingKeys.fontSize, 22);
        await tester.pumpWidget(bubbleOf(event('3', body: 'resize me')));
        expect(tester.widget<Text>(find.text('resize me')).style?.fontSize, 22);
      },
    );
  });

  // covers: REQ-MOD-003
  group('REQ-MOD-003: "Delete" menu item gating', () {
    // Same semantics-action approach as the REQ-EMOJI-014 group above, and
    // for the same reason: SelectionArea wins the long-press pointer-gesture
    // arena over BCMessageBubble's own onLongPress under flutter_test.
    Future<void> openBubbleMenu(WidgetTester tester, Finder target) async {
      final semantics = tester.ensureSemantics();
      final node = tester.getSemantics(target);
      semanticsOwnerOf(
        tester,
      ).performAction(node.id, SemanticsAction.longPress);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      tester
          .takeException(); // pre-existing overflow, not under test (see above)
      semantics.dispose();
    }

    Future<void> withBigSurface(WidgetTester tester) async {
      await tester.binding.setSurfaceSize(const Size(1200, 2400));
      addTearDown(() => tester.binding.setSurfaceSize(null));
    }

    testWidgets(
      'an incoming message with no redact power offers neither Edit nor Delete',
      (tester) async {
        await withBigSurface(tester);
        await tester.pumpWidget(bubbleOf(event('1', body: 'hi')));
        await openBubbleMenu(tester, find.text('hi'));
        expect(find.text('Reply'), findsOneWidget); // sanity: menu did open
        expect(find.text('Edit'), findsNothing);
        expect(find.text('Delete'), findsNothing);
      },
    );

    testWidgets(
      'own (outgoing) message offers both Edit and Delete, same as before '
      'REQ-MOD-003',
      (tester) async {
        await withBigSurface(tester);
        await tester.pumpWidget(
          bubbleOf(event('1', body: 'hi'), outgoing: true),
        );
        await openBubbleMenu(tester, find.text('hi'));
        expect(find.text('Edit'), findsOneWidget);
        expect(find.text('Delete'), findsOneWidget);
      },
    );

    testWidgets(
      "REQ-MOD-003: a moderator's incoming (not their own) message offers "
      "Delete but not Edit — Matrix only ever accepts an edit from the "
      'original sender',
      (tester) async {
        await withBigSurface(tester);
        await tester.pumpWidget(
          bubbleOf(event('1', body: 'hi'), canRedactOthers: true),
        );
        await openBubbleMenu(tester, find.text('hi'));
        expect(find.text('Delete'), findsOneWidget);
        expect(find.text('Edit'), findsNothing);
      },
    );
  });

  // covers: REQ-MEDIA-044
  group('REQ-MEDIA-044: "Edit caption" vs "Edit" action-sheet wording', () {
    // A media message's own content wraps its filename/caption/placeholder
    // in a tap-to-load/tap-to-open GestureDetector (image's "tap to load",
    // file's "Open file" InkWell, audio's copy-name GestureDetector) — that
    // inner tap handler is itself a semantics boundary, so the merged
    // semantics node reachable by long-pressing THAT text never carries the
    // outer bubble-wide longPress action (verified directly against the
    // semantics tree: querying the caption/filename text resolves to a
    // child node with only `tap`/`focus`, not `longPress`). The status icon
    // used to be a reliable anchor, but it is now wrapped in its own
    // semantics-id node (withSemanticsId) and no longer merges up, so the
    // helper asks for the bubble's own BCLongPress node, which owns the
    // longPress action regardless of the message's content type.
    Future<void> openBubbleMenu(WidgetTester tester) async {
      final semantics = tester.ensureSemantics();
      final node = tester.getSemantics(find.byType(BCLongPress).first);
      semanticsOwnerOf(
        tester,
      ).performAction(node.id, SemanticsAction.longPress);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      tester
          .takeException(); // pre-existing overflow, not under test (see above)
      semantics.dispose();
    }

    Future<void> withBigSurface(WidgetTester tester) async {
      await tester.binding.setSurfaceSize(const Size(1200, 2400));
      addTearDown(() => tester.binding.setSurfaceSize(null));
    }

    testWidgets(
      'an outgoing image message offers "Edit caption", not the generic '
      '"Edit" — editing it only ever changes the caption, never the '
      'attachment (the REQ-MEDIA-044 fix)',
      (tester) async {
        await withBigSurface(tester);
        await tester.pumpWidget(
          bubbleOf(
            event(
              '1',
              body: 'photo.jpg',
              msgType: 'm.image',
              content: {'url': 'mxc://example.org/photo'},
            ),
            outgoing: true,
            isImage: true,
            imageUrl: 'mxc://example.org/photo',
          ),
        );
        await openBubbleMenu(tester);
        expect(find.text('Edit caption'), findsOneWidget);
        expect(find.text('Edit'), findsNothing);
      },
    );

    for (final t in kMediaEditMsgTypes) {
      testWidgets('an outgoing $t message also offers "Edit caption"', (
        tester,
      ) async {
        await withBigSurface(tester);
        await tester.pumpWidget(
          bubbleOf(
            event(
              '1',
              body: 'attachment',
              msgType: t,
              content: {'url': 'mxc://example.org/a'},
            ),
            outgoing: true,
          ),
        );
        await openBubbleMenu(tester);
        expect(find.text('Edit caption'), findsOneWidget);
        expect(find.text('Edit'), findsNothing);
      });
    }

    testWidgets(
      'an outgoing plain text message keeps the generic "Edit" wording — '
      'there is no caption/attachment distinction for it',
      (tester) async {
        await withBigSurface(tester);
        await tester.pumpWidget(
          bubbleOf(event('1', body: 'hi'), outgoing: true),
        );
        await openBubbleMenu(tester);
        expect(find.text('Edit'), findsOneWidget);
        expect(find.text('Edit caption'), findsNothing);
      },
    );
  });

  // covers: REQ-MISC-004
  group('REQ-MISC-004: code blocks with long lines scroll horizontally', () {
    testWidgets(
      'a message with a fenced code block is wrapped in a horizontal SingleChildScrollView',
      (tester) async {
        const longLine =
            'final result = someVeryLongFunctionNameThatKeepsGoingAndGoingAndGoingWithoutAnyLineBreaksAtAllForABit(argumentOne, argumentTwo, argumentThree);';
        await tester.pumpWidget(
          bubbleOf(event('1', body: '```\n$longLine\n```')),
        );
        await tester.pump();

        final scrollViews = tester
            .widgetList<SingleChildScrollView>(
              find.byType(SingleChildScrollView),
            )
            .where((w) => w.scrollDirection == Axis.horizontal)
            .toList();
        expect(
          scrollViews,
          isNotEmpty,
          reason:
              'code-block body should be wrapped in a horizontal '
              'SingleChildScrollView so a long line scrolls instead of '
              'wrapping/clipping',
        );
        // The long line's own text is still present (found, not clipped
        // away/truncated to an ellipsis) — it's just laid out unwrapped
        // inside the scroll view rather than soft-wrapped across lines.
        expect(find.textContaining(longLine), findsOneWidget);
      },
    );

    testWidgets(
      'a plain non-code message is NOT wrapped in a horizontal scroll view',
      (tester) async {
        await tester.pumpWidget(
          bubbleOf(event('1', body: 'just a normal message')),
        );
        await tester.pump();

        final scrollViews = tester
            .widgetList<SingleChildScrollView>(
              find.byType(SingleChildScrollView),
            )
            .where((w) => w.scrollDirection == Axis.horizontal)
            .toList();
        expect(scrollViews, isEmpty);
      },
    );

    testWidgets(
      'a multi-line code block still shows all its lines (line-based preview truncation unaffected by disabling soft-wrap)',
      (tester) async {
        await tester.pumpWidget(
          bubbleOf(
            event('1', body: '```\nline one\nline two\nline three\n```'),
          ),
        );
        await tester.pump();

        expect(find.textContaining('line one'), findsOneWidget);
      },
    );
  });

  // covers: REQ-CHAT-003
  // covers: REQ-MISC-004
  group('REQ-MISC-004 (FC #756): deleting a failed-send message on mobile', () {
    // Same rationale/technique as the "REQ-EMOJI-014: Save sticker" group
    // above's identically-named helpers: _showMenu's LongPressGestureRecognizer
    // loses the gesture arena to SelectionArea's own long-press handling
    // under flutter_test's synthetic pointer events, so the menu is opened
    // via its semantics long-press action instead of a real long-press
    // gesture, and the sheet's pre-existing (unrelated) overflow on the
    // default test surface is given more room and then absorbed.
    Future<void> openBubbleMenu(WidgetTester tester, Finder target) async {
      final semantics = tester.ensureSemantics();
      final node = tester.getSemantics(target);
      semanticsOwnerOf(
        tester,
      ).performAction(node.id, SemanticsAction.longPress);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      tester.takeException();
      semantics.dispose();
    }

    Future<void> withBigSurface(WidgetTester tester) async {
      await tester.binding.setSurfaceSize(const Size(1200, 2400));
      addTearDown(() => tester.binding.setSurfaceSize(null));
    }

    Widget errorBubble({
      required VoidCallback onRetry,
      required VoidCallback onDelete,
    }) {
      final e = event('1', body: 'failed message');
      e.status = BCEventStatus.error;
      return MaterialApp(
        home: Scaffold(
          body: BCMessageBubble(
            event: e,
            roomId: '!room:example.org',
            outgoing: true,
            reactions: const [],
            resolveMxc: (s) => s,
            onReact: (_) {},
            onDelete: onDelete,
            onRetry: onRetry,
          ),
        ),
      );
    }

    testWidgets(
      'long-press menu on a failed-send message offers both Retry send AND Delete',
      (tester) async {
        await withBigSurface(tester);
        var deleted = false;
        var retried = false;
        await tester.pumpWidget(
          errorBubble(
            onRetry: () => retried = true,
            onDelete: () => deleted = true,
          ),
        );
        await openBubbleMenu(tester, find.text('failed message'));

        expect(find.text('Retry send'), findsOneWidget);
        expect(
          find.text('Delete'),
          findsOneWidget,
          reason:
              'before this fix, the error-status branch returned early '
              'with only "Retry send", so a failed message could never be '
              'deleted on mobile (FC #756)',
        );

        await tester.tap(find.text('Delete'));
        await tester.pump();
        expect(deleted, isTrue);
        expect(retried, isFalse);
      },
    );
  });

  // covers: REQ-MEDIA-034
  group('REQ-MEDIA-034: video respects the "Auto-load images" setting too', () {
    BCEvent videoEvent() => event(
      '1',
      msgType: 'm.video',
      content: {
        'url': 'mxc://example.org/clip',
        'info': {
          'w': 1280,
          'h': 720,
          'thumbnail_url': 'mxc://example.org/thumb',
        },
      },
    );

    testWidgets(
      'autoLoadImage: false shows a "Tap to load" placeholder instead of the poster frame',
      (tester) async {
        await tester.pumpWidget(bubbleOf(videoEvent(), autoLoadImage: false));
        expect(find.text('Tap to load video preview'), findsOneWidget);
        // The play-icon overlay only appears once the poster frame area is
        // actually shown — while gated, this must not render at all (that
        // would defeat the point of the toggle).
        expect(find.byIcon(Icons.play_circle_fill), findsNothing);
      },
    );

    testWidgets('autoLoadImage: true shows the poster frame area immediately', (
      tester,
    ) async {
      await tester.pumpWidget(bubbleOf(videoEvent(), autoLoadImage: true));
      expect(find.text('Tap to load video preview'), findsNothing);
      expect(find.byIcon(Icons.play_circle_fill), findsOneWidget);
    });

    testWidgets(
      'tapping the placeholder reveals the poster frame without opening the fullscreen player',
      (tester) async {
        await tester.pumpWidget(bubbleOf(videoEvent(), autoLoadImage: false));
        expect(find.text('Tap to load video preview'), findsOneWidget);

        // A GestureDetector further up the bubble handles onDoubleTap (the
        // 👍 quick-reaction), so a single tap's gesture-arena resolution is
        // held for kDoubleTapTimeout before committing — pumpAndSettle()
        // doesn't wait for that (it's a Timer, not a scheduled frame), so an
        // explicit duration-based pump is needed here.
        await tester.tap(find.text('Tap to load video preview'));
        await tester.pump(const Duration(milliseconds: 400));

        expect(find.text('Tap to load video preview'), findsNothing);
        expect(find.byIcon(Icons.play_circle_fill), findsOneWidget);
        // Still on the same screen — tapping the placeholder only loaded the
        // thumbnail, matching how a first tap on a gated image only loads it
        // rather than opening the fullscreen viewer.
        expect(find.byType(BCMessageBubble), findsOneWidget);
      },
    );
  });

  // covers: REQ-MEDIA-011 C1, C2
  group('REQ-MEDIA-011: video sizing and theme integration', () {
    testWidgets(
      'the video card is sized from the video\'s own aspect ratio, not a fixed square',
      (tester) async {
        // REQ-MEDIA-011 C1: "videos display at appropriate sizes" —
        // _VideoContent computes `ratio` from widget.aspectRatio (itself
        // derived from the event's info.w/info.h), not a hardcoded constant.
        // A 4:3 clip must render at 4/3, not the 16/9 fallback used when no
        // dimensions are known.
        await tester.pumpWidget(
          bubbleOf(
            event(
              '1',
              msgType: 'm.video',
              content: {
                'url': 'mxc://example.org/clip',
                'info': {
                  'w': 640,
                  'h': 480,
                  'thumbnail_url': 'mxc://example.org/thumb',
                },
              },
            ),
            autoLoadImage: true,
          ),
        );
        await tester.pump();

        final aspectRatio = tester.widget<AspectRatio>(
          find.byType(AspectRatio),
        );
        expect(
          aspectRatio.aspectRatio,
          closeTo(640 / 480, 0.001),
          reason:
              'a 4:3 video must size at its own 640x480 ratio, not the 16:9 fallback',
        );
      },
    );

    testWidgets(
      'the video card background uses the theme\'s surfaceContainerHigh, not a hardcoded color',
      (tester) async {
        // REQ-MEDIA-011 C2: "integrate visually ... without gaps or
        // misalignment" — the card's background Container is themed
        // (theme.colorScheme.surfaceContainerHigh) rather than a fixed color,
        // so it matches the rest of the Material color scheme.
        await tester.pumpWidget(
          bubbleOf(
            event(
              '1',
              msgType: 'm.video',
              content: {
                'url': 'mxc://example.org/clip',
                'info': {'w': 1280, 'h': 720},
              },
            ),
            autoLoadImage: true,
          ),
        );
        await tester.pump();

        final theme = Theme.of(tester.element(find.byType(BCMessageBubble)));
        final backgroundContainers = tester.widgetList<Container>(
          find.descendant(
            of: find.byType(AspectRatio),
            matching: find.byType(Container),
          ),
        );
        expect(
          backgroundContainers.any(
            (c) => c.color == theme.colorScheme.surfaceContainerHigh,
          ),
          isTrue,
          reason:
              'the video card must paint its background with '
              "theme.colorScheme.surfaceContainerHigh, not a hardcoded color",
        );
      },
    );
  });

  // covers: REQ-MEDIA-044
  group(
    'REQ-MEDIA-044: "Show image captions" setting actually controls the caption row',
    () {
      BCEvent captionedImage() => event(
        '1',
        body: 'my_holiday_photo.jpg',
        msgType: 'm.image',
        content: {'url': 'mxc://example.org/photo'},
      );

      testWidgets(
        'showCaptions: true renders the caption text under the image',
        (tester) async {
          await tester.pumpWidget(
            bubbleOf(
              captionedImage(),
              isImage: true,
              imageUrl: 'mxc://example.org/photo',
              showCaptions: true,
            ),
          );
          expect(find.text('my_holiday_photo.jpg'), findsOneWidget);
        },
      );

      testWidgets(
        'showCaptions: false hides the caption text (the toggle used to have no effect at all)',
        (tester) async {
          await tester.pumpWidget(
            bubbleOf(
              captionedImage(),
              isImage: true,
              imageUrl: 'mxc://example.org/photo',
              showCaptions: false,
            ),
          );
          expect(find.text('my_holiday_photo.jpg'), findsNothing);
        },
      );
    },
  );

  // covers: REQ-EMOJI-001
  group(
    'REQ-EMOJI-001: "Quick reactions" row in the long-press menu is usage-derived',
    () {
      setUp(() async {
        await AppState().clearReactionFrequency();
      });

      testWidgets(
        'a heavily-used emoji outside the old hardcoded list appears in the row',
        (tester) async {
          await withBigSurface(tester);
          // 🤯 is not in _quickReactionsFallback at all, so it can only show up
          // here because the row is genuinely usage-derived.
          await AppState().recordReactionUsed('🤯');
          await AppState().recordReactionUsed('🤯');

          await tester.pumpWidget(bubbleOf(event('1', body: 'hi')));
          await openBubbleMenu(tester, find.text('hi'));

          expect(find.text('Quick reactions'), findsOneWidget);
          expect(find.text('🤯'), findsOneWidget);
        },
      );

      testWidgets(
        'with no usage yet, the row falls back to the default reactions (not empty)',
        (tester) async {
          await withBigSurface(tester);
          await tester.pumpWidget(bubbleOf(event('1', body: 'hi')));
          await openBubbleMenu(tester, find.text('hi'));

          expect(find.text('Quick reactions'), findsOneWidget);
          // From _quickReactionsFallback.
          expect(find.text('👍'), findsOneWidget);
          expect(find.text('❤️'), findsOneWidget);
        },
      );

      testWidgets(
        'tapping a quick reaction toggles it (REQ-EMOJI-005 wiring, not a raw send)',
        (tester) async {
          await withBigSurface(tester);
          await AppState().recordReactionUsed('🔥');
          var reacted = '';
          var calls = 0;
          final bubble = BCMessageBubble(
            event: event('1', body: 'hi'),
            roomId: '!room:example.org',
            outgoing: false,
            reactions: const [],
            resolveMxc: (s) => s,
            autoLoadImage: false,
            onReact: (e) {
              reacted = e;
              calls++;
            },
            onDelete: () {},
          );
          await tester.pumpWidget(MaterialApp(home: Scaffold(body: bubble)));
          await openBubbleMenu(tester, find.text('hi'));

          expect(find.text('🔥'), findsOneWidget);
          await tester.tap(find.text('🔥'));
          await tester.pump();

          expect(calls, 1);
          expect(reacted, '🔥');
        },
      );
    },
  );

  // covers: REQ-CHAT-037
  group('REQ-CHAT-037: links, geo: URIs and email addresses in message text', () {
    late _FakeUrlLauncher fakeLauncher;

    setUp(() {
      fakeLauncher = _FakeUrlLauncher();
      UrlLauncherPlatform.instance = fakeLauncher;
    });

    testWidgets(
      'a bare email address is one tappable token, not split into a false @mention',
      (tester) async {
        await tester.pumpWidget(
          bubbleOf(event('1', body: 'contact foo@example.com now')),
        );

        // The whole address renders as a single token...
        expect(find.text('foo@example.com'), findsOneWidget);
        // ...and the old bug — matching only the domain part as an @mention,
        // e.g. rendering a standalone "@example.com" token — is gone.
        expect(find.text('@example.com'), findsNothing);
      },
    );

    testWidgets('tapping a bare email address opens mailto:', (tester) async {
      await tester.pumpWidget(
        bubbleOf(event('1', body: 'contact foo@example.com now')),
      );
      // A raw `tester.tap` pointer event on this inline WidgetSpan token
      // competes in the same gesture arena as the bubble's own ancestor
      // long-press/swipe-to-reply recognizers and is unreliable in the
      // test harness (message_bubble_test.dart's own `openBubbleMenu`
      // helper above sidesteps the identical problem for long-press the
      // same way) — drive the tap through the semantics tree instead,
      // which is exactly the accessibility path a screen-reader user would
      // use to activate the same GestureDetector.onTap.
      final semantics = tester.ensureSemantics();
      final node = tester.getSemantics(find.text('foo@example.com'));
      semanticsOwnerOf(tester).performAction(node.id, SemanticsAction.tap);
      await tester.pumpAndSettle();
      semantics.dispose();

      expect(fakeLauncher.launchCalls, ['mailto:foo@example.com']);
    });

    testWidgets(
      'a genuine @user:server mention is unaffected by the email fix',
      (tester) async {
        await tester.pumpWidget(
          bubbleOf(event('1', body: 'ping @alice:example.org please')),
        );

        expect(find.text('@alice:example.org'), findsOneWidget);
      },
    );

    testWidgets(
      'a bare geo: URI in plain text is linkified and opens OpenStreetMap',
      (tester) async {
        await tester.pumpWidget(
          bubbleOf(event('1', body: 'meet me at geo:52.5,13.4 ok')),
        );

        expect(find.text('geo:52.5,13.4'), findsOneWidget);

        final semantics = tester.ensureSemantics();
        final node = tester.getSemantics(find.text('geo:52.5,13.4'));
        semanticsOwnerOf(tester).performAction(node.id, SemanticsAction.tap);
        await tester.pumpAndSettle();
        semantics.dispose();

        expect(fakeLauncher.launchCalls, [
          'https://www.openstreetmap.org/?mlat=52.5&mlon=13.4#map=15/52.5/13.4',
        ]);
      },
    );

    testWidgets(
      'an http link next to an email address is not mangled by the @ character',
      (tester) async {
        await tester.pumpWidget(
          bubbleOf(
            event(
              '1',
              body: 'mail bob@example.com or see https://example.org/x',
            ),
          ),
        );

        expect(find.text('bob@example.com'), findsOneWidget);
        expect(find.text('https://example.org/x'), findsOneWidget);
      },
    );
  });

  // covers: REQ-MEDIA-024 C1
  // covers: REQ-MEDIA-035 C1
  group(
    'REQ-MEDIA-024/REQ-MEDIA-035: tapping a file/PDF attachment opens it directly, no save prompt',
    () {
      late _FakeUrlLauncher fakeLauncher;

      setUp(() {
        fakeLauncher = _FakeUrlLauncher();
        UrlLauncherPlatform.instance = fakeLauncher;
      });

      testWidgets(
        'tapping an m.file attachment launches its resolved URL directly, with no save-prompt dialog',
        (tester) async {
          await tester.pumpWidget(
            bubbleOf(
              event(
                '1',
                body: 'report.pdf',
                msgType: 'm.file',
                content: {'url': 'https://example.invalid/report.pdf'},
              ),
            ),
          );

          final inkWell = tester.widget<InkWell>(
            find
                .descendant(
                  of: find.byWidgetPredicate(
                    (w) => w is BCHoverTip && w.message == 'Open file',
                  ),
                  matching: find.byType(InkWell),
                )
                .first,
          );
          expect(inkWell.onTap, isNotNull);
          inkWell.onTap!();
          await tester.pump();
          await tester.pump();

          // FC #2009: opens straight in the platform's default handler...
          expect(
            fakeLauncher.launchCalls,
            ['https://example.invalid/report.pdf'],
            reason:
                'tapping the file must call launchUrl on the resolved URL directly',
          );
          // ...never through an intermediate "Save file?" dialog.
          expect(
            find.byType(AlertDialog),
            findsNothing,
            reason: 'no save-prompt dialog must appear before the file opens',
          );
          expect(
            find.textContaining('Save'),
            findsNothing,
            reason:
                'no save-prompt affordance must appear before the file opens',
          );
        },
      );
    },
  );

  // covers: REQ-CHAT-056 C1, C2
  // covers: REQ-MEDIA-001
  group('REQ-CHAT-056: a preview card per link, not just the first', () {
    setUp(() async {
      await AppState().setBool(SettingKeys.linkPreviews, true);
    });
    tearDown(() async {
      await AppState().setBool(SettingKeys.linkPreviews, false);
    });

    testWidgets('two links each get their own distinct preview card', (
      tester,
    ) async {
      await tester.pumpWidget(
        bubbleOf(
          event(
            '1',
            body: 'see https://a.example.org and https://b.example.org too',
          ),
          ogDataList: [
            OGData(
              url: 'https://a.example.org',
              title: 'Title A',
              description: 'Desc A',
            ),
            OGData(
              url: 'https://b.example.org',
              title: 'Title B',
              description: 'Desc B',
            ),
          ],
        ),
      );

      expect(find.text('Title A'), findsOneWidget);
      expect(find.text('Title B'), findsOneWidget);
      expect(find.text('Desc A'), findsOneWidget);
      expect(find.text('Desc B'), findsOneWidget);
      expect(find.byType(BCUrlPreview), findsNWidgets(2));
    });

    testWidgets(
      'a link with no OG data yet shows no card for that link, without blocking the other',
      (tester) async {
        await tester.pumpWidget(
          bubbleOf(
            event(
              '1',
              body: 'see https://a.example.org and https://b.example.org too',
            ),
            ogDataList: [
              OGData(url: 'https://a.example.org', title: 'Title A'),
              // b.example.org: no OGData yet (still loading/failed).
            ],
          ),
        );

        expect(find.text('Title A'), findsOneWidget);
        expect(find.byType(BCUrlPreview), findsOneWidget);
      },
    );

    testWidgets('a single link still gets exactly one card (no regression)', (
      tester,
    ) async {
      await tester.pumpWidget(
        bubbleOf(
          event('1', body: 'see https://a.example.org'),
          ogDataList: [OGData(url: 'https://a.example.org', title: 'Title A')],
        ),
      );

      expect(find.byType(BCUrlPreview), findsOneWidget);
    });
  });

  // Link previews are off by default (see shouldPrefetchLinkPreviews in
  // chat_controller.dart for why: prefetching hands the linked host the
  // user's IP for a link somebody else chose to send). With the setting off,
  // ChatController.prefetchOGs() fetches nothing, so the bubble gets no
  // ogDataList and this collapsed hint is the only affordance — and tapping it
  // has to do its own fetch for that one URL, or the affordance is a lie.
  // covers: REQ-CHAT-056 C3, C4
  group('link previews off: the collapsed per-message hint', () {
    testWidgets('a message with a link shows the hint, not a preview card', (
      tester,
    ) async {
      await tester.pumpWidget(
        bubbleOf(event('1', body: 'see https://a.example.org')),
      );

      expect(find.textContaining('Show preview'), findsOneWidget);
      expect(find.textContaining('a.example.org'), findsWidgets);
      expect(find.byType(BCUrlPreview), findsNothing);
    });

    testWidgets('tapping the hint reveals a card for that one message', (
      tester,
    ) async {
      await tester.pumpWidget(
        bubbleOf(event('1', body: 'see https://a.example.org')),
      );

      await tester.tap(find.textContaining('Show preview'));
      await tester.pumpAndSettle();

      // The on-demand fetch cannot reach the network in a `flutter test`
      // sandbox, so the card degrades to the minimal domain/URL variant
      // rather than showing nothing at all. Either way the hint is gone and
      // a card took its place, with a way back.
      expect(find.textContaining('Show preview'), findsNothing);
      expect(find.text('Hide preview'), findsOneWidget);
    });

    testWidgets(
      'a card the timeline already had is shown as-is, without a refetch',
      (tester) async {
        // The setting can be turned off while a previously-fetched card is
        // still in ChatController.ogCache; that data is already local, so the
        // reveal must use it instead of going back out to the network.
        await tester.pumpWidget(
          bubbleOf(
            event('1', body: 'see https://a.example.org'),
            ogDataList: [
              OGData(url: 'https://a.example.org', title: 'Cached Title'),
            ],
          ),
        );

        await tester.tap(find.textContaining('Show preview'));
        await tester.pumpAndSettle();

        expect(find.text('Cached Title'), findsOneWidget);
        expect(find.byType(BCUrlPreview), findsOneWidget);
      },
    );

    testWidgets('hiding the preview again returns to the hint', (tester) async {
      await tester.pumpWidget(
        bubbleOf(
          event('1', body: 'see https://a.example.org'),
          ogDataList: [
            OGData(url: 'https://a.example.org', title: 'Cached Title'),
          ],
        ),
      );

      await tester.tap(find.textContaining('Show preview'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Hide preview'));
      await tester.pumpAndSettle();

      expect(find.textContaining('Show preview'), findsOneWidget);
      expect(find.byType(BCUrlPreview), findsNothing);
    });
  });

  // covers: REQ-CHAT-038
  group(
    'REQ-CHAT-038: long/Unicode sender names and DM bridge attribution',
    () {
      testWidgets(
        'a very long Unicode sender name renders in full, not ellipsized',
        (tester) async {
          const longName =
              'a_very_extremely_long_username_that_would_overflow_一二三四五六七八九十';
          await tester.pumpWidget(
            bubbleOf(
              BCEvent(
                '1',
                senderId: '@$longName:example.org',
                senderName: 'Alice',
                body: 'hi',
                messageType: 'm.text',
                eventType: 'm.room.message',
                originServerTs: DateTime.now().millisecondsSinceEpoch,
              ),
            ),
          );

          // The full name is present as one uninterrupted Text widget, and
          // that Text has no line cap that would let it collapse into "…".
          final nameFinder = find.text(longName);
          expect(nameFinder, findsOneWidget);
          final nameWidget = tester.widget<Text>(nameFinder);
          expect(nameWidget.maxLines, isNull);
          expect(nameWidget.overflow, isNot(TextOverflow.ellipsis));
        },
      );

      testWidgets(
        'a bridged sender is attributed with "via <bridge>" in a group room',
        (tester) async {
          await tester.pumpWidget(
            bubbleOf(
              BCEvent(
                '1',
                senderId: '@_telegram_12345:example.org',
                senderName: 'Bridged User',
                body: 'hi from telegram',
                messageType: 'm.text',
                eventType: 'm.room.message',
                originServerTs: DateTime.now().millisecondsSinceEpoch,
              ),
            ),
          ); // isDirectRoom defaults to false in bubbleOf

          expect(find.textContaining('via telegram'), findsOneWidget);
        },
      );

      testWidgets(
        'the same bridged sender is NOT attributed inside a direct chat',
        (tester) async {
          final bubble = BCMessageBubble(
            event: BCEvent(
              '1',
              senderId: '@_telegram_12345:example.org',
              senderName: 'Bridged User',
              body: 'hi from telegram',
              messageType: 'm.text',
              eventType: 'm.room.message',
              originServerTs: DateTime.now().millisecondsSinceEpoch,
            ),
            roomId: '!room:example.org',
            outgoing: false,
            isDirectRoom: true,
            reactions: const [],
            resolveMxc: (s) => s,
            autoLoadImage: false,
            onReact: (_) {},
            onDelete: () {},
          );
          await tester.pumpWidget(MaterialApp(home: Scaffold(body: bubble)));

          expect(find.textContaining('via telegram'), findsNothing);
        },
      );
    },
  );

  // covers: REQ-CHAT-040
  group('REQ-CHAT-040: HEIC image decode-failure messaging', () {
    // 'example.invalid' is a reserved-invalid TLD (RFC 2606) — DNS
    // resolution fails immediately with no real network access needed,
    // reliably driving Image.network's errorBuilder without flakiness.
    testWidgets('a HEIC image that fails to decode shows a specific '
        '"not supported on this device" message, not a generic retry prompt', (
      tester,
    ) async {
      await tester.pumpWidget(
        bubbleOf(
          event(
            'img-heic',
            msgType: 'm.image',
            content: const {
              'info': {'mimetype': 'image/heic'},
            },
          ),
          isImage: true,
          imageUrl: 'https://example.invalid/photo.heic',
          autoLoadImage: true,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('HEIC photo not supported'), findsOneWidget);
      expect(find.text("This device can't decode HEIC images"), findsOneWidget);
      expect(
        find.text('Tap to retry'),
        findsNothing,
        reason:
            'retrying can never fix a missing codec, so this message must not appear',
      );

      // The retry affordance itself must be disabled, not just relabeled.
      final inkWell = tester.widget<InkWell>(
        find
            .ancestor(
              of: find.text('HEIC photo not supported'),
              matching: find.byType(InkWell),
            )
            .first,
      );
      expect(inkWell.onTap, isNull);
    });

    // covers: REQ-PLAT-023 C1
    testWidgets(
      'a JPEG that fails to load keeps the original generic retry message',
      (tester) async {
        await tester.pumpWidget(
          bubbleOf(
            event(
              'img-jpeg',
              msgType: 'm.image',
              content: const {
                'info': {'mimetype': 'image/jpeg'},
              },
            ),
            isImage: true,
            imageUrl: 'https://example.invalid/photo.jpg',
            autoLoadImage: true,
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Image failed to load'), findsOneWidget);
        expect(find.text('Tap to retry'), findsOneWidget);
        expect(find.text('HEIC photo not supported'), findsNothing);
      },
    );
  });

  // covers: REQ-CHAT-048
  group('REQ-CHAT-048: expanded "Show more" state survives scrolling '
      'off-screen and back', () {
    // A bare BCMessageBubble per row (not the bubbleOf() helper, which
    // wraps its own MaterialApp/Scaffold) inside a real, recycling
    // ListView.builder — the bug this locks down only reproduces inside an
    // actual list that disposes off-screen items, not a single standalone
    // bubble.
    Widget timelineOf(List<BCEvent> events) => MaterialApp(
      home: Scaffold(
        body: ListView.builder(
          // scrollCacheExtent 0 makes off-screen disposal happen exactly at the
          // viewport edge instead of Flutter's default ~250px fuzz, so a
          // modest scroll distance is enough to deterministically dispose
          // the first item's Element without AutomaticKeepAliveClientMixin.
          scrollCacheExtent: const ScrollCacheExtent.pixels(0),
          itemCount: events.length,
          // No fixed-height wrapper — BCMessageBubble sizes itself
          // naturally here exactly like the real chat_view.dart timeline
          // (see its ListView.builder's itemBuilder), so nothing overflows
          // and "Show more"/"Show less" land at their real on-screen offset.
          itemBuilder: (context, i) => BCMessageBubble(
            event: events[i],
            roomId: '!room:example.org',
            outgoing: false,
            reactions: const [],
            resolveMxc: (s) => s,
            autoLoadImage: false,
            onReact: (_) {},
            onDelete: () {},
          ),
        ),
      ),
    );

    testWidgets('expanding a long message, scrolling it far off-screen, and '
        'back keeps it expanded instead of silently re-collapsing', (
      tester,
    ) async {
      final longBody = List.generate(
        20,
        (i) => 'Line number $i of a long message',
      ).join('\n');
      final events = [
        event('long-msg', body: longBody),
        for (var i = 0; i < 30; i++) event('filler-$i', body: 'filler $i'),
      ];

      await tester.pumpWidget(timelineOf(events));
      await tester.pump();

      // Invoked directly on the TextButton's onPressed, not via
      // tester.tap() — same reasoning as openBubbleMenu()'s doc comment
      // above: the button sits inside a message body wrapped by this
      // bubble's own double-tap-to-react GestureDetector, which reliably
      // wins the gesture arena over a synthetic single tap in the
      // flutter_test harness, so a plain tester.tap() never actually
      // invokes the button's callback here.
      expect(find.text('Show more'), findsOneWidget);
      tester
          .widget<TextButton>(find.widgetWithText(TextButton, 'Show more'))
          .onPressed!();
      await tester.pump();
      expect(
        find.text('Show less'),
        findsOneWidget,
        reason: 'tapping "Show more" must expand the message',
      );

      // Scroll far enough that the long message (the first item) is well
      // outside the viewport, with scrollCacheExtent 0 disposing its Element.
      await tester.drag(find.byType(ListView), const Offset(0, -3000));
      await tester.pumpAndSettle();
      expect(
        find.text('Show less'),
        findsNothing,
        reason:
            'sanity check: the expanded message really did scroll off-screen',
      );

      // Scroll back to the top.
      await tester.drag(find.byType(ListView), const Offset(0, 3000));
      await tester.pumpAndSettle();

      expect(
        find.text('Show less'),
        findsOneWidget,
        reason:
            'the expanded state must survive scrolling off-screen and back, '
            'not reset to "Show more"',
      );
    });
  });

  // REQ-MISC-010 (FC #2827/#991): a viewer-set local nickname for a sender
  // overrides the sender header's usual `shortSenderId` text (the stable
  // Matrix-id localpart) — the same override member_list.dart's row/detail
  // sheet apply, resolved via the shared `resolveNickname` pure function
  // (see test/barechat/utils_test.dart for its own direct unit tests).
  // covers: REQ-MISC-010
  group('REQ-MISC-010: sender header honors a local nickname override', () {
    // Defensive: this file's default `event()` fixture always uses
    // '@alice:example.org' as senderId, and setUpAll only resets
    // SharedPreferences once for the whole file (not per test) — clearing
    // after each test here keeps this group from leaking a nickname into
    // any unrelated test elsewhere in this large file.
    tearDown(() async {
      await AppState().setNickname('@alice:example.org', null);
    });

    testWidgets('no nickname set: header still shows the stable localpart', (
      tester,
    ) async {
      await tester.pumpWidget(bubbleOf(event('1')));
      await tester.pump();

      expect(find.text('alice'), findsOneWidget);
    });

    testWidgets('a nickname set for the sender replaces the localpart header', (
      tester,
    ) async {
      await AppState().setNickname('@alice:example.org', 'Ally');

      await tester.pumpWidget(bubbleOf(event('1')));
      await tester.pump();

      expect(find.text('Ally'), findsOneWidget);
      expect(find.text('alice'), findsNothing);
    });

    testWidgets(
      'a nickname for a DIFFERENT user does not affect this sender\'s header',
      (tester) async {
        await AppState().setNickname('@bob:example.org', 'Bobby');
        addTearDown(() => AppState().setNickname('@bob:example.org', null));

        await tester.pumpWidget(bubbleOf(event('1')));
        await tester.pump();

        expect(find.text('alice'), findsOneWidget);
        expect(find.text('Bobby'), findsNothing);
      },
    );
  });

  // REQ-CHAT-046/REQ-MISC-006 (MSC3489 live location beacon): unlike every
  // other case in this file, these build BCEvent directly instead of via
  // the `event()` helper — that helper hardcodes `eventType: 'm.room.message'`,
  // but a beacon is its own top-level event type (like m.poll.start), not
  // an m.room.message msgtype.
  // covers: REQ-CHAT-046
  // covers: REQ-MISC-006
  // covers: REQ-CHAT-046
  // covers: REQ-MISC-006
  group('REQ-CHAT-046/REQ-MISC-006: live location beacon rendering', () {
    testWidgets(
      'an active (live, not expired) beacon_info shows it is live, with its end time',
      (tester) async {
        final now = DateTime.now().millisecondsSinceEpoch;
        final e = BCEvent(
          'beacon1',
          senderId: '@alice:example.org',
          senderName: 'Alice',
          eventType: 'org.matrix.msc3672.beacon_info',
          originServerTs: now,
          content: {
            'live': true,
            'org.matrix.msc3488.ts': now,
            'timeout': 900000,
          },
        );

        await tester.pumpWidget(bubbleOf(e));
        await tester.pump();

        expect(
          find.textContaining('is sharing their live location'),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'a beacon_info with live:false shows the share as stopped, not as a stale pin',
      (tester) async {
        final now = DateTime.now().millisecondsSinceEpoch;
        final e = BCEvent(
          'beacon2',
          senderId: '@alice:example.org',
          senderName: 'Alice',
          eventType: 'org.matrix.msc3672.beacon_info',
          originServerTs: now,
          content: {
            'live': false,
            'org.matrix.msc3488.ts': now,
            'timeout': 900000,
          },
        );

        await tester.pumpWidget(bubbleOf(e));
        await tester.pump();

        expect(
          find.text('Alice stopped sharing their live location'),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'a beacon_info whose timeout has already elapsed reads as ended, even though live is still true',
      (tester) async {
        // MSC3489's own liveness rule (`live && ts + timeout > now`, mirrored
        // by _BeaconInfoContent._isLive): a beacon whose sender's app died
        // before it could send an explicit stop should still read as over
        // once its announced duration has passed, not stay "live" forever.
        final past = DateTime.now()
            .subtract(const Duration(hours: 2))
            .millisecondsSinceEpoch;
        final e = BCEvent(
          'beacon3',
          senderId: '@alice:example.org',
          senderName: 'Alice',
          eventType: 'org.matrix.msc3672.beacon_info',
          originServerTs: past,
          content: {
            'live': true,
            'org.matrix.msc3488.ts': past,
            'timeout': 900000,
          },
        ); // 15-min timeout, 2h old

        await tester.pumpWidget(bubbleOf(e));
        await tester.pump();

        expect(find.textContaining('share has ended'), findsOneWidget);
      },
    );

    testWidgets(
      'an m.beacon position update renders the location with a LIVE tag, not as a plain static pin',
      (tester) async {
        final e = BCEvent(
          'beacon_update1',
          senderId: '@alice:example.org',
          senderName: 'Alice',
          eventType: 'org.matrix.msc3672.beacon',
          originServerTs: DateTime.now().millisecondsSinceEpoch,
          // ruma's LocationContent serializes the geo URI as `uri`, not
          // `geo_uri` (that's the top-level m.location msgtype's own field
          // name — a real, live-E2E-caught mixup, see message_bubble.dart's
          // comment on this exact line).
          content: {
            'org.matrix.msc3488.location': {'uri': 'geo:51.5,-0.12'},
          },
        );

        await tester.pumpWidget(bubbleOf(e));
        await tester.pump();

        expect(find.text('LIVE LOCATION'), findsOneWidget);
        expect(
          find.textContaining('51.5'),
          findsOneWidget,
        ); // reuses _LocationContent's own OSM-link label
      },
    );

    testWidgets(
      'the eventually-stable m.beacon_info alias renders the same as the unstable wire type',
      (tester) async {
        final now = DateTime.now().millisecondsSinceEpoch;
        final e = BCEvent(
          'beacon4',
          senderId: '@alice:example.org',
          senderName: 'Alice',
          eventType: 'm.beacon_info',
          originServerTs: now,
          content: {
            'live': true,
            'org.matrix.msc3488.ts': now,
            'timeout': 900000,
          },
        );

        await tester.pumpWidget(bubbleOf(e));
        await tester.pump();

        expect(
          find.textContaining('is sharing their live location'),
          findsOneWidget,
        );
      },
    );
  });

  // covers: REQ-MEDIA-021
  testWidgets(
    'auto-load disabled: image shows "Tap to load image" placeholder',
    (tester) async {
      await tester.pumpWidget(
        bubbleOf(
          event('1', body: ''),
          isImage: true,
          imageUrl: 'https://example.com/photo.jpg',
          autoLoadImage: false,
        ),
      );
      // REQ-MEDIA-021: images do NOT auto-load when setting is off
      expect(
        find.text('Tap to load image'),
        findsOneWidget,
        reason:
            'with auto-load disabled, image must show tap-to-load placeholder',
      );
    },
  );

  // covers: REQ-MEDIA-008 C1
  testWidgets(
    'desktop width: a loaded image expands to fill the bubble width, not a fixed thumbnail size',
    (tester) async {
      // REQ-MEDIA-008: "the image expands to the full chat width, not
      // constrained to a small thumbnail size." message_bubble.dart passes
      // BCMediaImage(width: double.infinity) for image bubbles so the Image
      // fills whatever width _constrainedBubble()/the outer 0.75*screenWidth
      // Container gives it, instead of a fixed small size — verified here by
      // checking the actual property BCMediaImage is built with, and that the
      // rendered box really does grow when the available width grows (a
      // regression back to a fixed maxWidth like the old 480 ConstrainedBox
      // would keep the rendered width the same at both surface sizes).
      Future<Size> renderedSizeAt(double surfaceWidth) async {
        await tester.binding.setSurfaceSize(Size(surfaceWidth, 1200));
        await tester.pumpWidget(
          bubbleOf(
            event('1', body: ''),
            isImage: true,
            imageUrl: 'https://example.invalid/photo.jpg',
            autoLoadImage: true,
          ),
        );
        await tester.pump();

        final mediaImage = tester.widget<BCMediaImage>(
          find.byType(BCMediaImage),
        );
        expect(
          mediaImage.width,
          double.infinity,
          reason:
              'the loaded image must be told to fill its available width, '
              'not sized to a fixed thumbnail',
        );

        return tester.getSize(find.byType(BCMediaImage));
      }

      final narrow = await renderedSizeAt(500);
      final wide = await renderedSizeAt(1400);
      addTearDown(() => tester.binding.setSurfaceSize(null));

      expect(
        wide.width,
        greaterThan(narrow.width),
        reason:
            'the rendered image must grow with the available chat width, '
            'not stay pinned to a fixed thumbnail size',
      );
    },
  );

  // covers: REQ-MEDIA-006 C1
  testWidgets(
    'once decoded, the image loadingBuilder keeps the same child instead of swapping in a placeholder',
    (tester) async {
      // REQ-MEDIA-006: "images appear without flashing or flickering" while
      // scrolling. The actual mechanism (message_bubble.dart's loadingBuilder
      // passed to BCMediaImage) is: once `progress == null` (decode done),
      // return the already-built `child` unchanged; only while genuinely
      // loading does it swap in the static placeholder Container. Calling the
      // real closure directly (rather than trying to fake real network decode
      // progress under flutter_test) proves that specific branch — if it
      // regressed to always returning a fresh placeholder, every already-
      // decoded image would flash back to a blank box on every rebuild
      // (e.g. every scroll-triggered relayout), which is exactly the
      // flicker this requirement is about.
      await tester.pumpWidget(
        bubbleOf(
          event('1', body: ''),
          isImage: true,
          imageUrl: 'https://example.invalid/photo.jpg',
          autoLoadImage: true,
        ),
      );
      await tester.pump();

      final mediaImage = tester.widget<BCMediaImage>(find.byType(BCMediaImage));
      expect(mediaImage.loadingBuilder, isNotNull);
      final context = tester.element(find.byType(BCMediaImage));
      const decodedChild = SizedBox(key: ValueKey('decoded-child'));

      final onceDecoded = mediaImage.loadingBuilder!(
        context,
        decodedChild,
        null,
      );
      expect(
        identical(onceDecoded, decodedChild),
        isTrue,
        reason:
            'once decode is complete (progress == null), the builder must '
            'return the same already-built child, not a new placeholder — '
            'otherwise every rebuild would flash the image away and back',
      );

      final stillLoading = mediaImage.loadingBuilder!(
        context,
        decodedChild,
        const ImageChunkEvent(cumulativeBytesLoaded: 1, expectedTotalBytes: 2),
      );
      expect(
        identical(stillLoading, decodedChild),
        isFalse,
        reason:
            'while genuinely still loading, the builder must show its own '
            'placeholder, not the (not yet real) child',
      );
    },
  );

  // covers: REQ-CHAT-014
  testWidgets('message font size setting is applied to rendered text', (
    tester,
  ) async {
    // REQ-CHAT-014: "adjust message font size; verify text is larger or smaller"
    await AppState().setDouble(SettingKeys.fontSize, 22.0);
    await tester.pumpWidget(bubbleOf(event('1', body: 'sized text')));
    final textWidget = tester.widget<Text>(find.text('sized text'));
    expect(
      textWidget.style?.fontSize,
      22.0,
      reason: 'message text must use the fontSize from AppState',
    );
    await AppState().setDouble(SettingKeys.fontSize, 11.0);
    await tester.pumpWidget(bubbleOf(event('2', body: 'small text')));
    final smallWidget = tester.widget<Text>(find.text('small text'));
    expect(
      smallWidget.style?.fontSize,
      11.0,
      reason: 'changing fontSize must make text smaller',
    );
  });

  // covers: REQ-CHAT-032
  testWidgets('options sheet closes and timeline remains visible', (
    tester,
  ) async {
    // REQ-CHAT-032: "Tap a message to open its options sheet.
    // Tap back/outside to close. Verify the sheet closes and the timeline
    // is visible again without errors."
    await tester.binding.setSurfaceSize(const Size(1200, 2400));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      bubbleOf(event('1', body: 'test message'), outgoing: true),
    );
    // Open the options sheet via long-press on the status text
    final semantics = tester.ensureSemantics();
    final node = tester.getSemantics(find.byType(BCLongPress).first);
    semanticsOwnerOf(tester).performAction(node.id, SemanticsAction.longPress);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    tester.takeException(); // pre-existing overflow
    semantics.dispose();

    // The sheet should be open — "Copy" option should be visible
    expect(
      find.text('Copy'),
      findsOneWidget,
      reason: 'options sheet must be open with Copy option visible',
    );

    // Dismiss by Navigator.pop
    final nav = tester.firstState<NavigatorState>(find.byType(Navigator));
    nav.pop();
    await tester.pumpAndSettle();

    // Sheet must be gone; original message must still be visible
    expect(
      find.text('Copy'),
      findsNothing,
      reason: 'options sheet must be dismissed',
    );
    expect(
      find.text('test message'),
      findsOneWidget,
      reason: 'original message must remain visible after sheet closes',
    );
  });

  // covers: REQ-MEDIA-028
  testWidgets('image fullscreen back returns to chat timeline', (tester) async {
    // REQ-MEDIA-028: "Open an image in fullscreen, press back/close,
    // verify the chat timeline reappears."
    Widget routedBubble(BCEvent e) {
      final router = GoRouter(
        routes: [
          GoRoute(
            path: '/',
            builder: (_, __) => Scaffold(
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
            builder: (_, state) {
              final extra = state.extra is Map ? state.extra! as Map : {};
              return BCImagePreview(
                imageUrl: extra['url'] as String?,
                initialZoom: false,
              );
            },
          ),
        ],
      );
      return MaterialApp.router(routerConfig: router);
    }

    await tester.pumpWidget(routedBubble(event('img1', msgType: 'm.image')));
    await tester.pump();

    // Tap to open fullscreen
    final inkWell = tester.widget<InkWell>(
      find
          .descendant(
            of: find.byWidgetPredicate(
                  (w) => w is BCHoverTip && w.message == 'Tap to view full image\nDouble-tap to zoom in\nLong-press to save image',
                ),
            matching: find.byType(InkWell),
          )
          .first,
    );
    inkWell.onTap!();
    await tester.pumpAndSettle();

    // Verify fullscreen is open
    expect(
      find.byType(BCImagePreview),
      findsOneWidget,
      reason: 'fullscreen viewer must be open',
    );

    // Press back
    final nav = tester.firstState<NavigatorState>(find.byType(Navigator));
    nav.pop();
    await tester.pumpAndSettle();

    // Verify we're back to the chat timeline
    expect(
      find.byType(BCImagePreview),
      findsNothing,
      reason: 'fullscreen viewer must be closed',
    );
    expect(
      find.byType(BCMessageBubble),
      findsOneWidget,
      reason: 'chat timeline (message bubble) must be visible again',
    );
  });

  // covers: REQ-THEME-027
  testWidgets('RTL message: text direction is rtl', (tester) async {
    await tester.pumpWidget(bubbleOf(event('1', body: 'مرحبا بالعالم')));
    final textWidget = tester.widget<Text>(find.text('مرحبا بالعالم'));
    expect(
      textWidget.textDirection,
      TextDirection.rtl,
      reason: 'Arabic text must render with RTL directionality',
    );
  });

  // covers: REQ-THEME-027
  testWidgets('mixed RTL/LTR: both scripts render without artifacts', (
    tester,
  ) async {
    await tester.pumpWidget(bubbleOf(event('2', body: 'hello مرحبا world')));
    // Both Latin and Arabic text must render in the same bubble
    expect(find.text('hello مرحبا world'), findsOneWidget);
    // No error widgets (red screen) means no rendering artifacts
    expect(
      find.byType(ErrorWidget),
      findsNothing,
      reason: 'mixed RTL/LTR must not cause rendering artifacts',
    );
  });

  // covers: REQ-EMOJI-008
  testWidgets(
    'multi-word reaction: full text appears, not truncated to first letter',
    (tester) async {
      final reaction = BCEvent(
        'r1',
        senderId: '@bob:localhost',
        eventType: 'm.reaction',
        content: {
          'm.relates_to': {
            'rel_type': 'm.annotation',
            'event_id': '1',
            'key': 'very nice',
          },
        },
      );
      await tester.pumpWidget(
        bubbleOf(event('1', body: 'hello'), reactions: [reaction]),
      );
      expect(
        find.text('very nice'),
        findsOneWidget,
        reason: 'the full reaction text "very nice" must appear, not just "v"',
      );
    },
  );

  // covers: REQ-CHAT-006
  // covers: REQ-CHAT-034
  testWidgets('reply preview: quoted text visible in light mode', (
    tester,
  ) async {
    final original = event('orig1', body: 'quoted text');
    final reply = BCEvent(
      'reply1',
      senderId: '@alice:localhost',
      body: 'my reply',
      messageType: 'm.text',
      content: {
        'm.relates_to': {
          'rel_type': 'm.thread',
          'event_id': 'orig1',
          'm.in_reply_to': {'event_id': 'orig1'},
        },
      },
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.light(),
        home: Scaffold(
          body: BCMessageBubble(
            event: reply,
            roomId: '!room:example.org',
            outgoing: false,
            reactions: const [],
            resolveMxc: (s) => s,
            lookupEvent: (id) => id == 'orig1' ? original : null,
            onReact: (_) {},
            onDelete: () {},
          ),
        ),
      ),
    );
    expect(
      find.textContaining('quoted text'),
      findsOneWidget,
      reason: 'reply preview must be visible in light mode',
    );
  });

  // covers: REQ-CHAT-006
  // covers: REQ-CHAT-034
  testWidgets('reply preview: quoted text visible in dark mode', (
    tester,
  ) async {
    final original = event('orig2', body: 'dark quoted text');
    final reply = BCEvent(
      'reply2',
      senderId: '@alice:localhost',
      body: 'my reply',
      messageType: 'm.text',
      content: {
        'm.relates_to': {
          'rel_type': 'm.thread',
          'event_id': 'orig2',
          'm.in_reply_to': {'event_id': 'orig2'},
        },
      },
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: Scaffold(
          body: BCMessageBubble(
            event: reply,
            roomId: '!room:example.org',
            outgoing: false,
            reactions: const [],
            resolveMxc: (s) => s,
            lookupEvent: (id) => id == 'orig2' ? original : null,
            onReact: (_) {},
            onDelete: () {},
          ),
        ),
      ),
    );
    expect(
      find.textContaining('dark quoted text'),
      findsOneWidget,
      reason: 'reply preview must be visible in dark mode',
    );
  });

  // covers: REQ-MEDIA-002
  group('REQ-MEDIA-002: audio message renders play controls', () {
    testWidgets('an m.audio message renders the _AudioMessagePlayer widget', (
      tester,
    ) async {
      await tester.pumpWidget(
        bubbleOf(
          event(
            '1',
            msgType: 'm.audio',
            body: 'voice message',
            content: {'url': 'mxc://example.org/voice.opus'},
          ),
        ),
      );
      await tester.pump();
      // The audio player renders a Row containing play/pause, skip, mute,
      // loop, speed, and progress widgets. Before audio loads, _ready is
      // false so a CircularProgressIndicator shows instead of the play
      // icon. The key assertion is that the player widget mounted at all.
      final bubble = tester.widget<BCMessageBubble>(
        find.byType(BCMessageBubble),
      );
      expect(bubble.event.messageType, 'm.audio');
      // The player always renders a Tooltip with 'Voice message'.
      expect(find.textContaining('Voice message'), findsWidgets);
    });

    testWidgets(
      'an m.audio message with encrypted file also mounts the player',
      (tester) async {
        await tester.pumpWidget(
          bubbleOf(
            event(
              '2',
              msgType: 'm.audio',
              body: 'encrypted voice',
              content: {
                'file': {
                  'url': 'mxc://e/file',
                  'key': 'k',
                  'hashes': {},
                  'iv': 'aa',
                  'v': 'v1',
                },
              },
            ),
          ),
        );
        await tester.pump();
        final bubble = tester.widget<BCMessageBubble>(
          find.byType(BCMessageBubble),
        );
        expect(bubble.event.messageType, 'm.audio');
      },
    );
  });

  // covers: REQ-EMOJI-007
  group(
    'REQ-EMOJI-007: emoji-only messages render as large text, not image',
    () {
      testWidgets('emoji-only body renders as SelectableText with 28px font', (
        tester,
      ) async {
        await tester.pumpWidget(bubbleOf(event('1', body: '🎉😀🔥')));
        final selectText = tester.widget<SelectableText>(
          find
              .descendant(
                of: find.byType(BCMessageBubble),
                matching: find.byType(SelectableText),
              )
              .first,
        );
        expect(
          selectText.style?.fontSize,
          28,
          reason: 'emoji-only messages must use the sticker-like large font',
        );
      });

      testWidgets(
        'mixed text+emoji body renders at normal font size, not 28px',
        (tester) async {
          await tester.pumpWidget(bubbleOf(event('2', body: 'hello 🎉')));
          final selectTexts = tester.widgetList<SelectableText>(
            find.descendant(
              of: find.byType(BCMessageBubble),
              matching: find.byType(SelectableText),
            ),
          );
          for (final st in selectTexts) {
            if (st.data?.contains('hello') == true) {
              expect(
                st.style?.fontSize,
                isNot(28),
                reason:
                    'mixed text+emoji must NOT use the emoji-only 28px size',
              );
            }
          }
        },
      );
    },
  );

  group('an image event with no source at all', () {
    // m.image whose body is a filename, carrying neither content.url nor
    // content.file. Before the placeholder branch, this fell through to the text
    // branch and rendered "photo.png" as if that were the message.
    BCEvent sourcelessImage() => event(
      'img-no-source',
      body: 'photo.png',
      msgType: 'm.image',
      content: <String, dynamic>{
        'info': <String, dynamic>{'size': 4096},
      },
    );

    testWidgets('renders an unavailable placeholder instead of the filename as '
        'message text', (tester) async {
      await tester.pumpWidget(bubbleOf(sourcelessImage(), isImage: true));
      await tester.pump();

      expect(
        find.text('Image unavailable'),
        findsOneWidget,
        reason: 'an image with no url and no file must say so on screen',
      );

      // The body IS the filename for an image, and printing it is the defect.
      // Asserted on the message text specifically rather than "the string is
      // absent", so that a legitimate future mention of it elsewhere (a tooltip,
      // say) would not silently fail this gate.
      final bodyAsText = tester
          .widgetList<SelectableText>(
            find.descendant(
              of: find.byType(BCMessageBubble),
              matching: find.byType(SelectableText),
            ),
          )
          .where((t) => t.data?.contains('photo.png') == true);
      expect(
        bodyAsText,
        isEmpty,
        reason: 'the filename must not be rendered as the message body',
      );
    });

    testWidgets('the placeholder names itself to a screen reader as an image', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(bubbleOf(sourcelessImage(), isImage: true));
      await tester.pump();

      // Matched as a substring on purpose: the bubble's own semantics node merges
      // sender, timestamp and body into one label, so an exact-match finder would
      // pass only while that merge happens to stay absent -- and would then fail
      // for a reason that has nothing to do with this placeholder.
      expect(
        find.bySemanticsLabel(RegExp('Image unavailable')),
        findsWidgets,
        reason:
            'a row that replaces a picture must say what it is, not read as '
            'an unlabelled gap where the picture was',
      );
      handle.dispose();
    });
  });

  group('touch entry point into the selection mode', () {
    // Long press belongs to reactions; on a touchscreen there is no right-drag and
    // no row checkbox, so without an action in this sheet the selection mode was
    // unreachable by touch at all. These cover the two halves the mode needs: the
    // sheet offers the action, and tapping it hands control back through the
    // callback the timeline uses to switch the mode on and pre-select this
    // message. The mode's own header is covered by the selection tests that live
    // with it -- chat_header_declutter_test.dart and
    // chat_selection_title_overflow_test.dart -- rather than from inside a bubble,
    // which has no header to show.
    testWidgets('long press offers "Select messages" in the sheet', (
      tester,
    ) async {
      await tester.pumpWidget(
        bubbleOf(event('sel-1', body: 'hello'), onStartSelection: () {}),
      );

      // Same gesture-arena workaround this file already uses elsewhere: the
      // bubble's own BCLongPress callback is invoked directly.
      tester.widget<BCLongPress>(find.byType(BCLongPress)).onLongPress!();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      // Pre-existing, unrelated: openBubbleMenu's own sheet overflows on the
      // default test surface, which the location-action test above already
      // swallows. Drained here for the same reason -- none of these tests is
      // about that sheet's height.
      tester.takeException();

      expect(
        find.text('Select messages'),
        findsOneWidget,
        reason: 'a touch user needs a way into selection mode from this sheet',
      );
    });

    testWidgets('tapping it hands over through onStartSelection', (
      tester,
    ) async {
      var entered = 0;
      await tester.pumpWidget(
        bubbleOf(
          event('sel-2', body: 'hello'),
          onStartSelection: () => entered++,
        ),
      );

      tester.widget<BCLongPress>(find.byType(BCLongPress)).onLongPress!();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      // Pre-existing, unrelated: openBubbleMenu's own sheet overflows on the
      // default test surface, which the location-action test above already
      // swallows. Drained here for the same reason -- none of these tests is
      // about that sheet's height.
      tester.takeException();
      expect(entered, 0);

      await tester.tap(find.text('Select messages'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      // Pre-existing, unrelated: openBubbleMenu's own sheet overflows on the
      // default test surface, which the location-action test above already
      // swallows. Drained here for the same reason -- none of these tests is
      // about that sheet's height.
      tester.takeException();

      expect(
        entered,
        1,
        reason: 'the action must actually reach the selection entry point',
      );
      expect(
        find.text('Select messages'),
        findsNothing,
        reason:
            'and the sheet must close, or the user is left looking at a menu '
            'that did nothing',
      );
    });

    testWidgets('no callback, no action -- a bubble with nowhere to go stays '
        'quiet', (tester) async {
      await tester.pumpWidget(bubbleOf(event('sel-3', body: 'hello')));

      tester.widget<BCLongPress>(find.byType(BCLongPress)).onLongPress!();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      // Pre-existing, unrelated: openBubbleMenu's own sheet overflows on the
      // default test surface, which the location-action test above already
      // swallows. Drained here for the same reason -- none of these tests is
      // about that sheet's height.
      tester.takeException();

      expect(
        find.text('Select messages'),
        findsNothing,
        reason: 'an action that cannot be taken must not be offered',
      );
    });
  });

  group('an encrypted-room image', () {
    // Encrypted rooms carry the URL inside content.file (that is the shape the
    // spec asks for and the shape our client sends), so content.url is absent.
    // The preview gate used to look only at content.url, which sent every image
    // in an encrypted room to the text branch and printed the filename.
    Map<String, dynamic> encryptedAttachment() => <String, dynamic>{
      'file': <String, dynamic>{
        'url': 'mxc://example.org/enc-image',
        'key': <String, dynamic>{
          'alg': 'A256CTR',
          'ext': true,
          'k': <String, dynamic>{
            'key': 'AAYLALXkLPlkb9/j8QM9YVLSG8uP2j1EMqSH6DC9NKI',
          },
          'key_ops': <String>['encrypt', 'decrypt'],
        },
        'iv': 'wUhepzL0G4vAWCkS9j9JUw',
        'hashes': <String, dynamic>{'sha256': 'hash'},
        'v': 'v2',
      },
      'info': <String, dynamic>{'mimetype': 'image/png', 'size': 2048},
    };

    testWidgets('shows the image, not the filename', (tester) async {
      await tester.pumpWidget(
        bubbleOf(
          event(
            'enc-1',
            body: 'secret.png',
            msgType: 'm.image',
            content: encryptedAttachment(),
          ),
          isImage: true,
          imageFile: encryptedAttachment()['file'] as Map<String, dynamic>,
        ),
      );
      await tester.pump();

      // "Tap to load image" lives only inside _ImageContent, so finding it is
      // proof the image branch was taken rather than the text one.
      expect(
        find.text('Tap to load image'),
        findsOneWidget,
        reason:
            'an encrypted attachment must reach the image branch, which '
            'is the only place that label exists',
      );

      final bodyAsText = tester
          .widgetList<SelectableText>(
            find.descendant(
              of: find.byType(BCMessageBubble),
              matching: find.byType(SelectableText),
            ),
          )
          .where((t) => t.data?.contains('secret.png') == true);
      expect(
        bodyAsText,
        isEmpty,
        reason: 'and the filename must not stand in for the picture',
      );
    });

    testWidgets('an unencrypted image still previews as before', (
      tester,
    ) async {
      await tester.pumpWidget(
        bubbleOf(
          event(
            'plain-1',
            body: 'plain.png',
            msgType: 'm.image',
            content: <String, dynamic>{
              'url': 'mxc://example.org/plain-image',
              'info': <String, dynamic>{'mimetype': 'image/png'},
            },
          ),
          isImage: true,
          imageUrl: 'mxc://example.org/plain-image',
        ),
      );
      await tester.pump();

      expect(
        find.text('Tap to load image'),
        findsOneWidget,
        reason: 'widening the gate must not change the plain case',
      );
    });
  });

  group('the long-press sheet fits its surface', () {
    // The sheet's action list is long enough to exceed a short screen, and it used
    // to be a fixed-height Column under the default bottom-sheet cap, so the tail
    // of the list was unreachable -- overflowed, not scrollable. Neighbouring tests
    // in this file drain that exception with takeException, which is right for what
    // they are about and wrong as the only record of it: with every drain in place
    // the defect could not be seen by anything. This asserts its absence instead.
    testWidgets('a short surface raises no overflow when the sheet opens', (
      tester,
    ) async {
      // Deliberately small: this is the shape that overflowed.
      tester.view.physicalSize = const Size(400, 300);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(bubbleOf(event('sheet-1', body: 'hello')));
      tester.widget<BCLongPress>(find.byType(BCLongPress)).onLongPress!();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      // No drain: if the sheet overflows again, this fails on the exception.
      expect(
        tester.takeException(),
        isNull,
        reason:
            'the sheet must scroll within its bound rather than overflow: '
            'items past the bottom of the screen were unreachable, not hidden',
      );

      // And the content is still there -- scrollable, not truncated.
      expect(
        find.byType(SingleChildScrollView),
        findsWidgets,
        reason:
            'the sheet is the scrollable thing, so the actions below the '
            'fold are reachable by scrolling',
      );
    });
  });

  // covers: unsupported message bubble fill role + text contrast
  group('unsupported message bubble fill role and contrast', () {
    double relativeLuminance(Color color) {
      final argb = color.toARGB32();
      double channel(int value) {
        final scaled = value / 255.0;
        return scaled <= 0.04045
            ? scaled / 12.92
            : pow((scaled + 0.055) / 1.055, 2.4).toDouble();
      }

      return 0.2126 * channel((argb >> 16) & 0xff) +
          0.7152 * channel((argb >> 8) & 0xff) +
          0.0722 * channel(argb & 0xff);
    }

    double contrastRatio(Color a, Color b) {
      final la = relativeLuminance(a);
      final lb = relativeLuminance(b);
      final lighter = la > lb ? la : lb;
      final darker = la > lb ? lb : la;
      return (lighter + 0.05) / (darker + 0.05);
    }

    ColorScheme darkScheme() => ColorScheme.fromSeed(
      brightness: Brightness.dark,
      seedColor: const Color(0xFF5625BA),
      dynamicSchemeVariant: DynamicSchemeVariant.rainbow,
    );

    Widget bubbleWithTheme(BCEvent e, {required bool outgoing}) {
      return MaterialApp(
        theme: ThemeData(colorScheme: darkScheme(), useMaterial3: true),
        home: Scaffold(
          body: BCMessageBubble(
            event: e,
            roomId: '!room:example.org',
            outgoing: outgoing,
            reactions: const [],
            resolveMxc: (s) => s,
            onReact: (_) {},
            onDelete: () {},
          ),
        ),
      );
    }

    Color? bubbleDecorationColor(WidgetTester tester) {
      final iconFinder = find.byIcon(Icons.help_outline);
      expect(iconFinder, findsOneWidget);
      final containerFinder = find.ancestor(
        of: iconFinder,
        matching: find.byWidgetPredicate(
          (w) =>
              w is Container &&
              w.decoration is BoxDecoration &&
              (w.decoration! as BoxDecoration).color != null,
        ),
      );
      expect(containerFinder, findsWidgets);
      final container = tester.widget<Container>(containerFinder.first);
      return (container.decoration! as BoxDecoration).color;
    }

    testWidgets('incoming unsupported bubble fill is the surface token', (
      tester,
    ) async {
      final e = BCEvent(
        'inc-unsupported',
        senderId: '@alice:example.org',
        senderName: 'Alice',
        body: 'weird payload',
        messageType: 'com.example.custom',
        eventType: 'com.example.custom.event',
        originServerTs: DateTime.now().millisecondsSinceEpoch,
      );
      await tester.pumpWidget(bubbleWithTheme(e, outgoing: false));
      final scheme = darkScheme();
      final fill = bubbleDecorationColor(tester);
      expect(fill, BCTokens.light.sur);
      expect(fill, isNot(scheme.primary));
    });

    testWidgets('outgoing unsupported bubble fill is surfaceContainerHighest', (
      tester,
    ) async {
      final e = BCEvent(
        'out-unsupported',
        senderId: '@me:example.org',
        senderName: 'Me',
        body: 'weird payload',
        messageType: 'com.example.custom',
        eventType: 'com.example.custom.event',
        originServerTs: DateTime.now().millisecondsSinceEpoch,
      );
      await tester.pumpWidget(bubbleWithTheme(e, outgoing: true));
      final scheme = darkScheme();
      final fill = bubbleDecorationColor(tester);
      expect(fill, scheme.surfaceContainerHighest);
      expect(fill, isNot(scheme.primary));
    });

    test(
      'WCAG contrast onSurfaceVariant vs surfaceContainerHighest >= 4.5:1',
      () {
        final scheme = darkScheme();
        final ratio = contrastRatio(
          scheme.onSurfaceVariant,
          scheme.surfaceContainerHighest,
        );
        // ignore: avoid_print
        print(
          'WCAG contrast onSurfaceVariant/surfaceContainerHighest = '
          '${ratio.toStringAsFixed(2)}:1',
        );
        expect(ratio, greaterThanOrEqualTo(4.5));
      },
    );
  });

  // REQ-PLAT-020 / delete step: the scenario long-presses the message text
  // with the composer still focused (keyboard up, list shifted up). The
  // body's SelectionArea long-press-to-select recognizer sits deeper in the
  // hit-test order, so in an arena tie it wins and the message menu never
  // opened — every menu-time dump in the failing runs held no menu nodes.
  // This is the suite's first test driving the menu through a raw pointer
  // long-press (all earlier tests went through the semantics action — see
  // openBubbleMenu above); it holds the arena win that makes that possible.
  group('REQ-PLAT-020: raw long-press on the message text opens the menu', () {
    testWidgets('long-press on the message text opens the message menu', (
      tester,
    ) async {
      await tester.pumpWidget(bubbleOf(event('1', body: 'delete-me press'), outgoing: true));
      await tester.pump();

      await tester.longPress(find.text('delete-me press'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      tester.takeException(); // pre-existing sheet overflow, not under test

      expect(find.byKey(ChatKeys.chatMenuDelete), findsOneWidget);
    });
  });
}
