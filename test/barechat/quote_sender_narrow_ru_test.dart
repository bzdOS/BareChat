// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// A reply to a short message at 400 px in Russian shows the quoted sender's
// whole name, not an ellipsis squeezed out by the quote's timestamp.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/widgets/message_bubble.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _ThinBackend implements MatrixBackend {
  @override
  String? get userId => '@me:example.org';
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => SharedPreferences.setMockInitialValues({}));
  setUp(() => BareChatBackend.injectTestBackend(_ThinBackend()));
  tearDown(BareChatBackend.resetBackend);

  testWidgets('400px ru: quoted sender name is not ellipsized', (t) async {
    t.view.physicalSize = const Size(400, 860);
    t.view.devicePixelRatio = 1.0;
    addTearDown(t.view.reset);
    final original = BCEvent(
      'orig',
      senderId: '@timur:example.org',
      messageType: 'm.text',
      eventType: 'm.room.message',
      body: 'Когда встреча?',
      originServerTs: 1700000000000,
    );
    final reply = BCEvent(
      'rep',
      senderId: '@bob:example.org',
      messageType: 'm.text',
      eventType: 'm.room.message',
      body: 'Ок',
      content: const {
        'm.relates_to': {
          'm.in_reply_to': {'event_id': 'orig'},
        },
      },
      originServerTs: 1700000100000,
    );
    await t.pumpWidget(
      MaterialApp(
        locale: const Locale('ru'),
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: Scaffold(
          body: BCMessageBubble(
            event: reply,
            roomId: '!r:example.org',
            outgoing: false,
            reactions: const [],
            resolveMxc: (s) => s,
            onReact: (_) {},
            onDelete: () {},
            memberNames: const {'@timur:example.org': 'Тимур Иванов'},
            lookupEvent: (id) => id == 'orig' ? original : null,
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    final name = find.text('Тимур Иванов');
    expect(name, findsOneWidget);
    final p = t.renderObject<RenderParagraph>(
      find.descendant(of: name, matching: find.byType(RichText)),
    );
    expect(p.didExceedMaxLines, isFalse, reason: 'sender name is ellipsized');
  });
}
