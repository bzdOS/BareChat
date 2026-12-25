// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Message bubble labels, colours and localization.
// Each group is one former test file; the group name is the old file name.
import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/widgets/bc_hover_tip.dart';
import 'package:barechat/barechat/ui/widgets/message_bubble.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'support/glyph_finder.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';

// --- message_bubble_sender_displayname_test.dart ---
Widget _bubble(String? display) {
  final e = BCEvent(
    '1',
    senderId: '@ilya:example.org',
    messageType: 'm.text',
    eventType: 'm.room.message',
    body: 'hello',
    originServerTs: DateTime.now().millisecondsSinceEpoch,
  );
  return MaterialApp(
    home: Scaffold(
      body: SizedBox(
        width: 600,
        child: BCMessageBubble(
          event: e,
          roomId: '!r:example.org',
          outgoing: false,
          reactions: const [],
          resolveMxc: (s) => s,
          onReact: (_) {},
          onDelete: () {},
          senderDisplayName: display,
        ),
      ),
    ),
  );
}

void main() {
  // Deferred locale libraries: load them once on real time so a group that
  // runs after another locale's group does not race the first frame.
  setUpAll(() async {
    await L10n.delegate.load(const Locale('ru'));
    await L10n.delegate.load(const Locale('en'));
  });

  group('message_bubble_direction_label_l10n_test.dart', () {
    TestWidgetsFlutterBinding.ensureInitialized();

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      await BareChatBackend().init(dbPath: null);
    });
    tearDown(BareChatBackend.resetBackend);

    Future<List<String>> labels(
      WidgetTester tester, {
      required bool outgoing,
    }) async {
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('ru'),
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: Scaffold(
            body: BCMessageBubble(
              event: BCEvent(
                r'$m1',
                senderId: outgoing ? '@me:localhost' : '@bob:localhost',
                body: 'hi',
                messageType: 'm.text',
                eventType: 'm.room.message',
                originServerTs: 1700000000000,
                status: BCEventStatus.sent,
              ),
              roomId: '!r:localhost',
              outgoing: outgoing,
              reactions: const [],
              onReact: (_) {},
              onDelete: () {},
              resolveMxc: (s) => s,
              isImage: false,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final out = <String>[];
      void walk(SemanticsNode n) {
        if (n.label.contains('Получено') || n.label.contains('Отправлено')) {
          out.add(n.label);
        }
        n.visitChildren((c) {
          walk(c);
          return true;
        });
      }

      walk(tester.getSemantics(find.byType(BCMessageBubble)));
      handle.dispose();
      return out;
    }

    testWidgets('incoming row label is Russian, not English', (tester) async {
      final l = await labels(tester, outgoing: false);
      expect(
        l,
        isNotEmpty,
        reason: 'no semantics node carries the sent/received line',
      );
      for (final s in l) {
        expect(s, contains('Получено'));
        expect(s, isNot(contains('Received')));
        expect(s, isNot(contains('tap to view')));
      }
    });

    testWidgets('outgoing row label is Russian, not English', (tester) async {
      final l = await labels(tester, outgoing: true);
      expect(
        l,
        isNotEmpty,
        reason: 'no semantics node carries the sent/received line',
      );
      for (final s in l) {
        expect(s, contains('Отправлено'));
        expect(s, isNot(contains('Sent')));
      }
    });
  });

  group('message_bubble_encrypted_label_color_test.dart', () {
    TestWidgetsFlutterBinding.ensureInitialized();

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      await BareChatBackend().init(dbPath: null);
    });
    tearDown(BareChatBackend.resetBackend);

    Future<void> pump(
      WidgetTester tester,
      ThemeData theme,
      bool outgoing,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: Scaffold(
            body: BCMessageBubble(
              event: BCEvent(
                r'$e1',
                senderId: outgoing ? '@me:localhost' : '@you:localhost',
                body: 'hi',
                messageType: 'm.text',
                eventType: 'm.room.message',
                originServerTs: 1700000000000,
                status: BCEventStatus.sent,
              ),
              roomId: '!r:localhost',
              outgoing: outgoing,
              encrypted: true,
              reactions: const [],
              onReact: (_) {},
              onDelete: () {},
              resolveMxc: (s) => s,
              isImage: false,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    for (final theme in [ThemeData.light(), ThemeData.dark()]) {
      final name = theme.brightness.name;
      testWidgets('outgoing Encrypted lock uses the design ink ($name)', (
        tester,
      ) async {
        await pump(tester, theme, true);
        // The visible word is gone; the lock keeps a screen-reader label.
        expect(find.text('Encrypted'), findsNothing);
        final icon = tester.widget<BCIcon>(findGlyph(BCIcons.lock));
        expect(icon.semanticLabel, 'Encrypted');
        // Design system 0.9: outgoing bubbles are soft-accent filled, so
        // content is drawn in the palette ink.
        expect(icon.color, BCPalette.of(tester.element(findGlyph(BCIcons.lock))).ink);
      });

      testWidgets('incoming Encrypted lock is unchanged ($name)', (
        tester,
      ) async {
        await pump(tester, theme, false);
        expect(find.text('Encrypted'), findsNothing);
        final icon = tester.widget<BCIcon>(findGlyph(BCIcons.lock));
        expect(icon.semanticLabel, 'Encrypted');
        expect(icon.color, theme.colorScheme.onSurfaceVariant);
      });
    }
  });

  group('message_bubble_file_l10n_test.dart', () {
    TestWidgetsFlutterBinding.ensureInitialized();

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      await BareChatBackend().init(dbPath: null);
    });
    tearDown(BareChatBackend.resetBackend);

    testWidgets('file bubble tooltips and filename fallback are Russian', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('ru'),
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: Scaffold(
            body: BCMessageBubble(
              event: BCEvent(
                r'$f1',
                senderId: '@bob:localhost',
                body: null,
                messageType: 'm.file',
                eventType: 'm.room.message',
                originServerTs: 1700000000000,
                status: BCEventStatus.sent,
                content: {
                  'msgtype': 'm.file',
                  'url': 'mxc://localhost/abc',
                  'info': {'size': 2048, 'mimetype': 'application/pdf'},
                },
              ),
              roomId: '!r:localhost',
              outgoing: false,
              reactions: const [],
              onReact: (_) {},
              onDelete: () {},
              resolveMxc: (s) => s,
              isImage: false,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final msgs = [
        ...tester
            .widgetList<Tooltip>(find.byType(Tooltip))
            .map((t) => t.message ?? ''),
        ...tester
            .widgetList<BCHoverTip>(find.byType(BCHoverTip))
            .map((t) => t.message),
      ];
      expect(
        msgs.any((m) => m.startsWith('Тип файла: ')),
        isTrue,
        reason: '$msgs',
      );
      expect(
        msgs.any((m) => m.startsWith('Размер файла: ')),
        isTrue,
        reason: '$msgs',
      );
      expect(
        msgs.any((m) => m.startsWith('File type') || m.startsWith('File size')),
        isFalse,
        reason: '$msgs',
      );
      expect(find.text('Файл'), findsWidgets);
      expect(find.text('File'), findsNothing);
    });
  });

  group('message_bubble_misc_l10n_test.dart', () {
    TestWidgetsFlutterBinding.ensureInitialized();

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      await BareChatBackend().init(dbPath: null);
    });
    tearDown(BareChatBackend.resetBackend);

    testWidgets('context menu font size line is Russian', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1200, 2400));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('ru'),
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: Scaffold(
            body: BCMessageBubble(
              event: BCEvent(
                r'$t1',
                senderId: '@bob:localhost',
                body: 'hello',
                messageType: 'm.text',
                eventType: 'm.room.message',
                originServerTs: 1700000000000,
                status: BCEventStatus.sent,
                content: {'msgtype': 'm.text', 'body': 'hello'},
              ),
              roomId: '!r:localhost',
              outgoing: false,
              reactions: const [],
              onReact: (_) {},
              onDelete: () {},
              resolveMxc: (s) => s,
              isImage: false,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final semantics = tester.ensureSemantics();
      final node = tester.getSemantics(find.text('hello'));
      tester.binding.pipelineOwner.semanticsOwner!.performAction(
        node.id,
        SemanticsAction.longPress,
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      tester.takeException(); // pre-existing sheet overflow, not under test
      expect(find.textContaining('Шрифт: '), findsOneWidget);
      expect(find.textContaining('Font: '), findsNothing);
      semantics.dispose();
    });

    testWidgets('remaining bubble strings resolve to Russian', (tester) async {
      late L10n l;
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('ru'),
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: Builder(
            builder: (c) {
              l = L10n.of(c);
              return const SizedBox();
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(l.messageBubbleSaveFailed('x'), 'Не удалось сохранить: x');
      expect(l.messageBubbleRetryAttempt(2), 'Попытка 2');
      expect(
        l.messageBubbleSpeedTooltip('1.5'),
        'Скорость: 1.5× — нажмите для смены',
      );
      expect(
        l.messageBubbleLocationAccuracyTooltip('±5 м'),
        'Точность местоположения: ±5 м',
      );
      expect(l.messageBubbleShowPreview('a.org'), 'Показать превью · a.org');
      expect(l.imagePreviewSavedTo('/p'), startsWith('Сохранено'));
    });
  });

  group('message_bubble_sender_displayname_test.dart', () {
    TestWidgetsFlutterBinding.ensureInitialized();
    setUpAll(() async {
      SharedPreferences.setMockInitialValues({});
      await BareChatBackend().init();
    });

    testWidgets('header shows the member display name, not the localpart', (
      t,
    ) async {
      await t.pumpWidget(_bubble('Илья Петров'));
      await t.pump();
      expect(find.text('Илья Петров'), findsOneWidget);
      expect(find.text('ilya'), findsNothing);
    });

    testWidgets('header falls back to the localpart without a display name', (
      t,
    ) async {
      await t.pumpWidget(_bubble(null));
      await t.pump();
      expect(find.text('ilya'), findsOneWidget);
    });
  });

  group('message_bubble_spoken_label_test.dart', () {
    TestWidgetsFlutterBinding.ensureInitialized();

    setUpAll(() async {
      SharedPreferences.setMockInitialValues({});
      await BareChatBackend().init();
      await initializeDateFormatting();
    });

    for (final outgoing in [false, true]) {
      testWidgets('bubble node starts with the message text, no raw ID, action '
          'in the hint (${outgoing ? 'outgoing' : 'incoming'})', (
        tester,
      ) async {
        final handle = tester.ensureSemantics();
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            home: Scaffold(
              body: BCMessageBubble(
                event: BCEvent(
                  r'$Itp99QNd4qe6abc',
                  senderId: outgoing ? '@me:localhost' : '@bob:localhost',
                  body: 'Message 40',
                  messageType: 'm.text',
                  eventType: 'm.room.message',
                  originServerTs: 1700000000000,
                  status: BCEventStatus.sent,
                ),
                roomId: '!r:localhost',
                outgoing: outgoing,
                reactions: const [],
                onReact: (_) {},
                onDelete: () {},
                resolveMxc: (s) => s,
                isImage: false,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final data = tester
            .getSemantics(find.text('Message 40'))
            .getSemanticsData();
        expect(data.label, contains('Message 40'));
        expect(
          data.label.indexOf('Message 40'),
          lessThan(data.label.indexOf(outgoing ? 'Sent' : 'Received')),
        );
        expect(data.label, isNot(startsWith('Message options')));
        expect(data.label, isNot(contains('ID: \$')));
        expect(data.label, isNot(contains('Itp99QNd4qe6abc')));
        expect(data.label, isNot(contains('Message options')));
        expect(data.hint, contains('Message options'));
        expect(data.hasAction(SemanticsAction.longPress), isTrue);
        handle.dispose();
      });
    }
  });

  group('message_bubble_you_label_color_test.dart', () {
    TestWidgetsFlutterBinding.ensureInitialized();

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      await BareChatBackend().init(dbPath: null);
    });
    tearDown(BareChatBackend.resetBackend);

    testWidgets('outgoing bubble has no "You" label', (tester) async {
      final theme = ThemeData.light();
      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: Scaffold(
            body: BCMessageBubble(
              event: BCEvent(
                r'$y1',
                senderId: '@me:localhost',
                body: 'hi',
                messageType: 'm.text',
                eventType: 'm.room.message',
                originServerTs: 1700000000000,
                status: BCEventStatus.sent,
              ),
              roomId: '!r:localhost',
              outgoing: true,
              reactions: const [],
              onReact: (_) {},
              onDelete: () {},
              resolveMxc: (s) => s,
              isImage: false,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('You'), findsNothing);
    });
  });
}
