// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// The task window in Russian on a narrow screen with large type. Its own file:
// a second language loaded in one test process never finishes loading.
import 'package:barechat/barechat/agent/hub/hub_overview_page.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/widgets/hub/hub_widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../mocks/fake_hub_core.dart';

Finder _id(String id) => find.bySemanticsIdentifier(id);

String _read(WidgetTester t, Finder f) => t
    .widgetList<Text>(
      find.descendant(of: f, matching: find.byType(Text), matchRoot: true),
    )
    .map((w) => w.data ?? w.textSpan?.toPlainText())
    .join('\n');

Future<void> _openPage(
  WidgetTester t,
  FakeHub hub, {
  required Size size,
}) async {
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

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  for (final (language, partial) in const [('ru', true)]) {
    testWidgets('a tapped card shows the whole task, narrow with large type '
        '($language, ${partial ? 'plugin without task_get' : 'full text'})', (
      t,
    ) async {
      final long = 'first line\n${'word ' * 400}the end';
      final cut = long.substring(0, 160);
      final hub = FakeHub()
        ..tasks.add({
          'id': 't1',
          'title': cut,
          'project': 'home',
          'closed': false,
        })
        ..fullTexts = partial ? null : {'t1': long};
      t.platformDispatcher.textScaleFactorTestValue = 2;
      t.platformDispatcher.localesTestValue = [Locale(language)];
      addTearDown(t.platformDispatcher.clearAllTestValues);
      await _openPage(t, hub, size: const Size(360, 800));
      await t.tap(find.byType(HubTaskCard));
      await t.pumpAndSettle();
      final shown = t
          .widget<SelectableText>(
            find.descendant(
              of: _id(HubOverviewIds.taskText),
              matching: find.byType(SelectableText),
            ),
          )
          .data;
      expect(shown, partial ? cut : long);
      expect(
        _id(HubOverviewIds.taskTextPartial),
        partial ? findsOneWidget : findsNothing,
      );
      expect(_read(t, _id(HubOverviewIds.taskMeta)), startsWith('t1'));
      expect(_id(HubOverviewIds.taskStatus), findsNWidgets(5));
      // the last of the five: closed
      final status = _id(HubOverviewIds.taskStatus).last;
      await t.ensureVisible(status);
      await t.tap(status);
      await t.pumpAndSettle();
      expect(_id(HubOverviewIds.columnOpen), findsNothing);
      expect(t.takeException(), isNull);
    });
  }
}
