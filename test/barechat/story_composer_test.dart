// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Widget tests for the "post a story" composer (REQ-CHAT-016/REQ-MISC-018).
// `postStory`/`ensureStoryRoom` don't exist on `BareChatBackend` yet — a
// sibling agent is building them in a parallel worktree — so these tests
// exercise the composer entirely against a fake `StoryPoster` and an
// injected fake image picker (see story_composer.dart's top doc comment for
// why those seams exist). Full integration against a real backend/homeserver
// needs a follow-up pass once all the parallel Stories blocks are merged.
import 'dart:async';
import 'dart:typed_data';

import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/generated/settings.g.dart';
import 'package:barechat/barechat/ui/story_composer.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker/image_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';

// Smallest valid 1x1 transparent PNG (same bytes as chat_input_test.dart's
// _tinyPng), so Image.memory in the preview decodes without erroring.
final Uint8List _tinyPng = Uint8List.fromList(<int>[
  0x89,
  0x50,
  0x4E,
  0x47,
  0x0D,
  0x0A,
  0x1A,
  0x0A,
  0x00,
  0x00,
  0x00,
  0x0D,
  0x49,
  0x48,
  0x44,
  0x52,
  0x00,
  0x00,
  0x00,
  0x01,
  0x00,
  0x00,
  0x00,
  0x01,
  0x08,
  0x06,
  0x00,
  0x00,
  0x00,
  0x1F,
  0x15,
  0xC4,
  0x89,
  0x00,
  0x00,
  0x00,
  0x0A,
  0x49,
  0x44,
  0x41,
  0x54,
  0x78,
  0x9C,
  0x63,
  0x00,
  0x01,
  0x00,
  0x00,
  0x05,
  0x00,
  0x01,
  0x0D,
  0x0A,
  0x2D,
  0xB4,
  0x00,
  0x00,
  0x00,
  0x00,
  0x49,
  0x45,
  0x4E,
  0x44,
  0xAE,
  0x42,
  0x60,
  0x82,
]);

/// Records everything postStory/ensureStoryRoom were called with, and lets
/// each test script a null/thrown result to exercise error handling.
class _FakeStoryPoster implements StoryPoster {
  String? roomId = '!story-room:localhost';
  String? eventId = r'$story-event:localhost';
  Object? ensureError;
  Object? postError;

  String? capturedRoomId;
  List<int>? capturedBytes;
  String? capturedMimeType;
  String? capturedFilename;
  String? capturedMsgtype;
  String? capturedOverlayText;
  double? capturedOverlayDx;
  double? capturedOverlayDy;

  @override
  Future<String?> ensureStoryRoom() async {
    if (ensureError != null) throw ensureError!;
    return roomId;
  }

  @override
  Future<String?> postStory(
    String roomId,
    List<int> bytes,
    String mimeType,
    String storyMediaMsgtype, {
    String? filename,
    String overlayText = '',
    double overlayDx = -1.0,
    double overlayDy = -1.0,
  }) async {
    capturedRoomId = roomId;
    capturedBytes = bytes;
    capturedMimeType = mimeType;
    capturedFilename = filename;
    capturedMsgtype = storyMediaMsgtype;
    capturedOverlayText = overlayText;
    capturedOverlayDx = overlayDx;
    capturedOverlayDy = overlayDy;
    if (postError != null) throw postError!;
    return eventId;
  }
}

