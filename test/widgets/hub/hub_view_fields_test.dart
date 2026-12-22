// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_HUB_VIEW_FIELDS_TEST
/// purpose: The server's package drawn by the page has a card per task and a
///   row per journal entry, and no visible field of them is blank.
/// intent: the publisher sends lists (`columns`, `entries`); a client that
///   reads single-card arguments from them draws blank cards and rows.
/// fixture: hub_view_package.json is the server's bytes, ..._v2.json a second
///   version of the same shape. The server sends task ids without titles.
// END_HUB_VIEW_FIELDS_TEST
import 'dart:convert';
import 'dart:io';

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/render/hub_view.dart';
import 'package:barechat/render/preconditions.dart';
import 'package:barechat/widgets/hub/hub_widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

import '../../mocks/mock_matrix_backend.dart';
import '../../mocks/settle_io.dart';

Future<void> _open(WidgetTester t, List<int> package) async {
  final mock = MockMatrixBackend()..fakeLogin('owner', 'https://hs.test');
  when(
    () => mock.getStateEvent(kHubPluginRoomId, kHubViewEventType),
  ).thenAnswer(
    (_) async => jsonEncode({
      'widgetSetVersion': '1.0.0',
      'sha256': packageSha256(package),
      'mxc_uris': ['mxc://hubd/view'],
      'fallbackText': 'HubFallback',
    }),
  );
  when(() => mock.downloadMedia(any())).thenAnswer((call) async {
    final request = call.positionalArguments.single as Map<String, dynamic>;
    File(request['dest'] as String).writeAsBytesSync(package);
    return <String, dynamic>{'path': request['dest']};
  });
  BareChatBackend.injectTestBackend(mock);
  addTearDown(BareChatBackend.resetBackend);
  BareChatBackend().syncStoreForTest.addMissing([
    BCRoom(kHubPluginRoomId, membership: BCMembership.join),
  ]);
  t.view.physicalSize = const Size(800, 4000);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.pumpWidget(
    const MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      home: Scaffold(body: HubPluginView(local: SizedBox())),
    ),
  );
  await t.settleIo();
}

/// Every piece of text inside [widget] is non-blank.
void _expectFilled(WidgetTester t, Widget widget) {
  final texts = t.widgetList<Text>(
    find.descendant(of: find.byWidget(widget), matching: find.byType(Text)),
  );
  expect(texts, isNotEmpty);
  for (final text in texts) {
    expect(text.data?.trim(), isNotEmpty, reason: 'blank field in $widget');
  }
}

Map<String, dynamic> _data(Map<String, dynamic> package, String type) =>
    (package['widgets'] as List).cast<Map<String, dynamic>>().firstWhere(
          (w) => w['type'] == type,
        )['data']
        as Map<String, dynamic>;

void main() {
  for (final name in ['hub_view_package.json', 'hub_view_package_v2.json']) {
    testWidgets('$name: no blank task card or journal row', (t) async {
      final bytes = File(
        'test/widgets/hub/fixtures/$name',
      ).readAsBytesSync();
      final package = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
      final columns = _data(package, 'TaskCard')['columns'] as Map;
      final ids = [...columns['open'] as List, ...columns['closed'] as List];
      final entries = _data(package, 'JournalRow')['entries'] as List;

      await _open(t, bytes);

      final cards = t.widgetList<HubTaskCard>(find.byType(HubTaskCard));
      expect([for (final c in cards) c.id], ids);
      for (final card in cards) {
        _expectFilled(t, card);
      }
      final rows = t.widgetList<HubJournalRow>(find.byType(HubJournalRow));
      expect(
        [for (final r in rows) (r.kind, r.text)],
        [for (final e in entries.cast<Map>()) (e['kind'], e['text'])],
      );
      for (final row in rows) {
        expect(row.time, isNotNull);
        _expectFilled(t, row);
      }
      expect(t.takeException(), isNull);
    });
  }

  testWidgets('a column item with card arguments shows its title', (t) async {
    await _open(
      t,
      utf8.encode(
        jsonEncode({
          'widgets': [
            {
              'type': 'TaskCard',
              'data': {
                'columns': {
                  'open': [
                    {'id': 't9', 'title': 'named task', 'assignee': 'a'},
                  ],
                },
              },
            },
          ],
          'data': {'view': 'HubWhole'},
        }),
      ),
    );
    final card = t.widget<HubTaskCard>(find.byType(HubTaskCard));
    expect((card.id, card.title, card.assignee), ('t9', 'named task', 'a'));
  });
}
