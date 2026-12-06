// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Drives the real BCChatView through the "jump to the read marker on open"
// path (_maybeJumpToUnreadOnOpen -> _revealEvent -> revealOffsetFor) in a
// window far shorter than the timeline. The room's fully-read marker comes
// from BCRoom.fullyRead (ChatController.loadRoomInfo), which the shared
// harness backend does not supply, so this test's backend does.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:record_platform_interface/record_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'b3_chat_view_harness.dart';

const _room = '!r:localhost';
const _rows = 40;

class _Backend extends B3ChatBackend {
  _Backend(this.fullyReadId);
  final String? fullyReadId;

  @override
  bool get isLoggedIn => true;
  @override
  Future<BCMessagesResult> getMessages(
    String roomId, {
    String? from,
    int limit = 30,
  }) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    // Newest first: m0 is the newest, m39 the oldest.
    return BCMessagesResult([
      for (var i = 0; i < _rows; i++)
        BCEvent(
          '\$m$i',
          senderId: '@bob:localhost',
          senderName: 'Bob',
          body: 'message $i',
          messageType: 'm.text',
          eventType: 'm.room.message',
          originServerTs: now - i * 1000,
        ),
    ], end: '');
  }

  @override
  Future<BCRoom?> getRoom(String roomId) async => BCRoom(
    roomId,
    name: 'Room',
    memberCount: 2,
    isEncrypted: false,
    fullyRead: fullyReadId,
  );
  @override
  Future<Map<String, dynamic>> getReadUpTo(String roomId) async => const {};
}

Future<void> _open(WidgetTester tester, String? fullyRead) async {
  RecordPlatform.instance = B3NoopRecordPlatform();
  BareChatBackend.injectTestBackend(_Backend(fullyRead));
  addTearDown(BareChatBackend.resetBackend);
  tester.view.physicalSize = const Size(800, 600);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      home: const BCChatView(roomId: _room),
    ),
  );
  // Load, first layout, the 300 ms reveal animation and any retry frames.
  for (var i = 0; i < 40; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

ScrollableState _timeline(WidgetTester tester, Finder row) => tester.state(
  find.ancestor(of: row, matching: find.byType(Scrollable)).first,
);

/// Whether [row]'s rect lies fully inside its own scrollable's viewport.
bool _fullyVisible(WidgetTester tester, Finder row) {
  if (row.evaluate().isEmpty) return false;
  final r = tester.getRect(row);
  final v = tester.getRect(
    find.ancestor(of: row, matching: find.byType(Scrollable)).first,
  );
  return r.top >= v.top - 0.5 && r.bottom <= v.bottom + 0.5;
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('fully-read marker high above the bottom: open lands on it', (
    tester,
  ) async {
    await _open(tester, r'$m25');
    final marker = find.text('message 25');
    expect(marker, findsOneWidget, reason: 'marker row must be built');
    expect(
      _fullyVisible(tester, marker),
      isTrue,
      reason: 'marker row rect ${tester.getRect(marker)}',
    );
    expect(
      _timeline(tester, marker).position.pixels,
      greaterThan(100),
      reason: 'list must have scrolled away from the newest end',
    );
    // The newest row is no longer on screen: we did not stay at the bottom.
    expect(_fullyVisible(tester, find.text('message 0')), isFalse);
  });

  testWidgets('no fully-read marker: list stays at the bottom', (tester) async {
    await _open(tester, null);
    final newest = find.text('message 0');
    expect(newest, findsOneWidget);
    expect(_fullyVisible(tester, newest), isTrue);
    expect(_timeline(tester, newest).position.pixels, 0.0);
    expect(find.text('message 25'), findsNothing);
  });
}
