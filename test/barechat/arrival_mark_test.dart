// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:barechat/config/setting_keys.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:barechat/barechat/ui/widgets/message_bubble.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/l10n/l10n_en.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/glyph_finder.dart';

BCEvent message(String id, bool? encrypted, {String? replaces}) =>
    BCEvent.fromJson({
      'id': id,
      'sender_id': '@a:s',
      'event_type': 'm.room.message',
      'body': replaces == null ? 'first' : '* second',
      'origin_server_ts': replaces == null ? 1 : 2,
      'was_encrypted': ?encrypted,
      if (replaces != null)
        'content': {
          'm.relates_to': {'rel_type': 'm.replace', 'event_id': replaces},
          'm.new_content': {'msgtype': 'm.text', 'body': 'second'},
        },
    });

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await AppSettings.init(loadWebConfigFile: false);
  });

  test('an edit in clear leaves an encrypted message as it was', () {
    for (final encryptedRoom in [false, true]) {
      final out = applyEdits([
        message('e', false, replaces: 'm'),
        message('m', true),
      ], encryptedRoom: encryptedRoom);
      expect(out.single.body, 'first', reason: '$encryptedRoom');
    }
  });

  test('other edits still apply', () {
    for (final (edit, target) in [
      (false, false),
      (true, true),
      (true, false),
    ]) {
      final out = applyEdits([
        message('e', edit, replaces: 'm'),
        message('m', target),
      ], encryptedRoom: true);
      expect(out.single.body, 'second', reason: '$edit $target');
    }
  });

  test('only a server message that says so came in clear', () {
    expect(message('m', false).arrivedPlain, isTrue);
    expect(message('m', true).arrivedPlain, isFalse);
    expect(message('m', null).arrivedPlain, isFalse);
  });

  testWidgets('the bubble marks a message that came in clear', (tester) async {
    Future<void> pump(bool notEncrypted) async {
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: Scaffold(
            body: BCMessageBubble(
              roomId: '!r:s',
              event: message('m', !notEncrypted),
              outgoing: false,
              notEncrypted: notEncrypted,
              resolveMxc: (url) => url,
              reactions: const [],
              onReact: (_) {},
              onDelete: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    final mark = findGlyph(BCIcons.lockOpen);
    await pump(false);
    expect(find.byType(BCMessageBubble), findsOneWidget);
    expect(mark, findsNothing);
    await pump(true);
    expect(mark, findsOneWidget);
  });

  test('the device list says who can read new messages', () {
    expect(
      L10nEn().devicesWhyVerifyScopeNote,
      contains('Unverified devices can read new messages'),
    );
  });
}
