// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_AI_HEADER
// module: test/barechat/hub_many_projects_test
// purpose: The hub page over a fleet-sized hub (80 projects, 300 tasks): the
//   side list and the board build only what they show, a scroll step builds
//   only what comes into sight and reads nothing, a tap marks the project at
//   once and the screen is never empty while its view is read.
// intent: counted, not timed: a clock says how loaded the machine is. The
//   frame times are only printed.
// END_AI_HEADER
import 'dart:async';

import 'package:barechat/barechat/agent/hub/hub_overview_page.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/render/hub_view.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rfw/rfw.dart';

import '../mocks/fake_hub_core.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'support/glyph_finder.dart';

FakeHub _fleet() {
  final hub = FakeHub()..projects.clear();
  for (var i = 0; i < 80; i++) {
    hub.projects['p$i'] = 'Project $i';
    hub.open['p$i'] = i == 0 ? 100 : 2;
  }
  // The first project is as full as a view gets (100 open, 20 closed).
  for (var i = 0; i < 300; i++) {
    hub.tasks.add({
      'id': 't$i',
      'title': 'task $i',
      'project': i < 120 ? 'p0' : 'p${1 + i % 79}',
      'closed': i >= 100 && i < 120,
    });
  }
  return hub;
}

ListTile _tile(WidgetTester t, String name) =>
    t.widget<ListTile>(find.widgetWithText(ListTile, name));

Future<int> _timedPump(WidgetTester t) async {
  final watch = Stopwatch()..start();
  await t.pump(const Duration(milliseconds: 16));
  return watch.elapsedMicroseconds;
}

void main() {
  for (final semantics in [true, false]) {
    testWidgets('80 projects and 300 tasks (semantics $semantics)', (t) async {
    t.view.physicalSize = const Size(1280, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final hub = _fleet();
    await t.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: HubOverviewPage(core: hub.core()),
      ),
    );
    await t.pumpAndSettle();
    // Of 80 projects and 120 cards only those in sight and the list's margin.
    final rows = find.byType(ListTile, skipOffstage: false).evaluate().length;
    final cards = find
        .byType(RemoteWidget, skipOffstage: false)
        .evaluate()
        .length;
    // ignore: avoid_print
    print('built: $rows rows of 80, $cards cards of 120');
    expect(rows, inInclusiveRange(1, 29));
    expect(cards, inInclusiveRange(1, 29));
    expect(_tile(t, 'Project 0').selected, isTrue);

    // Scrolling the board and the side list.
    final frames = <int>[];
    final reads = hub.calls.length;
    var built = 0;
    var worst = 0;
    debugOnRebuildDirtyWidget = (e, _) {
      if (e.widget is RemoteWidget || e.widget is ListTile) built++;
    };
    addTearDown(() => debugOnRebuildDirtyWidget = null);
    for (final target in [
      find.byType(HubViewBoard),
      find.widgetWithText(ListTile, 'Project 5'),
    ]) {
      final drag = await t.startGesture(t.getCenter(target));
      for (var i = 0; i < 30; i++) {
        await drag.moveBy(const Offset(0, -40));
        built = 0;
        frames.add(await _timedPump(t));
        worst = built > worst ? built : worst;
      }
      await drag.up();
      await t.pumpAndSettle();
    }
    debugOnRebuildDirtyWidget = null;
    // A step of 40 px brings in at most a row or a card or two.
    // ignore: avoid_print
    print('rows and cards built per scroll step: at most $worst');
    expect(worst, inInclusiveRange(1, 3));
    expect(hub.calls.length, reads, reason: 'scrolling reads nothing');
    frames.sort();
    final median = frames[frames.length ~/ 2];
    final p95 = frames[frames.length * 95 ~/ 100];
    printOnFailure('frames $frames');
    // ignore: avoid_print
    print('scroll frame us: median $median p95 $p95 max ${frames.last}');

    // A tap while the core is still reading the view.
    final next = find.byType(ListTile).at(3);
    final name = (t.widget<ListTile>(next).title! as Text).data!;
    hub.viewing = Completer<void>();
    final rooms = hub.count('barechat_hub_rooms');
    final views = hub.count('barechat_hub_view');
    await t.tap(next);
    final marked = await _timedPump(t);
    expect(_tile(t, name).selected, isTrue);
    expect(find.byType(HubViewBoard), findsOneWidget, reason: 'never empty');
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(hub.count('barechat_hub_rooms'), rooms);
    expect(hub.count('barechat_hub_view'), views + 1, reason: 'one view is read');

    final watch = Stopwatch()..start();
    hub.viewing!.complete();
    hub.viewing = null;
    await t.pump();
    await t.pump();
    // ignore: avoid_print
    print(
      'project switch ms: marked ${marked ~/ 1000}, '
      'view drawn ${watch.elapsedMilliseconds} after the core answered',
    );
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(find.text('task 0'), findsNothing);

    // Back to the full project: drawn from what was read, before the core.
    await t.pumpAndSettle();
    final list = t.widget<ListView>(
      find.ancestor(
        of: find.byType(ListTile).first,
        matching: find.byType(ListView),
      ),
    );
    list.controller!.jumpTo(0);
    await t.pumpAndSettle();
    hub.viewing = Completer<void>();
    await t.tap(find.widgetWithText(ListTile, 'Project 0'));
    final full = await _timedPump(t);
    // ignore: avoid_print
    print('full project (120 cards) drawn in ${full ~/ 1000} ms');
    expect(find.text('task 0'), findsOneWidget);
    hub.viewing!.complete();
    await t.pumpAndSettle();

    // The core moves the open project down its order: it stays in sight.
    final first = hub.projects.remove('p0')!;
    hub.projects['p0'] = first;
    await t.pump(const Duration(seconds: 1));
    // a wide window keeps the new task field behind the open column's plus
    if (findGlyph(BCIcons.plus).evaluate().isNotEmpty) {
      await t.tap(findGlyph(BCIcons.plus));
      await t.pumpAndSettle();
    }
    await t.enterText(find.byType(TextField).last, 'one more');
    await t.testTextInput.receiveAction(TextInputAction.done);
    await t.pumpAndSettle();
    expect(find.widgetWithText(ListTile, 'Project 0'), findsOneWidget);
    expect(t.takeException(), isNull);
    }, semanticsEnabled: semantics);
  }
}
