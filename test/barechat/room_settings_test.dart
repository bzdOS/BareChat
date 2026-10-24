// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Widget tests for REQ-MOD-003's bulk room-wide redact confirmation gate
// (showTypeRoomNameToConfirmDialog, room_settings.dart): a real, hard-to-
// misclick "type the room name to confirm" dialog, not a plain OK/Cancel —
// the same well-established pattern GitHub uses for "delete this
// repository". Pulled out as a top-level function specifically so it's
// testable here without needing a live backend/full BCRoomSettings page
// around it (see that function's own doc comment).
//
// The actual redaction loop (BulkRedactRunner) and its pure helpers
// (isBulkRedactCandidate/isBulkRedactRateLimited/bulkRedactBackoffDelay/
// BulkRedactResult.summary/bulkRedactStatusText/bulkRedactProgressFraction)
// are unit-tested in redact_permissions_test.dart; the real server round
// trip is proven live via tool/e2e_server_check.dart against a disposable
// test room.
import 'package:barechat/barechat/ui/room_settings.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Minimal harness: a single button that opens the confirm dialog for
/// [roomLabel] and stashes whatever it resolves to in [result].
class _Harness extends StatefulWidget {
  final String roomLabel;
  final ValueChanged<bool?> onResult;
  const _Harness({required this.roomLabel, required this.onResult});

  @override
  State<_Harness> createState() => _HarnessState();
}

class _HarnessState extends State<_Harness> {
  @override
  Widget build(BuildContext context) => MaterialApp(
    localizationsDelegates: L10n.localizationsDelegates,
    supportedLocales: L10n.supportedLocales,
    home: Scaffold(
      body: Builder(
        builder: (context) => ElevatedButton(
          onPressed: () async {
            final r = await showTypeRoomNameToConfirmDialog(
              context,
              widget.roomLabel,
            );
            widget.onResult(r);
          },
          child: const Text('Open'),
        ),
      ),
    ),
  );
}

/// The dialog's explanatory paragraph + spacing genuinely doesn't fit the
/// default (small) test surface — matching message_bubble_test.dart's own
/// convention (setSurfaceSize, not tester.view.physicalSize — the latter
/// triggers an unrelated Flutter test-framework assertion here once a
/// dialog built against it later pops) of a larger surface, rather than
/// shrinking this dialog's real content to fit a test-only constraint.
Future<void> _setSurface(WidgetTester tester) async {
  await tester.binding.setSurfaceSize(const Size(800, 2400));
  addTearDown(() => tester.binding.setSurfaceSize(null));
}

void main() {
  // covers: REQ-MOD-003
  group('REQ-MOD-003: showTypeRoomNameToConfirmDialog', () {
    testWidgets('the destructive button starts disabled', (tester) async {
      await _setSurface(tester);
      bool? result;
      await tester.pumpWidget(
        _Harness(roomLabel: 'My Room', onResult: (r) => result = r),
      );
      // L10n uses deferred loading (l10n.yaml's use-deferred-loading: true)
      // — a bare pumpWidget() isn't enough for that to finish, so the
      // "Open" button (built inside _Harness's MaterialApp) isn't findable
      // until this settles. Same reasoning as call_screen_test.dart's
      // _pumpCallScreen.
      await tester.pumpAndSettle();
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      expect(find.text("Clear this room's messages?"), findsOneWidget);
      final button = tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, 'Clear all messages'),
      );
      expect(
        button.onPressed,
        isNull,
        reason: 'must stay disabled until the room name is typed exactly',
      );
      expect(
        result,
        isNull,
        reason: 'nothing resolved yet — the dialog is still open',
      );
    });

    testWidgets('typing the wrong text keeps it disabled', (tester) async {
      await _setSurface(tester);
      await tester.pumpWidget(_Harness(roomLabel: 'My Room', onResult: (_) {}));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField), 'My Roo');
      await tester.pump();
      final button = tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, 'Clear all messages'),
      );
      expect(button.onPressed, isNull);
    });

    testWidgets(
      'typing the exact room name enables it, and confirming resolves true',
      (tester) async {
        await _setSurface(tester);
        bool? result;
        await tester.pumpWidget(
          _Harness(roomLabel: 'My Room', onResult: (r) => result = r),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Open'));
        await tester.pumpAndSettle();

        await tester.enterText(find.byType(TextField), 'My Room');
        await tester.pump();
        final enabledButton = tester.widget<FilledButton>(
          find.widgetWithText(FilledButton, 'Clear all messages'),
        );
        expect(enabledButton.onPressed, isNotNull);

        await tester.tap(
          find.widgetWithText(FilledButton, 'Clear all messages'),
        );
        await tester.pumpAndSettle();
        expect(result, true);
        expect(
          find.text("Clear this room's messages?"),
          findsNothing,
          reason: 'dialog must actually close',
        );
      },
    );

    testWidgets(
      'a trailing-whitespace typo is forgiven (trimmed), but real typos are not',
      (tester) async {
        await _setSurface(tester);
        await tester.pumpWidget(
          _Harness(roomLabel: 'My Room', onResult: (_) {}),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Open'));
        await tester.pumpAndSettle();

        await tester.enterText(find.byType(TextField), 'My Room   ');
        await tester.pump();
        expect(
          tester
              .widget<FilledButton>(
                find.widgetWithText(FilledButton, 'Clear all messages'),
              )
              .onPressed,
          isNotNull,
        );

        await tester.enterText(find.byType(TextField), 'my room');
        await tester.pump();
        expect(
          tester
              .widget<FilledButton>(
                find.widgetWithText(FilledButton, 'Clear all messages'),
              )
              .onPressed,
          isNull,
          reason:
              'case must match exactly — this is meant to be hard to misclick, not case-insensitive',
        );
      },
    );

    testWidgets('Cancel resolves false without requiring any typed text', (
      tester,
    ) async {
      await _setSurface(tester);
      bool? result;
      await tester.pumpWidget(
        _Harness(roomLabel: 'My Room', onResult: (r) => result = r),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
      await tester.pumpAndSettle();
      expect(result, false);
    });
  });

  // REQ-PLAT-033 (tablet layout follow-up sweep): this dialog's explanatory
  // paragraph + long room name had no dedicated check at tablet-class
  // widths, including a short-and-wide landscape shape a real tablet in
  // landscape often uses, which is the more likely place for a dialog sized
  // against phone-portrait assumptions to clip.
  // covers: REQ-PLAT-033
  group('REQ-PLAT-033: tablet-width layout', () {
    for (final size in const [Size(768, 1024), Size(1024, 600)]) {
      testWidgets('renders with a long room name and no overflow at '
          '${size.width.toInt()}x${size.height.toInt()}', (tester) async {
        // setSurfaceSize, not tester.view.physicalSize — see _setSurface's
        // own doc comment above for why the latter isn't safe for this
        // particular dialog once it pops.
        await tester.binding.setSurfaceSize(size);
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(
          _Harness(
            roomLabel:
                'A Genuinely Extremely Long Room Name That Keeps Going On And On',
            onResult: (_) {},
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Open'));
        await tester.pumpAndSettle();

        expect(find.text("Clear this room's messages?"), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }
  });
}
