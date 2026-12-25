// covers: REQ-E2EE-004
//
// The per-message encryption indicator is a quiet lock icon with no visible
// word; its screen-reader label is the localized "encrypted" string. The
// delivered tick is likewise an icon whose label is a localized string.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/widgets/message_bubble.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart' show ChatKeys;
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'support/glyph_finder.dart';

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await BareChatBackend().init();
    await initializeDateFormatting();
  });

  Widget bubble({required bool encrypted, bool outgoing = false}) {
    final e = BCEvent(
      '1',
      senderId: '@alice:example.org',
      senderName: 'Alice',
      body: 'hello there',
      messageType: 'm.text',
      eventType: 'm.room.message',
      originServerTs: DateTime.now().millisecondsSinceEpoch,
    );
    return MaterialApp(
      locale: const Locale('ru'),
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      home: Scaffold(
        body: SingleChildScrollView(
          child: BCMessageBubble(
            event: e,
            roomId: '!room:example.org',
            outgoing: outgoing,
            reactions: const [],
            resolveMxc: (s) => s,
            encrypted: encrypted,
            deliveryState: BCDeliveryState.delivered,
            onReact: (_) {},
            onDelete: () {},
          ),
        ),
      ),
    );
  }

  testWidgets('encrypted bubble: lock icon, label by semantics, no word', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await tester.pumpWidget(bubble(encrypted: true));
    await tester.pumpAndSettle();

    expect(findGlyph(BCIcons.lock), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('Зашифровано')), findsOneWidget);
    expect(find.textContaining('Зашифровано'), findsNothing);
    expect(find.textContaining('Encrypted'), findsNothing);
    handle.dispose();
  });

  testWidgets('unencrypted bubble: no lock, no label', (tester) async {
    final handle = tester.ensureSemantics();
    await tester.pumpWidget(bubble(encrypted: false));
    await tester.pumpAndSettle();

    expect(findGlyph(BCIcons.lock), findsNothing);
    expect(find.bySemanticsLabel(RegExp('Зашифровано')), findsNothing);
    handle.dispose();
  });

  testWidgets('delivered tick is an icon with a semantics label, no word', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await tester.pumpWidget(bubble(encrypted: true, outgoing: true));
    await tester.pumpAndSettle();

    expect(find.byKey(ChatKeys.xTickDelivered), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('Доставлено собеседнику')), findsOneWidget);
    expect(find.textContaining('Доставлено'), findsNothing);
    handle.dispose();
  });
}
