// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:barechat/barechat/generated/settings.g.dart';
import 'package:barechat/barechat/ui/widgets/media_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // REQ-FIND-008: "Image from Gallery" and "Video" used to be two separate
  // entries opening two separate single-file pickers; they're now one
  // "Photos & Videos" entry backed by a picker that handles both.
  // covers: REQ-FIND-008
  testWidgets('offers one unified Photos & Videos entry, not separate '
      'Image/Video entries', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: BCMediaSheet(
            onCamera: () {},
            onMedia: () {},
            onFile: () {},
            onLocation: () {},
            onLiveLocation: () {},
            onGif: () {},
          ),
        ),
      ),
    );

    expect(find.text('Photos & Videos'), findsOneWidget);
    expect(find.text('Image from Gallery'), findsNothing);
    expect(find.text('Video'), findsNothing);
    // Camera, Files, Location, Live Location and GIF stay as their own entries.
    expect(find.text('Camera'), findsOneWidget);
    expect(find.text('Files'), findsOneWidget);
    expect(find.text('Location'), findsOneWidget);
    expect(find.text('Live Location'), findsOneWidget);
    expect(find.text('GIF'), findsOneWidget);
  });

  testWidgets('tapping Photos & Videos closes the sheet and calls onMedia', (
    tester,
  ) async {
    var called = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) {
              return ElevatedButton(
                onPressed: () => showModalBottomSheet<void>(
                  context: context,
                  builder: (ctx) => BCMediaSheet(
                    onCamera: () {},
                    onMedia: () => called = true,
                    onFile: () {},
                    onLocation: () {},
                    onLiveLocation: () {},
                    onGif: () {},
                  ),
                ),
                child: const Text('open'),
              );
            },
          ),
        ),
      ),
    );

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Photos & Videos'));
    await tester.pumpAndSettle();

    expect(called, isTrue);
    expect(find.text('Photos & Videos'), findsNothing); // sheet dismissed
  });

  // REQ-MISC-006 (FC #64/#581/#1592/#2489): location sharing previously
  // wasn't gated by any setting — always offered here regardless of
  // preference. showLocation defaults to true (unchanged existing
  // behavior, exercised by the two tests above that don't pass it at all)
  // and is driven from AppState().boolOf(SettingKeys.locationSharingEnabled) at the
  // real call site (chat_view.dart's _pickAndSendMedia).
  // covers: REQ-MISC-006
  group('REQ-MISC-006: location entry gated by showLocation', () {
    testWidgets('Location entry is present when showLocation is true', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: BCMediaSheet(
              onCamera: () {},
              onMedia: () {},
              onFile: () {},
              onLocation: () {},
              onLiveLocation: () {},
              onGif: () {},
              showLocation: true,
            ),
          ),
        ),
      );

      expect(find.text('Location'), findsOneWidget);
      // REQ-CHAT-046: the live-share entry is gated by the exact same
      // setting as the one-shot pin — a user who's opted out of location
      // sharing entirely shouldn't see either.
      expect(find.text('Live Location'), findsOneWidget);
    });

    testWidgets('Location entry is absent when showLocation is false', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: BCMediaSheet(
              onCamera: () {},
              onMedia: () {},
              onFile: () {},
              onLocation: () {},
              onLiveLocation: () {},
              onGif: () {},
              showLocation: false,
            ),
          ),
        ),
      );

      expect(find.text('Location'), findsNothing);
      expect(find.text('Live Location'), findsNothing);
      // Every other entry stays available — this only hides the two
      // location entries.
      expect(find.text('Camera'), findsOneWidget);
      expect(find.text('Files'), findsOneWidget);
      expect(find.text('GIF'), findsOneWidget);
    });

    testWidgets(
      'tapping Live Location closes the sheet and calls onLiveLocation, not onLocation',
      (tester) async {
        var liveCalled = false;
        var oneShotCalled = false;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: BCMediaSheet(
                onCamera: () {},
                onMedia: () {},
                onFile: () {},
                onLocation: () => oneShotCalled = true,
                onLiveLocation: () => liveCalled = true,
                onGif: () {},
              ),
            ),
          ),
        );

        await tester.tap(find.text('Live Location'));
        await tester.pumpAndSettle();

        expect(liveCalled, isTrue);
        expect(oneShotCalled, isFalse);
      },
    );
  });
}
