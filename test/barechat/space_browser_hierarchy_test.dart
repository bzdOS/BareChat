// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Space browser: children the user has not joined come from the server's
// hierarchy (name, topic, member count), each with a Join button that calls
// the existing join path with that room id.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/space_browser.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

import '../mocks/mock_matrix_backend.dart';

const _spaceId = '!space:s.org';
const _outId = '!out:s.org';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late MockMatrixBackend mock;

  setUp(() {
    mock = MockMatrixBackend();
    mock.fakeLogin('tester', 'https://s.org');
    when(() => mock.getSpaceChildren(_spaceId)).thenAnswer(
      (_) async => const [BCSpaceChild(roomId: _outId)],
    );
    when(() => mock.getMembers(_spaceId)).thenAnswer((_) async => []);
    when(() => mock.getRoom(_spaceId)).thenAnswer((_) async => null);
    when(() => mock.getSpaceHierarchy(_spaceId)).thenAnswer(
      (_) async => const BCHierarchyPage(
        rooms: [
          BCHierarchyRoom(
            roomId: _spaceId,
            roomType: 'm.space',
            children: [_outId, '!other:s.org'],
          ),
          BCHierarchyRoom(
            roomId: _outId,
            name: 'Town Square',
            topic: 'Everyone welcome',
            numJoinedMembers: 17,
            joinRule: 'public',
            via: ['far.example', 'mirror.example'],
          ),
        ],
      ),
    );
    when(() => mock.joinRoom(any(), via: any(named: 'via'))).thenAnswer((_) async {});
    BareChatBackend.injectTestBackend(mock);
  });

  tearDown(() => BareChatBackend.resetBackend());

  Future<void> pump(WidgetTester tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: BCSpaceBrowser(spaceId: _spaceId),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('unjoined child shows its hierarchy name, topic and members', (
    tester,
  ) async {
    await pump(tester);
    expect(find.text('Town Square'), findsOneWidget);
    expect(find.text('17 · Everyone welcome'), findsOneWidget);
    // A child only the server's hierarchy knows is listed too.
    expect(find.text('!other:s.org'), findsOneWidget);
  });

  testWidgets('Join on an unjoined child calls the backend join with its id', (
    tester,
  ) async {
    await pump(tester);
    final join = find.byTooltip('Join');
    expect(join, findsNWidgets(2));
    await tester.tap(join.first);
    await tester.pumpAndSettle();
    verify(() => mock.joinRoom(_outId, via: any(named: 'via'))).called(1);
    verifyNever(() => mock.joinRoom('!other:s.org', via: any(named: 'via')));
  });

  // Matrix spec "Joining rooms": a room the homeserver does not know is only
  // reachable over federation when the join names the servers to ask; the
  // hierarchy entry carries them (`via` of the parent's m.space.child).
  testWidgets('Join on an unjoined child passes the hierarchy via to joinRoom', (
    tester,
  ) async {
    await pump(tester);
    await tester.tap(find.byTooltip('Join').first);
    await tester.pumpAndSettle();
    verify(
      () => mock.joinRoom(_outId, via: ['far.example', 'mirror.example']),
    ).called(1);
  });

  testWidgets('a failing hierarchy call leaves the old child list working', (
    tester,
  ) async {
    when(() => mock.getSpaceHierarchy(_spaceId)).thenThrow(Exception('boom'));
    when(
      () => mock.getStateEvent(_outId, 'm.room.name'),
    ).thenAnswer((_) async => '{"name": "Fallback Name"}');
    await pump(tester);
    expect(find.text('Fallback Name'), findsOneWidget);
    expect(find.byTooltip('Join'), findsOneWidget);
  });
}
