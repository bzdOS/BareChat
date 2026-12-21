// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// The room header's invited count. The creator of a room sees only the joined
// count until the invitee answers; the header subtitle now also says how many
// are still invited, and only while that number is above zero.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _roomId = '!header:localhost';

/// A homeserver whose room carries the given joined and invited counts.
class _HeaderBackend implements MatrixBackend {
  _HeaderBackend({required this.memberCount, required this.invited});

  final int memberCount;
  final int invited;

  @override
  String? get userId => '@me:localhost';

  @override
  Future<void> syncStart({String? since}) async {}

  @override
  Future<void> markRead(String roomId, String eventId) async {}

  @override
  Future<BCSyncResult?> syncPoll() async => BCSyncResult(
    'b1',
    rooms: [
      BCRoom(
        _roomId,
        name: 'Stand room',
        membership: BCMembership.join,
        memberCount: memberCount,
        invitedMemberCount: invited,
        latestEventTime: 1700000000000,
      ),
    ],
  );

  @override
  Future<BCMessagesResult> getMessages(
    String roomId, {
    String? from,
    int limit = 30,
  }) async => BCMessagesResult([], end: '');

  @override
  Future<BCRoom?> getRoom(String roomId) async => BCRoom(
    _roomId,
    name: 'Stand room',
    membership: BCMembership.join,
    memberCount: memberCount,
    invitedMemberCount: invited,
    latestEventTime: 1700000000000,
  );

  @override
  Future<String?> getStateEvent(
    String roomId,
    String type, {
    String stateKey = '',
  }) async => null;

  @override
  Future<String?> getUserImagePack() async => null;

  @override
  Future<String?> getRoomImagePack(String roomId) async => null;

  @override
  Future<List<String>> getIgnoredUsers() async => const [];

  @override
  Future<List<BCUser>> getMembers(String roomId) async => [
    for (var i = 0; i < memberCount; i++)
      BCUser('@m$i:localhost', displayName: 'Member $i', membership: 'join'),
    for (var i = 0; i < invited; i++)
      BCUser('@i$i:localhost', displayName: 'Invited $i', membership: 'invite'),
  ];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A header segment without its leading '· ' separator: the header joins the
/// segments with one separator, so the expected line is built from bare parts.
String _part(String segment) =>
    segment.replaceFirst(RegExp(r'^\s*·\s*'), '').trim();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await initializeDateFormatting();
  });

  Future<void> pumpHeader(
    WidgetTester tester,
    _HeaderBackend backend, {
    String locale = 'ru',
  }) async {
    // l10n.yaml defers loading each locale: wait for this one in real time so
    // the first frame already renders its text.
    await tester.runAsync(() => L10n.delegate.load(Locale(locale)));
    BareChatBackend.injectTestBackend(backend);
    addTearDown(BareChatBackend.resetBackend);
    await tester.pumpWidget(
      MaterialApp(
        locale: Locale(locale),
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: const BCChatView(roomId: _roomId),
      ),
    );
    await BareChatBackend().startSync();
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    BareChatBackend().stopSync();
    await tester.pump(const Duration(seconds: 2));
  }

  testWidgets('1 joined and 1 invited: "1 участник · 1 приглашён"', (
    tester,
  ) async {
    await pumpHeader(tester, _HeaderBackend(memberCount: 1, invited: 1));
    final l10n = await tester.runAsync(() => lookupL10n(const Locale('ru')));
    final base = _part(l10n!.chatViewMsgsCount(0));
    final joined = _part(l10n.chatViewMembersSuffix(1));
    final invited = _part(l10n.chatViewInvitedSuffix(1));
    expect(find.text([base, joined, invited].join(' · ')), findsOneWidget);
  });

  testWidgets('3 joined and 2 invited: "3 участника · 2 приглашены"', (
    tester,
  ) async {
    await pumpHeader(tester, _HeaderBackend(memberCount: 3, invited: 2));
    final l10n = await tester.runAsync(() => lookupL10n(const Locale('ru')));
    final base = _part(l10n!.chatViewMsgsCount(0));
    final joined = _part(l10n.chatViewMembersSuffix(3));
    final invited = _part(l10n.chatViewInvitedSuffix(2));
    expect(find.text([base, joined, invited].join(' · ')), findsOneWidget);
  });

  testWidgets('5 invited uses the many form: "5 приглашены"', (tester) async {
    await pumpHeader(tester, _HeaderBackend(memberCount: 9, invited: 5));
    final l10n = await tester.runAsync(() => lookupL10n(const Locale('ru')));
    final base = _part(l10n!.chatViewMsgsCount(0));
    final joined = _part(l10n.chatViewMembersSuffix(9));
    final invited = _part(l10n.chatViewInvitedSuffix(5));
    expect(find.text([base, joined, invited].join(' · ')), findsOneWidget);
  });

  testWidgets('English reads "1 member · 1 invited"', (tester) async {
    await pumpHeader(
      tester,
      _HeaderBackend(memberCount: 1, invited: 1),
      locale: 'en',
    );
    final l10n = await tester.runAsync(() => lookupL10n(const Locale('en')));
    final base = _part(l10n!.chatViewMsgsCount(0));
    final joined = _part(l10n.chatViewMembersSuffix(1));
    final invited = _part(l10n.chatViewInvitedSuffix(1));
    expect(find.text([base, joined, invited].join(' · ')), findsOneWidget);
  });

  testWidgets('0 invited leaves the header exactly as before', (tester) async {
    await pumpHeader(tester, _HeaderBackend(memberCount: 1, invited: 0));
    expect(find.text('0 сообщ. · 1 участник'), findsOneWidget);
    expect(find.textContaining('приглашён'), findsNothing);
    expect(find.textContaining('приглашены'), findsNothing);
  });
}
