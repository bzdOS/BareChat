// The "Show more" / "Show less" toggle of a truncated message follows the
// app locale.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/widgets/message_bubble.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await BareChatBackend().init();
  });

  testWidgets('truncated message toggle is Russian under ru', (t) async {
    t.view.physicalSize = const Size(800, 30000);
    t.view.devicePixelRatio = 1.0;
    addTearDown(t.view.reset);
    final body = List.filled(60, 'длинная строка сообщения').join('\n');
    await t.pumpWidget(MaterialApp(
      locale: const Locale('ru'),
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      home: Scaffold(
        body: SingleChildScrollView(
          child: BCMessageBubble(
            event: BCEvent(
              'm1',
              senderId: '@bob:example.org',
              messageType: 'm.text',
              eventType: 'm.room.message',
              body: body,
              originServerTs: 1700000000000,
            ),
            roomId: '!r:example.org',
            outgoing: false,
            reactions: const [],
            resolveMxc: (s) => s,
            onReact: (_) {},
            onDelete: () {},
          ),
        ),
      ),
    ));
    await t.pumpAndSettle();
    expect(find.text('Показать больше'), findsOneWidget);
    expect(find.text('Show more'), findsNothing);
    // Invoked directly: the bubble's double-tap gesture wins the arena over a
    // synthetic single tap in the test harness.
    t
        .widget<TextButton>(find.widgetWithText(TextButton, 'Показать больше'))
        .onPressed!();
    await t.pump();
    expect(find.text('Показать меньше'), findsOneWidget);
  });
}
