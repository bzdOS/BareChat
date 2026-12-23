// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_AI_HEADER
// module: test/barechat/hub_find_project_test
// purpose: Finding a project of a hub: by name or slug in any case, from the
//   keyboard on a wide screen; which screen gets a strip, a list or a filter;
//   a column the core cut says so.
// END_AI_HEADER
import 'package:barechat/barechat/agent/hub/hub_core.dart';
import 'package:barechat/barechat/agent/hub/hub_overview_page.dart';
import 'package:barechat/barechat/agent/hub/hub_project_list.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../mocks/fake_hub_core.dart';
import 'support/finders.g.dart';

FakeHub _hub(int projects, {int tasks = 0}) {
  final hub = FakeHub()..projects.clear();
  for (var i = 0; i < projects; i++) {
    hub.projects['slug-$i'] = 'Проект $i';
  }
  for (var i = 0; i < tasks; i++) {
    hub.tasks.add({
      'id': 't$i',
      'title': 'task $i',
      'project': 'slug-0',
      'closed': false,
    });
  }
  return hub;
}

Future<void> _open(WidgetTester t, FakeHub hub, Size size) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.pumpWidget(
    MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      home: HubOverviewPage(core: hub.core()),
    ),
  );
  await t.pumpAndSettle();
}

const _wide = Size(1280, 800);
const _phone = Size(390, 780);

String _text(WidgetTester t, Finder at) => t
    .widgetList<Text>(
      find.descendant(of: at, matching: find.byType(Text), matchRoot: true),
    )
    .map((w) => w.data ?? '')
    .join(' ');

Future<void> _key(WidgetTester t, LogicalKeyboardKey key) async {
  await t.sendKeyEvent(key);
  await t.pumpAndSettle();
}

void main() {
  test('a project is found by name or slug, whatever the case', () {
    const rooms = [
      HubRoom('1', 'mrgd', 'Слияния'),
      HubRoom('2', 'bare-chat', 'BareChat'),
    ];
    List<String> ids(String typed) => [
      for (final r in findProjects(rooms, typed, (r) => r.name)) r.id,
    ];
    expect(ids('СЛИЯ'), ['1']);
    expect(ids('MRG'), ['1']);
    expect(ids('chat'), ['2']);
    expect(ids(' '), ['1', '2']);
    expect(ids('нет'), isEmpty);
  });

  testWidgets('the arrows and Enter choose, Esc empties the filter', (t) async {
    await _open(t, _hub(20), _wide);
    final filter = HubOverviewFinders.projectFilter;
    await t.tap(filter);
    await t.enterText(
      find.descendant(of: filter, matching: find.byType(TextField)),
      'проект 1',
    );
    await t.pumpAndSettle();
    // Проект 1, 10, 11 …: the second of them
    await _key(t, LogicalKeyboardKey.arrowDown);
    await _key(t, LogicalKeyboardKey.enter);
    expect(_text(t, HubOverviewFinders.projectHead), 'Проект 10');
    await _key(t, LogicalKeyboardKey.arrowDown);
    await _key(t, LogicalKeyboardKey.arrowUp);
    await _key(t, LogicalKeyboardKey.arrowUp);
    await _key(t, LogicalKeyboardKey.enter);
    expect(_text(t, HubOverviewFinders.projectHead), 'Проект 1');
    await _key(t, LogicalKeyboardKey.escape);
    expect(
      t
          .widget<TextField>(
            find.descendant(of: filter, matching: find.byType(TextField)),
          )
          .controller!
          .text,
      '',
    );
  });

  testWidgets('a short list has no filter, a short strip no sheet', (t) async {
    await _open(t, _hub(12), _wide);
    expect(HubOverviewFinders.projectFilter, findsNothing);
    await t.pumpWidget(const SizedBox());
    await _open(t, _hub(6), _phone);
    expect(HubOverviewFinders.projectCurrent, findsNothing);
    expect(HubOverviewFinders.project, findsWidgets);
    await t.pumpWidget(const SizedBox());
    await _open(t, _hub(7), _phone);
    expect(HubOverviewFinders.project, findsNothing);
    await t.tap(HubOverviewFinders.projectCurrent);
    await t.pumpAndSettle();
    expect(HubOverviewFinders.projectFilter, findsOneWidget);
    expect(HubOverviewFinders.project, findsNWidgets(7));
  });

  testWidgets('a column the core cut says how many of how many', (t) async {
    await _open(t, _hub(1, tasks: 130), const Size(800, 16000));
    expect(_text(t, HubOverviewFinders.moreOpen), 'Shown 100 of 130');
  });
}
