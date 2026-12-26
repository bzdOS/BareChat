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

import 'package:barechat/barechat/ui/generated/keys.g.dart';
import 'package:barechat/barechat/ui/utils.dart' show formatTimestamp;
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/render/hub_view.dart';
import 'package:barechat/widgets/hub/hub_widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../barechat/support/finders.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';

/// The words drawn inside what [f] found.
String _read(WidgetTester t, Finder f) => t
    .widgetList<Text>(
      find.descendant(of: f, matching: find.byType(Text), matchRoot: true),
    )
    .map((w) => w.data ?? w.textSpan?.toPlainText())
    .join('\n');

Future<void> _open(WidgetTester t, List<int> package) async {
  t.view.physicalSize = const Size(800, 4000);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.pumpWidget(
    MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      home: Scaffold(
        body: HubViewBoard(
          package: jsonDecode(utf8.decode(package)) as Map<String, dynamic>,
        ),
      ),
    ),
  );
  await t.pumpAndSettle();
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

/// A package that describes its board: long names, marks, a card for a column
/// it does not name.
Map<String, dynamic> _described() {
  Map<String, Object?> column(
    String id,
    String en,
    String ru, [
    String? tone,
  ]) => {
    'id': id,
    'title': {'en': en, 'ru': ru},
    'tone': ?tone,
    if (id == 'closed') 'done': true,
  };
  return {
    'widgets': [
      {
        'type': 'TaskCard',
        'data': {
          'tasks': 7,
          'board': {
            'columns': [
              column('open', 'Open', 'Открыто'),
              column('work', 'In progress', 'В работе', 'active'),
              column('review', 'Awaiting review', 'Ожидает ревью', 'wait'),
              column(
                'ci',
                'Awaiting build and tests',
                'Ожидает сборки и тестов',
                'wait',
              ),
              column('closed', 'Done', 'Сделано', 'done'),
            ],
          },
          'columns': {
            'open': [
              {
                'id': 't1',
                'title': 'plain',
                'checks': ['pending'],
                'marks': [
                  {
                    'text': {
                      'en': 'External review: waits billing',
                      'ru': 'Внешнее ревью: ждёт billing',
                    },
                    'tone': 'warn',
                  },
                ],
              },
              {
                'id': 't2',
                'title': 'returned',
                'column': 'work',
                'marks': [
                  {
                    'text': {'en': 'build red', 'ru': 'сборка красная'},
                    'tone': 'bad',
                  },
                ],
              },
              {'id': 't3', 'title': 'handed in', 'column': 'review'},
              {'id': 't4', 'title': 'building', 'column': 'ci', 'live': true},
              {'id': 't5', 'title': 'elsewhere', 'column': 'no-such'},
            ],
            'closed': [
              {'id': 't6', 'title': 'finished'},
            ],
          },
        },
      },
    ],
  };
}

