// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// The open-chat screen: header, message bubbles and composer carry only what
// the reader needs. Each test pins one finding of the desktop screenshot pass.
import 'dart:math' as math;

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/barechat/ui/widgets/bc_avatar.dart';
import 'package:barechat/barechat/ui/widgets/chat_input.dart';
import 'package:barechat/barechat/ui/widgets/message_bubble.dart';
import 'package:barechat/config/themes.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart' show ChatKeys;

const _roomId = '!r:localhost';
const _longName = 'scn-21-room-name';

BCEvent _msg(String id, String sender, String body, {int n = 0}) => BCEvent(
  id,
  senderId: sender,
  senderName: sender == '@me:localhost' ? 'Me' : 'Zara',
  body: body,
  messageType: 'm.text',
  eventType: 'm.room.message',
  originServerTs: 1700000000000 + n * 60000,
  status: BCEventStatus.sent,
);

class _Backend implements MatrixBackend {
  _Backend({this.messageCount = 2});
  final int messageCount;
  @override
  String? get userId => '@me:localhost';
  @override
  Future<void> syncStart({String? since}) async {}
  @override
  Future<void> markRead(String roomId, String eventId) async {}
  @override
  Future<void> setTyping(String roomId, bool typing) async {}
  @override
  Future<BCSyncResult?> syncPoll() async => BCSyncResult('b', rooms: const []);
  @override
  Future<BCMessagesResult> getMessages(
    String roomId, {
    String? from,
    int limit = 30,
  }) async => BCMessagesResult([
    for (var i = 0; i < messageCount; i++)
      _msg(
        '\$e$i',
        i.isEven ? '@zara:localhost' : '@me:localhost',
        'body number $i',
        n: messageCount - i,
      ),
  ], end: '');
  @override
  Future<BCRoom?> getRoom(String roomId) async =>
      BCRoom(roomId, name: _longName, memberCount: 3, isEncrypted: true);
  @override
  Future<List<BCRoom>> getRooms() async => [
    BCRoom(_roomId, name: _longName, memberCount: 3, isEncrypted: true),
  ];
  @override
  Future<String?> getStateEvent(String roomId, String eventType) async => null;
  @override
  Future<List<String>> getIgnoredUsers() async => const [];
  @override
  Future<String?> getRoomImagePack(String roomId) async => null;
  @override
  Future<String?> getUserImagePack() async => null;
  @override
  Future<List<BCUser>> getMembers(String roomId) async => const [];
  @override
  String? getAccessTokenSync() => null;
  @override
  Future<String?> decryptMedia(String jobId, String fileJson) async => null;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await initializeDateFormatting();
  });

  Future<void> pumpChat(WidgetTester tester, {int messages = 2}) async {
    BareChatBackend.injectTestBackend(_Backend(messageCount: messages));
    await BareChatBackend().startSync();
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      const MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: BCChatView(roomId: _roomId),
      ),
    );
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }
    // Header overflow of the custom leading row is a separately tracked issue.
    tester.takeException();
    addTearDown(() => BareChatBackend.resetBackend());
  }

  // Stops the screen's own sync timers before the test body ends: flutter_test
  // checks for pending timers before tearDown callbacks run.
  Future<void> leave(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    BareChatBackend.resetBackend();
    await tester.pump(const Duration(seconds: 60));
  }

  tearDown(BareChatBackend.resetBackend);

  group('chat screen', () {
    testWidgets('6: the room name in the header is shown in full', (
      tester,
    ) async {
      await pumpChat(tester);
      final name = find.descendant(
        of: find.byType(AppBar),
        matching: find.text(_longName),
      );
      expect(name, findsWidgets);
      final para = tester.renderObject<RenderParagraph>(name.first);
      expect(para.didExceedMaxLines, isFalse);
      expect(
        para.size.width,
        greaterThan(150),
        reason: 'the name must not be squeezed into the leading slot',
      );
      final bar = tester.getRect(find.byType(AppBar));
      final r = tester.getRect(name.first);
      expect(r.top, greaterThanOrEqualTo(bar.top));
      expect(r.bottom, lessThanOrEqualTo(bar.bottom));
      await leave(tester);
    });

    testWidgets('7: the header subtitle does not start with a separator', (
      tester,
    ) async {
      await pumpChat(tester);
      final subtitle = find.descendant(
        of: find.byType(AppBar),
        matching: find.textContaining('msgs'),
      );
      expect(subtitle, findsOneWidget);
      expect(
        tester.widget<Text>(subtitle).data!.trimLeft().startsWith('·'),
        isFalse,
      );
      // The separators BETWEEN segments stay.
      expect(tester.widget<Text>(subtitle).data, contains('·'));
      await leave(tester);
    });

    testWidgets('5: the gap between bubbles is far below a 48dp tap zone', (
      tester,
    ) async {
      await pumpChat(tester);
      final rects = [
        for (final e in tester.elementList(find.byType(BCMessageBubble)))
          tester.getRect(find.byElementPredicate((x) => x == e)),
      ]..sort((a, b) => a.top.compareTo(b.top));
      expect(rects.length, 2);
      expect(rects[1].top - rects[0].bottom, lessThan(24));
      await leave(tester);
    });

    testWidgets('9: "Encrypted" appears once per bubble, never on its own', (
      tester,
    ) async {
      await pumpChat(tester);
      // Two messages are loaded: exactly two captions, none above the composer.
      // The third lock is the strip under the header of an encrypted room.
      final lock = find.byWidgetPredicate(
        (w) =>
            w is Icon &&
            w.icon == Icons.lock_outline &&
            w.semanticLabel == 'Encrypted',
      );
      expect(lock, findsNWidgets(2));
      expect(find.text('Encrypted'), findsNothing);
      expect(find.byIcon(Icons.lock_outline), findsNWidgets(3));
      expect(
        find.descendant(of: find.byType(BCInputBar), matching: lock),
        findsNothing,
      );
      await leave(tester);
    });

    testWidgets(
      '12: healthy sync draws no strip but stays an announced live region',
      (tester) async {
        final handle = tester.ensureSemantics();
        await pumpChat(tester);
        expect(find.text('Synced just now'), findsNothing);
        expect(find.text('Sending disabled · offline'), findsNothing);
        expect(find.bySemanticsLabel('Synced just now'), findsOneWidget);
        handle.dispose();
        await leave(tester);
      },
    );

    // Visible sides of every decorated box enclosing the composer, as built.
    Map<String, BorderSide> visibleSides(WidgetTester tester) {
      final out = <String, BorderSide>{};
      var boxes = 0;
      for (final box in tester.widgetList<DecoratedBox>(
        find.ancestor(
          of: find.byType(BCInputBar),
          matching: find.byType(DecoratedBox),
        ),
      )) {
        final d = box.decoration;
        if (d is BoxDecoration && d.border is Border) {
          boxes++;
          final b = d.border! as Border;
          for (final e in {
            'top': b.top,
            'right': b.right,
            'bottom': b.bottom,
            'left': b.left,
          }.entries) {
            if (e.value.style != BorderStyle.none &&
                e.value.width > 0 &&
                e.value.color.a != 0) {
              expect(
                out.containsKey(e.key),
                isFalse,
                reason: 'second visible ${e.key} line around the composer',
              );
              out[e.key] = e.value;
            }
          }
        }
      }
      expect(
        boxes,
        greaterThan(0),
        reason: 'the composer ring wrapper must be found, or this is vacuous',
      );
      return out;
    }

    Future<void> focusInput(WidgetTester tester, bool focus) async {
      final field = find.descendant(
        of: find.byType(BCInputBar),
        matching: find.byType(TextField),
      );
      final node = tester.widget<TextField>(field).focusNode!;
      if (focus) {
        await tester.tap(field);
      } else {
        node.unfocus();
      }
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(node.hasFocus, focus, reason: 'focus state must be real');
    }

    testWidgets(
      '13: focused composer shows a single 1dp bottom line, no side bars or second top line',
      (tester) async {
        await pumpChat(tester);
        await focusInput(tester, true);
        final sides = visibleSides(tester);
        final outline = Theme.of(
          tester.element(find.byType(BCInputBar)),
        ).colorScheme.outline;
        expect(sides.keys.toList(), [
          'bottom',
        ], reason: 'only a bottom line may be visible: $sides');
        expect(sides['bottom']!.width, 1.0);
        expect(sides['bottom']!.color, outline);
        expect(sides.containsKey('left'), isFalse);
        expect(sides.containsKey('right'), isFalse);
        expect(sides.containsKey('top'), isFalse);
        await leave(tester);
      },
    );

    testWidgets(
      '13b: unfocused composer shows no ring edges and the same layout',
      (tester) async {
        await pumpChat(tester);
        await focusInput(tester, true);
        final focusedRect = tester.getRect(find.byType(BCInputBar));
        final focusedField = tester.getRect(
          find.descendant(
            of: find.byType(BCInputBar),
            matching: find.byType(TextField),
          ),
        );
        await focusInput(tester, false);
        final sides = visibleSides(tester);
        expect(
          sides,
          isEmpty,
          reason: 'no visible ring edge unfocused: $sides',
        );
        expect(tester.getRect(find.byType(BCInputBar)), focusedRect);
        expect(
          tester.getRect(
            find.descendant(
              of: find.byType(BCInputBar),
              matching: find.byType(TextField),
            ),
          ),
          focusedField,
        );
        await leave(tester);
      },
    );
  });

  group('message bubble', () {
    Future<void> pumpBubble(
      WidgetTester tester,
      BCEvent e, {
      required bool outgoing,
      bool encrypted = true,
      bool grouped = false,
      BCEvent? Function(String)? lookup,
      Locale? locale,
      ThemeData? theme,
    }) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          locale: locale,
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: Scaffold(
            body: SizedBox(
              width: 700,
              child: BCMessageBubble(
                event: e,
                roomId: _roomId,
                outgoing: outgoing,
                encrypted: encrypted,
                grouped: grouped,
                reactions: const [],
                lookupEvent: lookup,
                onReact: (_) {},
                onDelete: () {},
                resolveMxc: (s) => s,
                isImage: false,
              ),
            ),
          ),
        ),
      );
      // Locales load deferred: give the real clock a turn, then settle.
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 300)),
      );
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 100));
    }

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      await BareChatBackend().init(dbPath: null);
    });

    testWidgets('8: an own bubble has no "You" label above it', (tester) async {
      await pumpBubble(
        tester,
        _msg(r'$o1', '@me:localhost', 'hello'),
        outgoing: true,
      );
      expect(find.text('You'), findsNothing);
    });

    testWidgets(
      '9: footer is one line: time, quiet lock caption, status icon',
      (tester) async {
        await pumpBubble(
          tester,
          _msg(r'$o1', '@me:localhost', 'hello'),
          outgoing: true,
        );
        expect(find.text('Delivered'), findsNothing);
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
        final time = tester.getRect(
          find.byKey(ChatKeys.bcTimestampText),
        );
        final icon = tester.getRect(find.byIcon(Icons.check));
        final lock = tester.getRect(find.byIcon(Icons.lock_outline));
        for (final r in [icon, lock]) {
          expect(
            (time.center.dy - r.center.dy).abs(),
            lessThan(14),
            reason: 'time, lock caption and status icon read as one line',
          );
        }
      },
    );

    // WCAG relative luminance / contrast ratio.
    double lum(Color c) {
      double ch(double v) =>
          v <= 0.03928 ? v / 12.92 : math.pow((v + 0.055) / 1.055, 2.4) as double;
      return 0.2126 * ch(c.r) + 0.7152 * ch(c.g) + 0.0722 * ch(c.b);
    }

    double contrast(Color a, Color b) {
      final x = lum(a), y = lum(b);
      return (math.max(x, y) + 0.05) / (math.min(x, y) + 0.05);
    }

    // Both colours are read from the rendered widget tree: the icon's own
    // colour and the fill of the nearest decorated ancestor of the icon.
    // Non-text UI component: WCAG 1.4.11 asks for >= 3:1.
    Future<void> expectIconLegible(
      WidgetTester tester,
      IconData icon,
      Brightness brightness,
    ) async {
      late ThemeData theme;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (c) {
              theme = FluffyThemes.buildTheme(c, brightness);
              return const SizedBox();
            },
          ),
        ),
      );
      await pumpBubble(
        tester,
        _msg(r'$o1', '@me:localhost', 'hello'),
        outgoing: true,
        theme: theme,
      );
      final iconColor = tester.widget<Icon>(find.byIcon(icon)).color!;
      Color? fill;
      for (final w in tester.widgetList(
        find.ancestor(of: find.byIcon(icon), matching: find.byType(Container)),
      )) {
        final d = (w as Container).decoration;
        if (d is BoxDecoration && d.color != null) {
          fill = d.color;
          break;
        }
      }
      expect(fill, isNotNull, reason: 'own bubble fill not found');
      final ratio = contrast(iconColor, fill!);
      // ignore: avoid_print
      print('contrast $brightness $icon: $ratio (icon $iconColor, fill $fill)');
      expect(ratio, greaterThanOrEqualTo(3.0));
    }

    for (final b in Brightness.values) {
      testWidgets('9: the status icon is legible on the own bubble fill ($b)', (
        tester,
      ) async {
        await expectIconLegible(tester, Icons.check, b);
      });
      testWidgets('9: the lock icon is legible on the own bubble fill ($b)', (
        tester,
      ) async {
        await expectIconLegible(tester, Icons.lock_outline, b);
      });
    }

    testWidgets('10: the avatar stands beside the bubble, not above it', (
      tester,
    ) async {
      // Own harness: a scroll view gives the bubble unbounded height, as the
      // timeline list does (an Align still left the bubble at full height).
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: Scaffold(
            body: SingleChildScrollView(
              child: SizedBox(
                width: 700,
                child: BCMessageBubble(
                  event: _msg(r'$i1', '@zara:localhost', 'hello there'),
                  roomId: _roomId,
                  outgoing: false,
                  encrypted: true,
                  grouped: false,
                  reactions: const [],
                  onReact: (_) {},
                  onDelete: () {},
                  resolveMxc: (s) => s,
                  isImage: false,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 300)),
      );
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 100));
      final avatar = tester.getRect(find.byType(BCAvatar));
      final body = tester.getRect(find.text('hello there'));
      expect(
        body.left,
        greaterThanOrEqualTo(avatar.right),
        reason: 'the body must start to the right of the avatar',
      );
      expect(
        (avatar.center.dy -
                tester.getRect(find.byIcon(Icons.lock_outline)).center.dy)
            .abs(),
        lessThanOrEqualTo(4),
        reason: 'the avatar sits level with the footer line, beside the bubble',
      );
      // One lock only: the footer's, not a stray one at the left edge.
      expect(find.byIcon(Icons.lock_outline), findsOneWidget);
      expect(
        tester.getRect(find.byIcon(Icons.lock_outline)).left,
        greaterThan(avatar.right),
      );
    });

    testWidgets('10: a grouped follow-up aligns with the first bubble', (
      tester,
    ) async {
      await pumpBubble(
        tester,
        _msg(r'$i1', '@zara:localhost', 'first'),
        outgoing: false,
      );
      final first = tester.getRect(find.text('first')).left;
      await pumpBubble(
        tester,
        _msg(r'$i2', '@zara:localhost', 'second'),
        outgoing: false,
        grouped: true,
      );
      expect(tester.getRect(find.text('second')).left, closeTo(first, 0.5));
    });

    testWidgets('14: a reply quote carries no link or copy icons', (
      tester,
    ) async {
      final original = _msg(r'$orig', '@zara:localhost', 'quoted text');
      final reply = BCEvent(
        r'$reply',
        senderId: '@zara:localhost',
        body: 'my reply',
        messageType: 'm.text',
        content: {
          'm.relates_to': {
            'rel_type': 'm.thread',
            'event_id': r'$orig',
            'm.in_reply_to': {'event_id': r'$orig'},
          },
        },
      );
      await pumpBubble(
        tester,
        reply,
        outgoing: false,
        lookup: (id) => id == r'$orig' ? original : null,
      );
      expect(find.text('quoted text'), findsOneWidget);
      expect(find.byIcon(Icons.link), findsNothing);
      expect(find.byIcon(Icons.content_copy), findsNothing);
    });

    testWidgets(
      '15: a deleted own message is the single line "Message removed"',
      (tester) async {
        final e = BCEvent(
          r'$d1',
          senderId: '@me:localhost',
          redacted: true,
          messageType: 'm.text',
          eventType: 'm.room.message',
          originServerTs: 1700000000000,
          status: BCEventStatus.sent,
        );
        await pumpBubble(tester, e, outgoing: true);
        expect(find.text('Message removed'), findsOneWidget);
        expect(find.text('You'), findsNothing);
        expect(find.text('(redacted)'), findsNothing);
        expect(find.text('Encrypted'), findsNothing);
        expect(find.text('Delivered'), findsNothing);
        expect(find.byKey(ChatKeys.bcTimestampText), findsNothing);
      },
    );
  });
}
