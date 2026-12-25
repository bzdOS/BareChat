// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_AI_HEADER
// module: test/widgets/hub/hub_real_size_test
// purpose: The hub page on a hub of a working fleet's size (35 projects, 150
//   participants, 400 tasks, 200 journal lines, all made up): the presence
//   strip is bounded, journal kinds stay words of their own in the panel and in
//   the window, the project list keeps its rows on a low window, the new task
//   field outlives the first task, the top row holds large text.
// END_AI_HEADER
import 'dart:async';
import 'dart:convert';

import 'package:barechat/barechat/agent/hub/hub_overview_page.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/widgets/hub/hub_widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../mocks/fake_hub_core.dart';

const _kinds = [
  'blocked',
  'need',
  'verdict',
  'handoff',
  'broken',
  'decision',
  'done',
  'note',
  'sync',
];

/// The view as the plugin sends it: a column it has nothing for is not sent.
class _Fleet extends FakeHub {
  _Fleet({this.people = 150, bool empty = false}) {
    projects.clear();
    for (var i = 0; i < 35; i++) {
      final slug = 'project-${'$i'.padLeft(2, '0')}';
      projects[slug] = slug;
    }
    if (!empty) {
      for (var i = 0; i < 400; i++) {
        tasks.add({
          'id': 't$i',
          'title': 'Made up task number $i with a title of a usual length',
          'project': i < 160
              ? 'project-00'
              : 'project-${'${1 + i % 34}'.padLeft(2, '0')}',
          'closed': i >= 100 && i < 160,
        });
      }
    }
    state = {'state': 'synced', 'joined': true, 'at': 86400};
  }

  final int people;

  @override
  Future<String> invoke(String symbol, List<String> args) async {
    if (symbol != 'barechat_hub_view') return super.invoke(symbol, args);
    calls.add((symbol, args));
    List<Object> column(bool closed) => [
      for (final t in tasks)
        if (t['closed'] == closed && args[0] == '!hub-${t['project']}:hubd')
          {'id': t['id'], 'title': t['title']},
    ].take(100).toList();
    final open = column(false), done = column(true);
    final total = open.length + done.length;
    return jsonEncode({
      'ok': {
        'data': {'view': 'HubWhole'},
        'widgets': [
          if (open.isNotEmpty)
            {
              'type': 'TaskCard',
              'role': 'kanban',
              'data': {
                'tasks': total,
                'columns': {'open': open},
              },
            },
          if (done.isNotEmpty)
            {
              'type': 'TaskCard',
              'role': 'kanban',
              'data': {
                'tasks': total,
                'collapsed': false,
                'columns': {'closed': done},
              },
            },
          {
            'type': 'PresenceStrip',
            'role': 'presence',
            'data': {
              'people': [
                for (var i = 0; i < people; i++)
                  {
                    'name': 'member-${'$i'.padLeft(3, '0')}',
                    // the working ones come last from the hub
                    if (i >= people - 3) 'state': 'working',
                    if (i == people - 4) 'state': 'waiting',
                  },
              ],
            },
          },
          {
            'type': 'LawsCard',
            'role': 'laws',
            'data': {
              'laws': ['Made up law'],
            },
          },
          {
            'type': 'JournalRow',
            'role': 'journal',
            'data': {
              'entries': [
                for (var i = 0; i < 200; i++)
                  {
                    'kind': i == 199 ? 'sync' : _kinds[i % _kinds.length],
                    'agent': 'member-${i % 7}',
                    'text': 'line $i',
                    'ts': 1000 + i * 60,
                  },
              ],
            },
          },
          {
            'type': 'MorningReport',
            'role': 'morning',
            'data': {'closed_today': 12, 'rows': <Object>[]},
          },
          {
            'type': 'WhatsNew',
            'role': 'whatsnew',
            'data': {'rows': <Object>[]},
          },
          {
            'type': 'TempoLine',
            'role': 'tempo',
            'data': {
              'closed': 60,
              'total': 160,
              'per_day': '8.5',
              'span': 7,
              'days': [1, 4, 2, 8],
            },
          },
          {
            'type': 'MachinesPlate',
            'role': 'machines',
            'data': {'n': 4},
          },
        ],
      },
    });
  }
}