void main() {
  // the languages are loaded outside any test's clock: one a test began to load
  // never finishes for the tests after it
  setUpAll(() async {
    await L10n.delegate.load(const Locale('en'));
    await L10n.delegate.load(const Locale('ru'));
  });

  for (final name in ['hub_view_package.json', 'hub_view_package_v2.json']) {
    testWidgets('$name: no blank task card or journal row', (t) async {
      final bytes = File('test/widgets/hub/fixtures/$name').readAsBytesSync();
      final package = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
      final columns = _data(package, 'TaskCard')['columns'] as Map;
      final ids = [...columns['open'] as List, ...columns['closed'] as List];
      final entries = _data(package, 'JournalRow')['entries'] as List;

      await _open(t, bytes);
      // the closed column comes folded
      await t.tap(find.bySemanticsIdentifier(HubOverviewIds.closedToggle));
      await t.pumpAndSettle();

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

  testWidgets('a card draws the fields that came, a column its count', (
    t,
  ) async {
    await _open(
      t,
      utf8.encode(
        jsonEncode({
          'widgets': [
            {
              'type': 'TaskCard',
              'data': {
                'tasks': 40,
                'columns': {
                  'closed': [
                    {
                      'id': 't1',
                      'title': 'old task',
                      'status': 'blocked',
                      'priority': 'high',
                      'updated': 86400,
                    },
                  ],
                },
              },
            },
          ],
        }),
      ),
    );
    expect(find.byType(HubTaskCard), findsNothing);
    expect(_read(t, HubOverviewFinders.closedToggle), 'Done · 1');
    await t.tap(find.bySemanticsIdentifier(HubOverviewIds.closedToggle));
    await t.pumpAndSettle();
    expect(_read(t, HubOverviewFinders.cardStatusByKey('t1')), 'Blocked');
    expect(
      t
          .widget<BCIcon>(
            find.descendant(
              of: HubOverviewFinders.cardPriorityByKey('t1'),
              matching: find.byType(BCIcon),
              matchRoot: true,
            ),
          )
          .semanticLabel,
      'High',
    );
    expect(t.widget<HubTaskCard>(find.byType(HubTaskCard)).updated, isNotEmpty);
    await t.tap(find.bySemanticsIdentifier(HubOverviewIds.closedToggle));
    await t.pumpAndSettle();
    expect(find.byType(HubTaskCard), findsNothing);
  });

  testWidgets('a card changed before today shows its date, as the chat list', (
    t,
  ) async {
    final now = DateTime.now();
    final at = DateTime(now.year, now.month, now.day - 1, 6, 12);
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
                    {
                      'id': 't1',
                      'title': 'yesterday',
                      'updated': at.millisecondsSinceEpoch ~/ 1000,
                    },
                  ],
                },
              },
            },
          ],
        }),
      ),
    );
    final shown = t.widget<HubTaskCard>(find.byType(HubTaskCard)).updated;
    expect(
      shown,
      formatTimestamp(at.millisecondsSinceEpoch, const Locale('en')),
    );
    expect(shown, isNot(contains(':')));
  });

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

  testWidgets('journal kinds are words of the reader, the time is local', (
    t,
  ) async {
    await _open(
      t,
      utf8.encode(
        jsonEncode({
          'data': {'view': 'HubWhole'},
          'widgets': [
            {
              'type': 'JournalRow',
              'role': 'journal',
              'data': {
                'entries': [
                  {'kind': 'note', 'text': 'a', 'time': '2026-01-05 12:00'},
                  {'kind': 'handoff', 'text': 'b'},
                  {'kind': 'sync', 'text': 'c'},
                ],
              },
            },
            {
              'type': 'MetricSpark',
              'data': {
                'label': 'sync',
                'values': [1],
              },
            },
          ],
        }),
      ),
    );
    // a journal row has no identifier of its own: the rows are read by type
    final rows = t.widgetList<HubJournalRow>(find.byType(HubJournalRow));
    // a kind the reader has no word for is shown as it came
    expect([for (final row in rows) row.kind], ['note', 'handoff', 'sync']);
    final written = DateTime.utc(2026, 1, 5, 12).millisecondsSinceEpoch;
    expect(rows.first.time, formatTimestamp(written, const Locale('en')));
    final metric = t.widget<HubMetricSpark>(
      find.descendant(
        of: HubOverviewFinders.metric,
        matching: find.byType(HubMetricSpark),
      ),
    );
    expect(metric.label, 'sync');
  });

  testWidgets('the first card of every column stands on one line', (t) async {
    t.view.physicalSize = const Size(1200, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: Scaffold(
          body: HubViewBoard(
            composer: const SizedBox(height: 40),
            package: const {
              'data': {'view': 'HubWhole'},
              'widgets': [
                {
                  'type': 'TaskCard',
                  'role': 'kanban',
                  'data': {
                    'columns': {
                      'open': [
                        {'id': 'a', 'title': 'open'},
                        {'id': 'b', 'title': 'work', 'column': 'work'},
                        {'id': 'c', 'title': 'review', 'column': 'review'},
                      ],
                      'closed': [
                        {'id': 'd', 'title': 'closed'},
                      ],
                    },
                  },
                },
              ],
            },
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    await t.tap(HubOverviewFinders.closedToggle);
    await t.pumpAndSettle();

    double top(Finder column) => t
        .getTopLeft(
          find.descendant(of: column, matching: find.byType(HubTaskCard)).first,
        )
        .dy;
    final tops = [
      for (final column in [
        HubOverviewFinders.columnOpen,
        HubOverviewFinders.columnWork,
        HubOverviewFinders.columnReview,
        HubOverviewFinders.columnClosed,
      ])
        top(column),
    ];
    expect(tops.toSet(), hasLength(1), reason: '$tops');
  });

  for (final width in [390.0, 320.0]) {
    testWidgets('the four column filters stand in one line at $width', (
      t,
    ) async {
      await _open(
        t,
        File(
          'test/widgets/hub/fixtures/hub_view_package.json',
        ).readAsBytesSync(),
      );
      t.view.physicalSize = Size(width, 4000);
      await t.pumpAndSettle();
      final chips = find.byType(FilterChip);
      expect(chips, findsNWidgets(4));
      expect({
        for (var i = 0; i < 4; i++) t.getTopLeft(chips.at(i)).dy,
      }, hasLength(1));
      expect(t.takeException(), isNull);
    });
  }

  for (final (width, language) in [
    (390.0, 'ru'),
    (1280.0, 'ru'),
    (1280.0, 'en'),
  ]) {
    testWidgets('a described board at $width in $language', (t) async {
      t.view.physicalSize = Size(width, 1600);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pumpWidget(
        MaterialApp(
          locale: Locale(language),
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: Scaffold(
            body: HubViewBoard(package: _described(), openCount: 6),
          ),
        ),
      );
      await t.pumpAndSettle();
      final ru = language == 'ru';
      final build = ru ? 'Ожидает сборки и тестов' : 'Awaiting build and tests';
      final external = ru
          ? 'Внешнее ревью: ждёт billing'
          : 'External review: waits billing';
      final board = _read(t, FleetHubFinders.hubBoard);
      expect(board, contains(build));
      // the mark stands in place of the old review marks, in the app's words
      expect(_read(t, HubOverviewFinders.cardMarkByKey('t1:0')), external);
      expect(find.byType(HubReviewMarks), findsNothing);
      if (width > 700) {
        for (final (column, title) in [
          (HubOverviewFinders.columnOpen, 'plain'),
          (HubOverviewFinders.columnOpen, 'elsewhere'),
          (HubOverviewFinders.columnWork, 'returned'),
          (HubOverviewFinders.columnReview, 'handed in'),
          (HubOverviewFinders.columnCi, 'building'),
        ]) {
          expect(_read(t, column), contains(title), reason: title);
        }
        expect(
          _read(t, HubOverviewFinders.cardMarkByKey('t2:0')),
          ru ? 'сборка красная' : 'build red',
        );
      }
      expect(t.takeException(), isNull);
    });
  }

  testWidgets('more columns than the window holds scroll sideways', (t) async {
    t.view.physicalSize = const Size(1000, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final package = {
      'widgets': [
        {
          'type': 'TaskCard',
          'data': {
            'board': {
              'columns': [
                for (var i = 0; i < 8; i++)
                  {
                    'id': 'c$i',
                    'title': {'en': 'Awaiting something long $i'},
                  },
              ],
            },
            'columns': {
              'open': [
                for (var i = 0; i < 8; i++)
                  {
                    'id': 't$i',
                    'column': 'c$i',
                    'marks': [
                      {
                        'text': {'en': 'mark $i'},
                      },
                    ],
                  },
              ],
              'closed': <Object?>[],
            },
          },
        },
      ],
    };
    await t.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: Scaffold(body: HubViewBoard(package: package)),
      ),
    );
    await t.pumpAndSettle();
    final cards = find.byType(HubTaskCard);
    expect(t.getSize(cards.first).width, greaterThan(150));
    final last = HubOverviewFinders.cardMarkByKey('t7:0');
    await t.scrollUntilVisible(
      last,
      300,
      scrollable: find.byWidgetPredicate(
        (w) => w is Scrollable && w.axisDirection == AxisDirection.right,
      ),
    );
    expect(last.hitTestable(), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('the package names a status, a priority and a kind', (t) async {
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
                    {
                      'id': 't1',
                      'status': 'parked',
                      'statusWord': {'en': 'Parked'},
                      'priority': 'urgent',
                      'priorityWord': {'en': 'Urgent'},
                    },
                  ],
                  'closed': <Object?>[],
                },
              },
            },
            {
              'type': 'JournalRow',
              'data': {
                'entries': [
                  {
                    'kind': 'shipped',
                    'kindWord': {'en': 'Shipped'},
                    'text': 'x',
                  },
                ],
              },
            },
          ],
        }),
      ),
    );
    expect(_read(t, HubOverviewFinders.cardStatusByKey('t1')), 'Parked');
    expect(
      t
          .widget<BCIcon>(
            find.descendant(
              of: HubOverviewFinders.cardPriorityByKey('t1'),
              matching: find.byType(BCIcon),
              matchRoot: true,
            ),
          )
          .semanticLabel,
      'Urgent',
    );
    expect(_read(t, FleetHubFinders.hubBoard), contains('Shipped'));
  });

  testWidgets('a repeated column is dropped, and there is a most', (t) async {
    t.view.physicalSize = const Size(5000, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final package = {
      'widgets': [
        {
          'type': 'TaskCard',
          'data': {
            'board': {
              'columns': [
                {
                  'id': 'open',
                  'title': {'en': 'First word'},
                },
                {
                  'id': 'open',
                  'title': {'en': 'Second word'},
                },
                for (var i = 0; i < 100; i++)
                  {
                    'id': 'c$i',
                    'title': {'en': 'c$i'},
                  },
              ],
            },
            'columns': {
              'open': [
                {'id': 't1'},
              ],
              'closed': <Object?>[],
            },
          },
        },
      ],
    };
    await t.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: Scaffold(body: HubViewBoard(package: package)),
      ),
    );
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
    final board = _read(t, FleetHubFinders.hubBoard);
    expect(board, contains('First word'));
    expect(board, isNot(contains('Second word')));
    // sixteen columns: the first word of `open` and fifteen of the rest
    expect(board, contains('c14'));
    expect(board, isNot(contains('c15')));
  });
}
