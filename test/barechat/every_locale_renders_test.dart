// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Every language the app ships can draw the chat. Some of them are unknown to
// intl (dates, numbers) or to Flutter's Material and Cupertino strings; the
// list of languages is the generated one, so a new translation is covered
// without editing this file.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/barechat/features/locale_fallbacks.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart'
    show ChatIds, DialogIds;
import 'package:barechat/barechat/ui/utils.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';
import 'package:barechat/barechat/ui/widgets/chat_list_item.dart';
import 'package:barechat/barechat/ui/widgets/day_divider.dart';
import 'package:barechat/barechat/ui/widgets/message_bubble.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:intl/intl.dart' show DateFormat;
import 'package:shared_preferences/shared_preferences.dart';

/// A room with a history long enough to scroll away from its newest message.
class _History implements MatrixBackend {
  static const roomId = '!h:localhost';
  static final newest = DateTime(2020, 3, 5, 14, 30);

  BCRoom get _room =>
      BCRoom(roomId, name: 'room', memberCount: 3, isEncrypted: true);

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
    for (var i = 0; i < 30; i++)
      BCEvent(
        '\$e$i',
        senderId: '@zara:localhost',
        senderName: 'Zara',
        body: 'body',
        messageType: 'm.text',
        eventType: 'm.room.message',
        originServerTs: newest
            .subtract(Duration(minutes: i))
            .millisecondsSinceEpoch,
        status: BCEventStatus.sent,
      ),
  ], end: '');
  @override
  Future<BCRoom?> getRoom(String roomId) async => _room;
  @override
  Future<List<BCRoom>> getRooms() async => [_room];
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
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await BareChatBackend().init();
    // As lib/main.dart does before the first frame.
    await initializeDateFormatting();
    for (final locale in L10n.supportedLocales) {
      await L10n.delegate.load(locale);
    }
  });

  final old = DateTime(2020, 3, 5, 14, 30).millisecondsSinceEpoch;

  BCEvent event(int ts) => BCEvent(
    '\$$ts',
    senderId: '@alice:example.org',
    senderName: 'Alice',
    body: 'hello',
    messageType: 'm.text',
    eventType: 'm.room.message',
    originServerTs: ts,
    status: BCEventStatus.sent,
  );

  Widget bubble(int ts) => BCMessageBubble(
    event: event(ts),
    roomId: '!room:example.org',
    outgoing: false,
    canRedactOthers: false,
    reactions: const [],
    resolveMxc: (s) => s,
    isImage: false,
    imageUrl: null,
    encrypted: false,
    isPinned: false,
    ogDataList: const [],
    autoLoadImage: false,
    showCaptions: true,
    onReact: (_) {},
    onDelete: () {},
    onReply: null,
    onEdit: null,
    onOpenThread: null,
    threadReplyCount: 0,
  );

  Widget row(int ts) => BCChatListItem(
    room: BCRoom(
      '!r$ts:s.org',
      name: 'Chat',
      isDirectChat: true,
      latestEventTime: ts,
      latestEvent: event(ts),
    ),
    onTap: () {},
  );

  test('a language intl knows keeps its own dates', () {
    for (final locale in L10n.supportedLocales) {
      final name = dateLocaleName(locale);
      expect(DateFormat.localeExists(name), isTrue, reason: '$locale: $name');
      // Both forms of the day between messages: this year and an older one.
      for (final year in [2026, 2020]) {
        expect(
          dayLabel(DateTime(year, 3, 5), DateTime(2026, 12), locale),
          isNotEmpty,
        );
      }
      if (DateFormat.localeExists('$locale')) expect(name, '$locale');
    }
    expect(dateLocaleName(const Locale('yue')), 'zh_HK');
  });

  for (final locale in L10n.supportedLocales) {
    testWidgets('the chat draws in $locale', (tester) async {
      final now = DateTime.now().millisecondsSinceEpoch;
      late BuildContext context;
      await tester.pumpWidget(
        MaterialApp(
          locale: locale,
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: Scaffold(
            body: Builder(
              builder: (c) {
                context = c;
                final l10n = L10n.of(c);
                return SingleChildScrollView(
                  child: Column(
                    children: [
                      bubble(now),
                      bubble(old),
                      row(now),
                      row(old),
                      BCDayDivider(timestampMs: old),
                      Text(l10n.hubLoadReceived(1.5)),
                      Text(discordStyleTimestamp(DateTime.now(), l10n, locale)),
                      const Tooltip(
                        message: 'tip',
                        child: BCIcon(BCIcons.alert),
                      ),
                      const TextField(),
                      PopupMenuButton<int>(
                        key: const Key('menu'),
                        itemBuilder: (_) => const [
                          PopupMenuItem(
                            key: Key('item'),
                            value: 1,
                            child: Text('x'),
                          ),
                        ],
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: 'screen');
      expect(find.byType(BCMessageBubble), findsNWidgets(2));
      expect(find.byType(BCChatListItem), findsNWidgets(2));

      final tip = tester.state<TooltipState>(
        find.descendant(
          of: find.byType(BCDayDivider),
          matching: find.byType(Tooltip),
        ),
      );
      expect(tip.ensureTooltipVisible(), isTrue);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: 'tooltip');
      Tooltip.dismissAllToolTips();
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.byKey(const Key('menu')));
      await tester.tap(find.byKey(const Key('menu')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: 'menu');
      await tester.tap(find.byKey(const Key('item')));
      await tester.pumpAndSettle();

      Future<void> open(String what, Future<Object?> Function() show) async {
        show();
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: what);
        Navigator.of(context, rootNavigator: true).pop();
        await tester.pumpAndSettle();
      }

      confirmDialog(context, title: 't', message: 'm');
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: 'dialog');
      await tester.tap(find.bySemanticsIdentifier(DialogIds.cancel));
      await tester.pumpAndSettle();

      await open(
        'date picker',
        () => showDatePicker(
          context: context,
          initialDate: DateTime(2026, 3, 5),
          firstDate: DateTime(2020),
          lastDate: DateTime(2030),
        ),
      );
      await open(
        'time picker',
        () => showTimePicker(
          context: context,
          initialTime: const TimeOfDay(hour: 14, minute: 30),
        ),
      );
      await open(
        'cupertino dialog',
        () => showCupertinoDialog<void>(
          context: context,
          builder: (_) =>
              const CupertinoAlertDialog(content: CupertinoTextField()),
        ),
      );
    });
  }

  group('scrolled away from the newest message', () {
    tearDown(BareChatBackend.resetBackend);

    for (final locale in L10n.supportedLocales) {
      testWidgets('the day pill draws in $locale', (tester) async {
        BareChatBackend.injectTestBackend(_History());
        await tester.pumpWidget(
          MaterialApp(
            locale: locale,
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            home: const BCChatView(roomId: _History.roomId),
          ),
        );
        for (var i = 0; i < 30; i++) {
          await tester.pump(const Duration(milliseconds: 120));
        }
        // The offline view reports unrelated failures while it loads.
        tester.takeException();

        final list = tester.state<ScrollableState>(
          find.descendant(
            of: find.byWidgetPredicate((w) => w is ListView && w.reverse),
            matching: find.byType(Scrollable),
          ),
        );
        list.position.jumpTo(list.position.maxScrollExtent / 2);
        await tester.pump();
        expect(tester.takeException(), isNull);
        final pill = tester.widget<Semantics>(
          find.byWidgetPredicate(
            (w) =>
                w is Semantics && w.properties.identifier == ChatIds.stickyDay,
          ),
        );
        expect(
          pill.properties.label,
          DateFormat.MMMd(dateLocaleName(locale)).format(_History.newest),
        );
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 1));
      });
    }
  });
}
