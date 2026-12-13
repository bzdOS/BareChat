// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:barechat/widgets/hub/hub_widget_library.dart';
import 'package:barechat/widgets/hub/hub_widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rfw/rfw.dart';

Widget _wrap(Widget child, Brightness brightness) {
  final p = brightness == Brightness.dark ? BCTokens.dark : BCTokens.light;
  return MaterialApp(
    theme: ThemeData(
      brightness: brightness,
      scaffoldBackgroundColor: p.bg,
      colorScheme: brightness == Brightness.dark
          ? ColorScheme.dark(surface: p.sur, primary: p.acc)
          : ColorScheme.light(surface: p.sur, primary: p.acc),
      useMaterial3: true,
    ),
    home: Scaffold(
      backgroundColor: p.bg,
      body: Center(child: Padding(padding: const EdgeInsets.all(16), child: child)),
    ),
  );
}

void main() {
  group('hub widget contract', () {
    test('version constants match ADR §3.1', () {
      expect(hubWidgetLibraryName, 'ui.widgets');
      expect(hubWidgetSetVersion, '1.0.0');
      expect(hubWidgetSetVersionNum, 10000);
      expect(hubWidgetSetVersionNum, 1 * 10000 + 0 * 100 + 0);
    });

    test('library registers expected names', () {
      final lib = createHubWidgetLibrary();
      final names = lib.widgets.keys.toSet();
      expect(names, containsAll(<String>{
        'TaskCard', 'kanbanCard', 'StatusChip', 'attemptChip', 'JournalRow',
        'PresenceStrip', 'PresencePill', 'SyncChip', 'LawsCard', 'MetricSpark',
        'TaskStepper', 'HubColumn', 'HubRow', 'HubGrid', 'HubList',
      }));
    });
  });

  group('HubTaskCard', () {
    for (final brightness in Brightness.values) {
      testWidgets('renders ${brightness.name}', (tester) async {
        await tester.pumpWidget(_wrap(
          const SizedBox(width: 280, child: HubTaskCard(
            id: 'T-42', title: 'Widget vocabulary', priority: 'high',
            assignee: 'alex', dep: 'T-41', live: true,
          )),
          brightness,
        ));
        expect(find.text('Widget vocabulary'), findsOneWidget);
        expect(find.text('T-42'), findsOneWidget);
        await expectLater(find.byType(HubTaskCard),
            matchesGoldenFile('goldens/task_card_${brightness.name}.png'));
      });
    }
  });

  group('StatusChip/attemptChip', () {
    for (final brightness in Brightness.values) {
      testWidgets('renders ${brightness.name}', (tester) async {
        await tester.pumpWidget(_wrap(
          const SizedBox(width: 320, child: HubStatusChip(
            kind: 'lead', title: 'Попытка', body: 'Сняли таймлайн', time: '15:40',
          )),
          brightness,
        ));
        expect(find.text('lead'), findsOneWidget);
        expect(find.text('Попытка'), findsOneWidget);
        await expectLater(find.byType(HubStatusChip),
            matchesGoldenFile('goldens/status_chip_${brightness.name}.png'));
      });
    }
  });

  group('JournalRow', () {
    for (final brightness in Brightness.values) {
      testWidgets('renders ${brightness.name}', (tester) async {
        await tester.pumpWidget(_wrap(
          const SizedBox(width: 420, child: HubJournalRow(
            kind: 'факт', text: 'Инвентарь принят', time: '15:06',
          )),
          brightness,
        ));
        expect(find.text('факт'), findsOneWidget);
        await expectLater(find.byType(HubJournalRow),
            matchesGoldenFile('goldens/journal_row_${brightness.name}.png'));
      });
    }
  });

  group('PresenceStrip', () {
    for (final brightness in Brightness.values) {
      testWidgets('renders ${brightness.name}', (tester) async {
        await tester.pumpWidget(_wrap(
          SizedBox(width: 360, child: HubPresenceStrip(people: const [
            {'name': 'dev', 'state': 'working', 'kind': 'agent'},
            {'name': 'head', 'state': 'waiting', 'kind': 'role'},
          ])),
          brightness,
        ));
        expect(find.text('dev'), findsOneWidget);
        expect(find.text('head'), findsOneWidget);
        await expectLater(find.byType(HubPresenceStrip),
            matchesGoldenFile('goldens/presence_strip_${brightness.name}.png'));
      });
    }
  });

  group('SyncChip', () {
    for (final brightness in Brightness.values) {
      testWidgets('renders ${brightness.name}', (tester) async {
        await tester.pumpWidget(_wrap(
          const HubSyncChip(mode: 'relay', text: 'relay · 12s'),
          brightness,
        ));
        expect(find.textContaining('relay'), findsOneWidget);
        await expectLater(find.byType(HubSyncChip),
            matchesGoldenFile('goldens/sync_chip_${brightness.name}.png'));
      });
    }
  });

  group('LawsCard', () {
    for (final brightness in Brightness.values) {
      testWidgets('renders ${brightness.name}', (tester) async {
        await tester.pumpWidget(_wrap(
          const SizedBox(width: 320, child: HubLawsCard(laws: [
            'Не пушить в master',
            'Frozen пути не трогать',
          ])),
          brightness,
        ));
        expect(find.text('Законы'), findsOneWidget);
        await expectLater(find.byType(HubLawsCard),
            matchesGoldenFile('goldens/laws_card_${brightness.name}.png'));
      });
    }
  });

  group('MetricSpark', () {
    for (final brightness in Brightness.values) {
      testWidgets('renders ${brightness.name}', (tester) async {
        await tester.pumpWidget(_wrap(
          const HubMetricSpark(label: 'RTT', values: [1, 3, 2, 5, 4, 7, 6], tone: 'acc'),
          brightness,
        ));
        expect(find.text('RTT'), findsOneWidget);
        await expectLater(find.byType(HubMetricSpark),
            matchesGoldenFile('goldens/metric_spark_${brightness.name}.png'));
      });
    }
  });

  group('TaskStepper', () {
    for (final brightness in Brightness.values) {
      testWidgets('renders ${brightness.name}', (tester) async {
        await tester.pumpWidget(_wrap(
          const HubTaskStepper(steps: ['Открыта', 'В работе', 'Ревью', 'Готово'], currentIndex: 1),
          brightness,
        ));
        expect(find.text('В работе'), findsOneWidget);
        await expectLater(find.byType(HubTaskStepper),
            matchesGoldenFile('goldens/task_stepper_${brightness.name}.png'));
      });
    }
  });

  group('containers', () {
    for (final brightness in Brightness.values) {
      testWidgets('renders ${brightness.name}', (tester) async {
        await tester.pumpWidget(_wrap(
          const SizedBox(width: 320, child: HubColumn(gap: 6, children: [
            HubRowWrap(gap: 6, children: [Text('A'), Text('B')]),
            HubGrid(columns: 2, gap: 6, children: [Text('C'), Text('D')]),
          ])),
          brightness,
        ));
        expect(find.text('A'), findsOneWidget);
        expect(find.text('D'), findsOneWidget);
        await expectLater(find.byType(HubColumn),
            matchesGoldenFile('goldens/containers_${brightness.name}.png'));
      });
    }
  });
}
