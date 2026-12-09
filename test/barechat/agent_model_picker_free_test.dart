import 'package:barechat/barechat/agent/domain/agent_provider.dart';
import 'package:barechat/barechat/agent/ui/model_picker.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

// A fake /models list: ids come from the provider, none is hardcoded in the app.
const _listed = ['acme/a:free', 'acme/b', 'acme/c:free', 'acme/d'];

Future<void> _open(
  WidgetTester tester,
  AgentProvider p,
  void Function(String?) got,
) async {
  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      home: Builder(
        builder: (context) => TextButton(
          onPressed: () async => got(
            await showAgentModelPicker(context, models: _listed, provider: p),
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
  testWidgets('OpenRouter: Free section lists only the free ids; picking one returns it', (tester) async {
    String? got;
    await _open(tester, AgentProvider.openrouter, (v) => got = v);
    expect(find.text('Free'), findsOneWidget);
    final freeY = tester.getTopLeft(find.text('Free')).dy;
    for (final m in ['acme/a:free', 'acme/c:free']) {
      final y = tester.getTopLeft(find.byKey(AgentChatKeys.agentModelOption(m))).dy;
      expect(y, greaterThan(freeY), reason: '$m under the Free heading');
    }
    // Paid ids are listed after the free ones, never above the heading.
    for (final m in ['acme/b', 'acme/d']) {
      final y = tester.getTopLeft(find.byKey(AgentChatKeys.agentModelOption(m))).dy;
      expect(y, greaterThan(tester.getTopLeft(find.byKey(AgentChatKeys.agentModelOption('acme/c:free'))).dy));
    }
    await tester.tap(find.byKey(AgentChatKeys.agentModelOption('acme/c:free')));
    await tester.pumpAndSettle();
    expect(got, 'acme/c:free');
  });

  testWidgets('Go: no Free section even if an id looks free', (tester) async {
    await _open(tester, AgentProvider.openCodeGo, (_) {});
    expect(find.text('Free'), findsNothing);
    expect(find.byKey(AgentChatKeys.agentModelOption('acme/a:free')), findsOneWidget);
  });
}