// Note: cross_file's native (dart:io) XFile.fromData ignores its `name:`
// param entirely — `.name` is derived from `path:` instead (see
// cross_file's io.dart) — so `path:` is what actually needs to carry the
// filename here for story_composer.dart's mimeTypeFromExtension(xFile.name)
// lookup and the captured filename assertions below to see 'story.png'/
// 'story.mp4' rather than ''.
Future<XFile?> Function(ImageSource) _fakePhotoPicker() {
  return (source) async =>
      XFile.fromData(_tinyPng, path: 'story.png', mimeType: 'image/png');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('normalizedOverlayPosition (pure coordinate math)', () {
    test('center of the box maps to (0.5, 0.5)', () {
      final result = normalizedOverlayPosition(
        const Offset(100, 50),
        const Size(200, 100),
      );
      expect(result.dx, closeTo(0.5, 1e-9));
      expect(result.dy, closeTo(0.5, 1e-9));
    });

    test('top-left corner maps to (0.0, 0.0)', () {
      final result = normalizedOverlayPosition(
        Offset.zero,
        const Size(200, 100),
      );
      expect(result.dx, 0.0);
      expect(result.dy, 0.0);
    });

    test('bottom-right corner maps to (1.0, 1.0)', () {
      final result = normalizedOverlayPosition(
        const Offset(200, 100),
        const Size(200, 100),
      );
      expect(result.dx, 1.0);
      expect(result.dy, 1.0);
    });

    test('a quarter/three-quarters point maps proportionally', () {
      final result = normalizedOverlayPosition(
        const Offset(50, 75),
        const Size(200, 100),
      );
      expect(result.dx, closeTo(0.25, 1e-9));
      expect(result.dy, closeTo(0.75, 1e-9));
    });

    test(
      'positions outside the box clamp into 0.0-1.0 instead of going negative or past 1',
      () {
        final beforeTopLeft = normalizedOverlayPosition(
          const Offset(-50, -20),
          const Size(200, 100),
        );
        expect(beforeTopLeft.dx, 0.0);
        expect(beforeTopLeft.dy, 0.0);

        final pastBottomRight = normalizedOverlayPosition(
          const Offset(500, 400),
          const Size(200, 100),
        );
        expect(pastBottomRight.dx, 1.0);
        expect(pastBottomRight.dy, 1.0);
      },
    );

    test(
      'a degenerate (zero-size) box falls back to center instead of dividing by zero',
      () {
        final result = normalizedOverlayPosition(
          const Offset(10, 10),
          Size.zero,
        );
        expect(result.dx, 0.5);
        expect(result.dy, 0.5);
      },
    );
  });

  group('StoryComposerPage gating (REQ-MISC-018/FC #287)', () {
    testWidgets(
      'shows a disabled placeholder, not the picker, when storiesEnabled is off',
      (tester) async {
        await AppState().setBool(SettingKeys.storiesEnabled, false);
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            home: StoryComposerPage(poster: _FakeStoryPoster()),
          ),
        );
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pump();

        expect(find.text('Stories are turned off'), findsOneWidget);
        expect(find.byKey(const Key('story_pick_photo')), findsNothing);
        expect(find.byKey(const Key('story_pick_camera')), findsNothing);
        expect(find.byKey(const Key('story_pick_video')), findsNothing);
        expect(find.byKey(const Key('story_post_button')), findsNothing);
      },
    );

    testWidgets('shows the picker once storiesEnabled is on', (tester) async {
      await AppState().setBool(SettingKeys.storiesEnabled, true);
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: StoryComposerPage(poster: _FakeStoryPoster()),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump();

      expect(find.text('Stories are turned off'), findsNothing);
      expect(find.byKey(const Key('story_pick_photo')), findsOneWidget);
      expect(find.byKey(const Key('story_pick_camera')), findsOneWidget);
      expect(find.byKey(const Key('story_pick_video')), findsOneWidget);
    });
  });

  group('StoryComposerPage media pick + preview', () {
    testWidgets(
      'picking a photo shows a preview with a caption field and Post button',
      (tester) async {
        await AppState().setBool(SettingKeys.storiesEnabled, true);
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            home: StoryComposerPage(
              poster: _FakeStoryPoster(),
              pickImageOverride: _fakePhotoPicker(),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 100));

        expect(find.byKey(const Key('story_preview_gesture')), findsNothing);

        await tester.tap(find.byKey(const Key('story_pick_photo')));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('story_preview_gesture')), findsOneWidget);
        expect(find.byKey(const Key('story_caption_field')), findsOneWidget);
        expect(find.byKey(const Key('story_post_button')), findsOneWidget);
        expect(find.byType(Image), findsOneWidget);
      },
    );

    testWidgets('the caption field accepts and preserves ||spoiler|| markup', (
      tester,
    ) async {
      await AppState().setBool(SettingKeys.storiesEnabled, true);
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: StoryComposerPage(
            poster: _FakeStoryPoster(),
            pickImageOverride: _fakePhotoPicker(),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(find.byKey(const Key('story_pick_photo')));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const Key('story_caption_field')),
        'party tonight ||at the docks|| bring snacks',
      );
      await tester.pump();

      final field = tester.widget<TextField>(
        find.byKey(const Key('story_caption_field')),
      );
      expect(
        field.controller!.text,
        'party tonight ||at the docks|| bring snacks',
      );
    });
  });

  group('StoryComposerPage drag-to-reposition', () {
    testWidgets(
      'dragging on the preview sends normalized coordinates matching the drag target',
      (tester) async {
        await AppState().setBool(SettingKeys.storiesEnabled, true);
        final poster = _FakeStoryPoster();
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            home: StoryComposerPage(
              poster: poster,
              pickImageOverride: _fakePhotoPicker(),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 100));
        await tester.tap(find.byKey(const Key('story_pick_photo')));
        await tester.pumpAndSettle();

        final previewFinder = find.byKey(const Key('story_preview_gesture'));
        final topLeft = tester.getTopLeft(previewFinder);
        final size = tester.getSize(previewFinder);
        // Drag to a point 25% across and 75% down the preview box.
        final target = topLeft + Offset(size.width * 0.25, size.height * 0.75);

        // A single startGesture()+moveTo() jump only triggers onPanStart, not
        // onPanUpdate — Flutter's DragGestureRecognizer needs a first move past
        // its touch-slop threshold to *accept* the gesture, and only delivers
        // onUpdate on movement after that. tester.dragFrom breaks the move into
        // many small steps for exactly this reason, so use that instead of a
        // hand-rolled TestGesture with one big jump.
        final start = topLeft + const Offset(2, 2);
        await tester.dragFrom(start, target - start);
        await tester.pump();

        await tester.tap(find.byKey(const Key('story_post_button')));
        await tester.pumpAndSettle();

        expect(poster.capturedOverlayDx, isNotNull);
        expect(poster.capturedOverlayDy, isNotNull);
        expect(poster.capturedOverlayDx!, inInclusiveRange(0.0, 1.0));
        expect(poster.capturedOverlayDy!, inInclusiveRange(0.0, 1.0));
        expect(poster.capturedOverlayDx!, closeTo(0.25, 0.03));
        expect(poster.capturedOverlayDy!, closeTo(0.75, 0.03));
      },
    );

    testWidgets(
      'posting without ever dragging sends the -1.0 "no position set" sentinel',
      (tester) async {
        await AppState().setBool(SettingKeys.storiesEnabled, true);
        final poster = _FakeStoryPoster();
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            home: StoryComposerPage(
              poster: poster,
              pickImageOverride: _fakePhotoPicker(),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 100));
        await tester.tap(find.byKey(const Key('story_pick_photo')));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('story_post_button')));
        await tester.pumpAndSettle();

        expect(poster.capturedOverlayDx, -1.0);
        expect(poster.capturedOverlayDy, -1.0);
      },
    );
  });

  group('StoryComposerPage post flow', () {
    testWidgets(
      'a successful post shows a confirmation and returns to the previous screen',
      (tester) async {
        await AppState().setBool(SettingKeys.storiesEnabled, true);
        final poster = _FakeStoryPoster();
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            home: Builder(
              builder: (context) {
                return Scaffold(
                  body: Center(
                    child: ElevatedButton(
                      onPressed: () => Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (_) => StoryComposerPage(
                            poster: poster,
                            pickImageOverride: _fakePhotoPicker(),
                          ),
                        ),
                      ),
                      child: const Text('open composer'),
                    ),
                  ),
                );
              },
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 100));

        await tester.tap(find.text('open composer'));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('story_pick_photo')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('story_post_button')));
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.text('Story posted'), findsOneWidget);
        // Popped back to the caller.
        expect(find.text('open composer'), findsOneWidget);
        expect(poster.capturedMsgtype, 'm.image');
        expect(poster.capturedFilename, 'story.png');
        expect(poster.capturedMimeType, 'image/png');
      },
    );

    testWidgets(
      'a failed postStory shows an error message instead of crashing',
      (tester) async {
        await AppState().setBool(SettingKeys.storiesEnabled, true);
        final poster = _FakeStoryPoster()
          ..postError = Exception('network unreachable');
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            home: StoryComposerPage(
              poster: poster,
              pickImageOverride: _fakePhotoPicker(),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 100));
        await tester.tap(find.byKey(const Key('story_pick_photo')));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('story_post_button')));
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.textContaining('network unreachable'), findsOneWidget);
        // Still on the composer — did not pop or crash.
        expect(find.byKey(const Key('story_post_button')), findsOneWidget);
      },
    );

    testWidgets(
      'ensureStoryRoom returning null shows an error instead of crashing',
      (tester) async {
        await AppState().setBool(SettingKeys.storiesEnabled, true);
        final poster = _FakeStoryPoster()..roomId = null;
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            home: StoryComposerPage(
              poster: poster,
              pickImageOverride: _fakePhotoPicker(),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 100));
        await tester.tap(find.byKey(const Key('story_pick_photo')));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('story_post_button')));
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(
          find.textContaining('Could not prepare your story room'),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'the Post button shows a loading state and is disabled while posting',
      (tester) async {
        await AppState().setBool(SettingKeys.storiesEnabled, true);
        final completer = Completer<String?>();
        final poster = _SlowFakeStoryPoster(completer.future);
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            home: StoryComposerPage(
              poster: poster,
              pickImageOverride: _fakePhotoPicker(),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 100));
        await tester.tap(find.byKey(const Key('story_pick_photo')));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('story_post_button')));
        await tester.pump();

        expect(find.byType(CircularProgressIndicator), findsOneWidget);
        final button = tester.widget<FilledButton>(
          find.byKey(const Key('story_post_button')),
        );
        expect(button.onPressed, isNull);

        completer.complete(r'$story-event:localhost');
        await tester.pumpAndSettle();
      },
    );
  });

  group('StoryComposerPage video support', () {
    testWidgets(
      'picking a video shows a placeholder preview (no thumbnail plugin in the test sandbox)',
      (tester) async {
        await AppState().setBool(SettingKeys.storiesEnabled, true);
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            home: StoryComposerPage(
              poster: _FakeStoryPoster(),
              pickVideoOverride: (source) async => XFile.fromData(
                _tinyPng,
                path: 'story.mp4',
                mimeType: 'video/mp4',
              ),
              // See story_composer.dart's doc comment: video_thumbnail's platform
              // channel never resolves in a testWidgets sandbox, so tests must
              // bypass it rather than rely on its (real-device-only) soft-fail.
              extractVideoThumbnailOverride: (path) async => null,
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 100));

        await tester.tap(find.byKey(const Key('story_pick_video')));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('story_preview_gesture')), findsOneWidget);
        expect(find.text('Video ready to post'), findsOneWidget);
      },
    );

    testWidgets('posting a picked video uses the m.video msgtype', (
      tester,
    ) async {
      await AppState().setBool(SettingKeys.storiesEnabled, true);
      final poster = _FakeStoryPoster();
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: StoryComposerPage(
            poster: poster,
            pickVideoOverride: (source) async => XFile.fromData(
              _tinyPng,
              path: 'story.mp4',
              mimeType: 'video/mp4',
            ),
            // See story_composer.dart's doc comment: video_thumbnail's platform
            // channel never resolves in a testWidgets sandbox, so tests must
            // bypass it rather than rely on its (real-device-only) soft-fail.
            extractVideoThumbnailOverride: (path) async => null,
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(find.byKey(const Key('story_pick_video')));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('story_post_button')));
      await tester.pumpAndSettle();

      expect(poster.capturedMsgtype, 'm.video');
      expect(poster.capturedMimeType, 'video/mp4');
    });
  });

  // REQ-PLAT-033 (tablet layout follow-up sweep): both the initial
  // photo/camera/video picker buttons and the post-pick preview (caption
  // field + "Change media"/"Post" row) had no dedicated check at
  // tablet-class widths, including a short-and-wide landscape shape a real
  // tablet in landscape often uses.
  // covers: REQ-PLAT-033
  group('REQ-PLAT-033: tablet-width layout', () {
    for (final size in const [Size(768, 1024), Size(1024, 600)]) {
      testWidgets(
        'the picker buttons render with no overflow at ${size.width.toInt()}x${size.height.toInt()}',
        (tester) async {
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          await AppState().setBool(SettingKeys.storiesEnabled, true);
          await tester.pumpWidget(
            MaterialApp(
              localizationsDelegates: L10n.localizationsDelegates,
              supportedLocales: L10n.supportedLocales,
              home: StoryComposerPage(poster: _FakeStoryPoster()),
            ),
          );
          await tester.pump(const Duration(milliseconds: 100));
          await tester.pump();

          expect(find.byKey(const Key('story_pick_photo')), findsOneWidget);
          expect(tester.takeException(), isNull);
        },
      );

      testWidgets('the picked-photo preview + caption + post row render with '
          'no overflow at ${size.width.toInt()}x${size.height.toInt()}', (
        tester,
      ) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await AppState().setBool(SettingKeys.storiesEnabled, true);
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            home: StoryComposerPage(
              poster: _FakeStoryPoster(),
              pickImageOverride: _fakePhotoPicker(),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 100));

        await tester.tap(find.byKey(const Key('story_pick_photo')));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('story_preview_gesture')), findsOneWidget);
        expect(find.byKey(const Key('story_caption_field')), findsOneWidget);
        expect(find.byKey(const Key('story_post_button')), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }
  });
}

/// A [StoryPoster] whose postStory doesn't resolve until [result] completes —
/// used to observe the composer's in-flight loading state.
class _SlowFakeStoryPoster implements StoryPoster {
  final Future<String?> result;
  _SlowFakeStoryPoster(this.result);

  @override
  Future<String?> ensureStoryRoom() async => '!story-room:localhost';

  @override
  Future<String?> postStory(
    String roomId,
    List<int> bytes,
    String mimeType,
    String storyMediaMsgtype, {
    String? filename,
    String overlayText = '',
    double overlayDx = -1.0,
    double overlayDy = -1.0,
  }) => result;
}
