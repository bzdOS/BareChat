// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_CHAT_ROW_STYLES_TEST
/// purpose: a row of the agent or of the hub is written in the same letters as
///   the row of a room beside it.
// END_CHAT_ROW_STYLES_TEST
import 'package:barechat/barechat/agent/ui/agent_chat_row.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/widgets/chat_list_item.dart';
import 'package:barechat/config/themes.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../mocks/mock_matrix_backend.dart';
import 'support/finders.g.dart';

/// The size, weight and colour the words are painted with.
(double?, FontWeight?, Color?, String?) _letters(WidgetTester t, Finder text) {
  final style = t
      .widget<RichText>(
        find.descendant(
          of: text,
          matching: find.byType(RichText),
          matchRoot: true,
        ),
      )
      .text
      .style!;
  return (style.fontSize, style.fontWeight, style.color, style.fontFamily);
}

void main() {
  for (final brightness in Brightness.values) {
    testWidgets(
      'the rows of the list share their letters (${brightness.name})',
      (t) async {
        SharedPreferences.setMockInitialValues({});
        BareChatBackend.injectTestBackend(MockMatrixBackend());
        await t.pumpWidget(
          Builder(
            builder: (context) => MaterialApp(
              theme: FluffyThemes.buildTheme(context, brightness),
              localizationsDelegates: L10n.localizationsDelegates,
              supportedLocales: L10n.supportedLocales,
              home: Scaffold(
                body: Column(
                  children: [
                    BCChatListItem(
                      room: BCRoom(
                        '!a:localhost',
                        name: 'team',
                        membership: BCMembership.join,
                      ),
                      onTap: () {},
                    ),
                    AgentChatRow(title: 'agent', preview: 'hint', onTap: () {}),
                  ],
                ),
              ),
            ),
          ),
        );
        await t.pumpAndSettle();
        final agent = find.descendant(
          of: find.byType(AgentChatRow),
          matching: find.byType(Text),
        );
        expect(
          _letters(t, agent.first),
          _letters(t, ChatlistFinders.roomNameByKey),
        );
        expect(
          _letters(t, agent.last),
          _letters(t, ChatlistFinders.roomPreviewByKey),
        );
      },
    );
  }
}