Future<void> _open(
  WidgetTester t,
  FakeHub hub,
  Size size, {
  double scale = 1,
  Locale locale = const Locale('en'),
}) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.pumpWidget(
    MaterialApp(
      locale: locale,
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(
          context,
        ).copyWith(textScaler: TextScaler.linear(scale)),
        child: child!,
      ),
      home: HubOverviewPage(core: hub.core()),
    ),
  );
  await t.pumpAndSettle();
}

Finder _id(String id) => find.bySemanticsIdentifier('hub-overview.$id');

/// The words under an element of the schema.
List<String> _said(WidgetTester t, String id) => [
  for (final text in t.widgetList<Text>(
    find.descendant(of: _id(id), matching: find.byType(Text)),
  ))
    text.data ?? '',
];

Future<void> _close(WidgetTester t) => t.tap(
  find.descendant(
    of: find.byType(AlertDialog),
    matching: find.byType(TextButton),
  ),
);

List<(String, String?, String)> _rows(WidgetTester t, Finder within) {
  final rows = find.descendant(
    of: within,
    matching: find.byType(HubJournalRow),
  );
  final found = [
    for (var i = 0; i < rows.evaluate().length; i++)
      (t.getTopLeft(rows.at(i)).dy, t.widget<HubJournalRow>(rows.at(i))),
  ]..sort((a, b) => a.$1.compareTo(b.$1));
  // the window puts the writer before the text
  return [
    for (final (_, r) in found) (r.kind, r.time, r.text.split(' · ').last),
  ];
}

