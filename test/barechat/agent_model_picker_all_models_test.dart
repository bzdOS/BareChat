import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:barechat/barechat/agent/ui/model_picker.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart';
import 'package:barechat/l10n/l10n.dart';

Future<void> _open(WidgetTester tester, {String? current}) async {
  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      home: Builder(
        builder: (context) => TextButton(
          onPressed: () => showAgentModelPicker(
            context,
            models: const ['stub-free-a', 'stub-free-b'],
            current: current,
          ),
          child: const Text('open'),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('picker opened on a chat with a model offers every model', (tester) async {
    await _open(tester, current: 'stub-free-b');
    expect(find.byKey(AgentChatKeys.agentModelOption('stub-free-a')), findsOneWidget);
    expect(find.byKey(AgentChatKeys.agentModelOption('stub-free-b')), findsOneWidget);
  });

  testWidgets('typing in the field filters the list', (tester) async {
    await _open(tester, current: 'stub-free-b');
    await tester.enterText(find.byKey(AgentChatKeys.agentModelManual), 'free-a');
    await tester.pumpAndSettle();
    expect(find.byKey(AgentChatKeys.agentModelOption('stub-free-a')), findsOneWidget);
    expect(find.byKey(AgentChatKeys.agentModelOption('stub-free-b')), findsNothing);
  });

  testWidgets('picking the other model returns it', (tester) async {
    String? got;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async => got = await showAgentModelPicker(
              context,
              models: const ['stub-free-a', 'stub-free-b'],
              current: 'stub-free-b',
            ),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(AgentChatKeys.agentModelOption('stub-free-a')));
    await tester.pumpAndSettle();
    expect(got, 'stub-free-a');
  });
}
