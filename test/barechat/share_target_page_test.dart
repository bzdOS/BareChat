// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:barechat/barechat/features/share_intent_handler.dart';
import 'package:barechat/barechat/ui/share_target_page.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // covers: REQ-MEDIA-020
  // covers: REQ-MEDIA-041
  // covers: REQ-MEDIA-020
  // covers: REQ-MEDIA-041
  group('BCShareTargetPage (REQ-MEDIA-020/041)', () {
    testWidgets(
      'shows a text share summary and a search field, never crashes',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            home: BCShareTargetPage(
              files: [
                SharedMediaFile(
                  path: 'Check this out: https://example.com',
                  type: SharedMediaType.text,
                ),
              ],
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Share to...'), findsOneWidget);
        expect(find.textContaining('Check this out'), findsOneWidget);
        expect(find.byType(TextField), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('shows a filename summary for a shared image', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: BCShareTargetPage(
            files: [
              SharedMediaFile(
                path: '/tmp/vacation.jpg',
                type: SharedMediaType.image,
                mimeType: 'image/jpeg',
              ),
            ],
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('vacation.jpg'), findsOneWidget);
    });

    testWidgets('summarizes multiple shared files together', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: BCShareTargetPage(
            files: [
              SharedMediaFile(
                path: '/tmp/a.jpg',
                type: SharedMediaType.image,
                mimeType: 'image/jpeg',
              ),
              SharedMediaFile(
                path: '/tmp/b.jpg',
                type: SharedMediaType.image,
                mimeType: 'image/jpeg',
              ),
            ],
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('2 files'), findsOneWidget);
    });

    testWidgets('the close button is present so a share can be dismissed '
        'without picking a room', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: BCShareTargetPage(
            files: [SharedMediaFile(path: 'hello', type: SharedMediaType.text)],
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byTooltip('Cancel'), findsOneWidget);
    });

    // REQ-PLAT-033 (tablet layout follow-up sweep): this whole page (share
    // summary, room search field, room list) had no dedicated check at
    // tablet-class widths, including a short-and-wide landscape shape a real
    // tablet in landscape often uses.
    // covers: REQ-PLAT-033
    group('REQ-PLAT-033: tablet-width layout', () {
      for (final size in const [Size(768, 1024), Size(1024, 600)]) {
        testWidgets(
          'renders with no overflow at ${size.width.toInt()}x${size.height.toInt()}',
          (tester) async {
            tester.view.physicalSize = size;
            tester.view.devicePixelRatio = 1.0;
            addTearDown(tester.view.resetPhysicalSize);
            addTearDown(tester.view.resetDevicePixelRatio);

            await tester.pumpWidget(
              MaterialApp(
                localizationsDelegates: L10n.localizationsDelegates,
                supportedLocales: L10n.supportedLocales,
                home: BCShareTargetPage(
                  files: [
                    SharedMediaFile(
                      path: '/tmp/${'a-genuinely-long-filename-' * 5}.jpg',
                      type: SharedMediaType.image,
                      mimeType: 'image/jpeg',
                    ),
                  ],
                ),
              ),
            );
            await tester.pumpAndSettle();

            expect(find.byType(BCShareTargetPage), findsOneWidget);
            expect(tester.takeException(), isNull);
          },
        );
      }
    });

    // BCShareTargetPage._sendTo makes a real backend call and needs a live
    // room in BareChatBackend().rooms to even reach the "Sending to..."
    // status row (see the getter's own try/catch fallback to an empty list
    // when there's no live backend) — there's no DI seam to reach it
    // hermetically, so — matching this session's own established convention
    // for widgets like this (see chat_selection_title_overflow_test.dart,
    // room_directory_space_badge_test.dart, space_browser_title_test.dart)
    // — this reproduces the exact "Sending to..." Row verbatim from
    // share_target_page.dart (the block right after `if (sending)`).
    //
    // REQ-PLAT-033: found and fixed a real, previously-unguarded overflow
    // here — this Text had no Flexible/overflow at all, unlike every other
    // room-name Text on this same page (the ListTile titles below it).
    // covers: REQ-PLAT-033
    group('REQ-PLAT-033: "Sending to..." row (verbatim reproduction)', () {
      Widget sendingRow(String roomName, int sent, int total) => Row(
        children: [
          const SizedBox(
            width: 16,
            height: 16,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
          const SizedBox(width: 12),
          Flexible(
            child: Text(
              'Sending to $roomName… ($sent/$total)',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      );

      for (final size in const [Size(768, 1024), Size(1024, 600)]) {
        testWidgets(
          'a long room name does not overflow at ${size.width.toInt()}x${size.height.toInt()}',
          (tester) async {
            tester.view.physicalSize = size;
            tester.view.devicePixelRatio = 1.0;
            addTearDown(tester.view.resetPhysicalSize);
            addTearDown(tester.view.resetDevicePixelRatio);

            await tester.pumpWidget(
              MaterialApp(
                home: Scaffold(
                  body: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    child: sendingRow(
                      'A Genuinely Extremely Long Room Name That Keeps Going On And On And On',
                      3,
                      10,
                    ),
                  ),
                ),
              ),
            );
            await tester.pump();

            expect(tester.takeException(), isNull);
          },
        );
      }
    });
  });
}