void main() {
  // the words are loaded once: a language loads outside the test's clock
  setUpAll(() async {
    await L10n.delegate.load(const Locale('en'));
    await L10n.delegate.load(const Locale('ru'));
  });

  testWidgets('presence: 5, 40 and 150 participants leave the columns alone', (
    t,
  ) async {
    final heights = <double>[];
    for (final n in [5, 40, 150]) {
      await t.pumpWidget(const SizedBox());
      await _open(t, _Fleet(people: n), const Size(1280, 800));
      expect(t.takeException(), isNull, reason: '$n participants');
      heights.add(t.getSize(_id('column-open')).height);
      final pills = find.byType(HubPresencePill);
      expect(pills.evaluate().length, lessThanOrEqualTo(n == 5 ? 5 : 8));
      final shown = [
        for (var i = 0; i < pills.evaluate().length; i++)
          t.widget<HubPresencePill>(pills.at(i)),
      ];
      if (n == 5) {
        expect(_id('presence-more'), findsNothing);
      } else {
        expect(shown.take(4).map((p) => p.state), [
          'working',
          'working',
          'working',
          'waiting',
        ]);
        expect(_said(t, 'presence-more'), ['${n - shown.length} more']);
        await t.tap(_id('presence-more'));
        await t.pumpAndSettle();
        expect(_id('presence-all'), findsOneWidget);
        final everyone = t.widget<ListView>(
          find.descendant(
            of: _id('presence-all'),
            matching: find.byType(ListView),
          ),
        );
        expect(everyone.semanticChildCount, n);
        await _close(t);
        await t.pumpAndSettle();
      }
    }
    expect(heights.toSet(), hasLength(1), reason: '$heights');
    expect(heights.first, greaterThan(150));
  });

  testWidgets('presence on a phone: the way to the rest is on the screen', (
    t,
  ) async {
    await _open(t, _Fleet(), const Size(390, 844));
    expect(t.takeException(), isNull);
    expect(t.getRect(_id('presence-more')).right, lessThanOrEqualTo(390));
  });

  testWidgets('journal: every kind its own word, an unknown one as it came', (
    t,
  ) async {
    await _open(t, _Fleet(people: 5), const Size(1400, 900));
    final kinds = t
        .widgetList<HubJournalRow>(
          find.byType(HubJournalRow, skipOffstage: false),
        )
        .map((r) => r.kind)
        .toSet();
    expect(kinds, {
      'blocked',
      'need',
      'verdict',
      'handoff',
      'broken',
      'decision',
      'done',
      'note',
      'sync',
    });
  });

  testWidgets('journal: the window reads as the panel does', (t) async {
    await _open(t, _Fleet(people: 5), const Size(1400, 900));
    final panel = _rows(
      t,
      find.ancestor(
        of: find.byType(HubJournalRow),
        matching: find.byType(HubPanel),
      ),
    );
    expect(panel.first.$3, 'line 199');
    await t.tap(_id('nav-journal'));
    await t.pumpAndSettle();
    final window = _rows(t, find.byType(AlertDialog));
    expect(window, isNotEmpty);
    // the same lines, kinds, times and order
    expect(window.take(5), panel.take(5));
    // built as scrolled, not all two hundred
    expect(window.length, lessThan(60));
  });

  for (final height in [560.0, 720.0]) {
    testWidgets('1280x${height.toInt()}: eight projects stay in sight', (
      t,
    ) async {
      await _open(t, _Fleet(), Size(1280, height));
      expect(t.takeException(), isNull);
      final tiles = find.byType(ListTile);
      var whole = 0;
      for (var i = 0; i < tiles.evaluate().length; i++) {
        final r = t.getRect(tiles.at(i));
        final list = t.getRect(
          find.ancestor(of: tiles.at(i), matching: find.byType(ListView)).first,
        );
        if (r.top >= list.top - 0.5 && r.bottom <= list.bottom + 0.5) whole++;
      }
      expect(whole, greaterThanOrEqualTo(8));
      for (final id in ['nav-laws', 'nav-journal']) {
        await t.ensureVisible(_id(id));
        await t.tap(_id(id));
        await t.pumpAndSettle();
        expect(_id('nav-lines'), findsOneWidget, reason: id);
        await _close(t);
        await t.pumpAndSettle();
      }
      expect(find.byType(HubMachinesPlate), findsOneWidget);
    });
  }

  testWidgets('empty project: the field stays with its focus and text', (
    t,
  ) async {
    final hub = _Fleet(people: 5, empty: true);
    await _open(t, hub, const Size(1280, 800));
    final field = find.descendant(
      of: _id('new-task'),
      matching: find.byType(EditableText),
    );
    await t.tap(field);
    await t.enterText(field, 'first task');
    final held = hub.holds['barechat_hub_call'] = Completer<void>();
    await t.testTextInput.receiveAction(TextInputAction.done);
    await t.pump();
    // typed while the hub is still taking the first one
    await t.enterText(field, 'second task');
    hub.holds.remove('barechat_hub_call');
    held.complete();
    await t.pumpAndSettle();
    expect(hub.tasks.single['title'], 'first task');
    expect(_id('column-open'), findsOneWidget);
    expect(field, findsOneWidget);
    final editable = t.widget<EditableText>(field);
    expect(editable.controller.text, 'second task');
    expect(editable.focusNode.hasFocus, isTrue);
    expect(
      t
          .widget<IconButton>(
            find.descendant(
              of: _id('new-task-open'),
              matching: find.byType(IconButton),
            ),
          )
          .tooltip,
      'Close the field',
    );
  });

  for (final width in [920.0, 921.0, 1000.0]) {
    testWidgets('large text at ${width.toInt()}: the top row holds', (t) async {
      for (final locale in const [Locale('en'), Locale('ru')]) {
        await t.pumpWidget(const SizedBox());
        await _open(t, _Fleet(), Size(width, 900), scale: 1.5, locale: locale);
        expect(t.takeException(), isNull, reason: '$locale');
        for (final id in ['morning-report', 'whats-new']) {
          final r = t.getRect(_id(id));
          expect(r.right, lessThanOrEqualTo(width), reason: '$id $locale');
        }
      }
    });
  }

  testWidgets('words: done of all, the count whole, names beside colours', (
    t,
  ) async {
    final semantics = t.ensureSemantics();
    // five participants: an absent one is among those shown
    await _open(t, _Fleet(people: 5), const Size(1000, 800));
    expect(_said(t, 'progress'), ['Done 60/160']);
    // a narrow column shortens the name and keeps the number
    expect(_said(t, 'column-open').join(), contains('· 100'));
    expect(
      find.byWidgetPredicate(
        (w) => w is Semantics && w.properties.label == 'Away',
      ),
      findsWidgets,
    );
    semantics.dispose();
  });
}
