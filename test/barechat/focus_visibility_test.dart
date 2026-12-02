// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-THEME-019 (issue #3120): a new, previously-untouched angle of "keyboard
// operability" — WCAG 2.1 SC 2.4.7 "Focus Visible". Every prior pass on this
// requirement proved keyboard REACHABILITY (Tab gets here, Enter/Space
// activates it); none of them checked whether a sighted keyboard-only user
// (no screen reader — e.g. someone with a motor impairment using Tab, or
// just a mouse unplugged) can actually SEE where focus currently is.
//
// Flutter's own default: `InkWell`'s focus indicator is not a browser-style
// outline/ring. It's a subtle overlay tint painted by the ancestor
// `Material` — `Theme.of(context).focusColor` when the `InkWell` doesn't set
// its own `focusColor` (see ink_well.dart's `_getHighlightColorForType`:
// `_HighlightType.focus => widget.focusColor ?? Theme.of(context).focusColor`),
// confirmed by reading ink_well.dart directly. `ThemeData`'s own default
// (theme_data.dart) is `Colors.black.withOpacity(0.12)` in light theme and
// `Colors.white.withOpacity(0.12)` in dark theme — a 12%-alpha tint, not an
// outline. `lib/config/themes.dart`'s `FluffyThemes.buildTheme` never sets
// `focusColor`/`highlightColor`/`overlayColor` or any focus-ring
// `ThemeExtension` — confirmed by reading the whole file — so every
// `InkWell` in this app (including every bare-`GestureDetector`-to-`InkWell`
// conversion this requirement's prior passes made) relies entirely on that
// Material default.
//
// This file does not re-check reachability (already proven by
// message_bubble_keyboard_test.dart / keyboard_a11y_part4_test.dart /
// room_settings_keyboard_test.dart for the exact same widgets) or
// screen-reader labels (already proven by the same files' Semantics
// assertions). It answers a different question for each of these already
// keyboard-reachable elements: once focused, does a REAL RENDER actually
// change any pixels? `RenderRepaintBoundary.toImage()` is used to capture an
// actual rasterized frame before and after Tab reaches each target, and the
// two frames' RGBA bytes are compared directly (the same technique
// emoji_color_rendering_test.dart already established for this codebase,
// including the `tester.runAsync` requirement around `toImage`/`toByteData`
// documented there) — this is PROOF a human would see something change, not
// just that a widget/Focus node exists in the tree.
//
// Sample covered (a deliberate, representative sample across 5 files this
// requirement's prior passes converted — not an exhaustive app-wide sweep,
// see requirements/audit/ui_theme.xml's REQ-THEME-019 gap for the honest
// scope statement): message_bubble.dart's sender avatar, footer timestamp,
// copy-message-ID icon, retry-on-error icon, spoiler-reveal toggle, and
// "+N more" reactions chip (Wave 7); stories_bar.dart's add-your-story slot
// and story_viewer.dart's reply affordance (Wave 9/keyboard-a11y-part4);
// room_settings.dart's avatar-tap-to-change (an earlier pass); and
// video_preview.dart's fullscreen chrome-toggle (Wave 9), which is where
// this file finds a real, concrete, previously-undetected bug — see below.
import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/room_settings.dart';
import 'package:barechat/barechat/ui/story_viewer.dart';
import 'package:barechat/barechat/ui/video_preview.dart';
import 'package:barechat/barechat/ui/widgets/message_bubble.dart';
import 'package:barechat/barechat/ui/widgets/stories_bar.dart';
import 'package:barechat/config/setting_keys.dart';
import 'package:barechat/config/themes.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart' show ChatKeys;

// --- Shared Tab-traversal + pixel-capture helpers (each keyboard/rendering
// test file in this suite keeps its own copy rather than a shared utility —
// same convention as message_bubble_keyboard_test.dart /
// keyboard_a11y_part4_test.dart / emoji_color_rendering_test.dart). --------

bool _primaryFocusIsWithin(Finder subtreeRoot) {
  final primaryContext = FocusManager.instance.primaryFocus?.context;
  if (primaryContext == null) return false;
  return find
      .descendant(
        of: subtreeRoot,
        matching: find.byElementPredicate((e) => e == primaryContext),
      )
      .evaluate()
      .isNotEmpty;
}

Future<bool> _tabUntilFocusedWithin(
  WidgetTester tester,
  Finder subtreeRoot, {
  int maxTabs = 40,
}) async {
  for (var i = 0; i < maxTabs; i++) {
    if (_primaryFocusIsWithin(subtreeRoot)) return true;
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
  }
  return _primaryFocusIsWithin(subtreeRoot);
}

/// Captures a real rasterized RGBA frame of whatever `boundaryKey` wraps.
/// Must run inside `runAsync()` — see emoji_color_rendering_test.dart's own
/// comment for why a plain `await` on `toImage()`/`toByteData()` reliably
/// hangs this suite's widget-test binding during VM-service teardown.
Future<Uint8List> _captureRgba(
  WidgetTester tester,
  GlobalKey boundaryKey,
) async {
  late Uint8List bytes;
  await tester.runAsync(() async {
    final boundary =
        boundaryKey.currentContext!.findRenderObject() as RenderRepaintBoundary;
    final image = await boundary.toImage(pixelRatio: 1.0);
    final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    bytes = data!.buffer.asUint8List();
    image.dispose();
  });
  return bytes;
}

/// Counts RGBA pixels that differ by more than a small tolerance (guards
/// against harmless +/-1 rounding noise between two otherwise-identical
/// rasterizations) between two same-sized captures, restricted to the given
/// `rect` (in the same logical-pixel coordinate space as `imageWidth`, i.e.
/// global coordinates when the `RepaintBoundary` sits at the screen's own
/// origin, which every mounting below arranges).
int _differingPixelsInRect(
  Uint8List before,
  Uint8List after,
  int imageWidth,
  int imageHeight,
  Rect rect,
) {
  var count = 0;
  final left = rect.left.floor().clamp(0, imageWidth - 1);
  final right = rect.right.ceil().clamp(0, imageWidth);
  final top = rect.top.floor().clamp(0, imageHeight - 1);
  final bottom = rect.bottom.ceil().clamp(0, imageHeight);
  for (var y = top; y < bottom; y++) {
    for (var x = left; x < right; x++) {
      final i = (y * imageWidth + x) * 4;
      if (i + 3 >= before.length || i + 3 >= after.length) continue;
      final dr = (before[i] - after[i]).abs();
      final dg = (before[i + 1] - after[i + 1]).abs();
      final db = (before[i + 2] - after[i + 2]).abs();
      final da = (before[i + 3] - after[i + 3]).abs();
      if (dr > 2 || dg > 2 || db > 2 || da > 2) count++;
    }
  }
  return count;
}

/// Builds the REAL, unmodified `FluffyThemes.buildTheme` — same technique
/// theme_font_test.dart's own `buildThemeIn` helper uses — so these captures
/// reflect this app's actual shipped theme, not Flutter's stock
/// `ThemeData()` defaults (which happen to compute the same focusColor
/// formula, but a different colorScheme/background behind it).
Future<ThemeData> _buildThemeIn(
  WidgetTester tester,
  Brightness brightness,
) async {
  ThemeData? result;
  await tester.pumpWidget(
    MaterialApp(
      // L10n's generated delegate uses deferred (`loadLibrary()`) per-locale
      // imports, memoized process-wide once loaded — warming it up here,
      // ahead of every test in this file that goes on to mount a widget
      // calling `L10n.of(context)` (BCVideoPreview, StoryViewerScreen), is
      // what makes that later mount resolve on its very first frame instead
      // of racing the deferred load.
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      home: Builder(
        builder: (context) {
          result = FluffyThemes.buildTheme(context, brightness);
          return const SizedBox();
        },
      ),
    ),
  );
  await tester.pumpAndSettle();
  return result!;
}

/// Same as message_bubble_keyboard_test.dart's own `_FakeUrlLauncher`-style
/// approach: a real platform-interface fake, not a hand-rolled seam.
class _CountingCancelledImagePicker extends ImagePickerPlatform {
  int calls = 0;

  @override
  Future<XFile?> getImageFromSource({
    required ImageSource source,
    ImagePickerOptions options = const ImagePickerOptions(),
  }) async {
    calls++;
    return null;
  }
}

/// Minimal fake covering exactly the platform calls BCVideoPreview's flow
/// makes — same as keyboard_a11y_part4_test.dart's own copy.
class _FakeVideoPlayerPlatform extends VideoPlayerPlatform {
  int _nextId = 0;
  final _streams = <int, StreamController<VideoEvent>>{};

  @override
  Future<void> init() async {}

  @override
  Future<int?> createWithOptions(VideoCreationOptions options) async {
    final id = _nextId++;
    final stream = StreamController<VideoEvent>();
    _streams[id] = stream;
    scheduleMicrotask(() {
      stream.add(
        VideoEvent(
          eventType: VideoEventType.initialized,
          size: const Size(320, 240),
          duration: const Duration(seconds: 30),
        ),
      );
    });
    return id;
  }

  @override
  Stream<VideoEvent> videoEventsFor(int playerId) => _streams[playerId]!.stream;

  @override
  Future<void> setPreventsDisplaySleepDuringVideoPlayback(
    int playerId,
    bool _,
  ) async {}

  @override
  Future<void> setLooping(int playerId, bool looping) async {}

  @override
  Future<void> setVolume(int playerId, double volume) async {}

  @override
  Future<void> play(int playerId) async {}

  @override
  Future<void> pause(int playerId) async {}

  @override
  Future<void> seekTo(int playerId, Duration position) async {}

  @override
  Future<Duration> getPosition(int playerId) async => Duration.zero;

  @override
  Future<void> setPlaybackSpeed(int playerId, double speed) async {}

  @override
  Widget buildViewWithOptions(VideoViewOptions options) => const SizedBox();

  @override
  Future<void> dispose(int playerId) async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await BareChatBackend().init();
    await AppSettings.init(loadWebConfigFile: false);
    await initializeDateFormatting();
  });

  BCEvent event(
    String id, {
    String? body,
    String? msgType,
    Map<String, dynamic>? content,
    String senderId = '@alice:example.org',
    String senderName = 'Alice',
  }) => BCEvent(
    id,
    senderId: senderId,
    senderName: senderName,
    body: body,
    messageType: msgType ?? 'm.text',
    eventType: 'm.room.message',
    content: content,
    originServerTs: DateTime.now().millisecondsSinceEpoch,
  );

  BCEvent reactionEvent(String emoji, {String senderId = '@bob:example.org'}) =>
      BCEvent(
        'reaction-$emoji-$senderId',
        senderId: senderId,
        eventType: 'm.reaction',
        content: {
          'm.relates_to': {'key': emoji},
        },
        originServerTs: DateTime.now().millisecondsSinceEpoch,
      );

  /// Mounts a real `BCMessageBubble` under this app's real theme
  /// (`FluffyThemes.buildTheme`, light by default — the more demanding case,
  /// since a light theme's default focusColor is a *black* tint, which is
  /// closer to many surface colors than white is), wrapped in a
  /// `RepaintBoundary` at the screen's own origin so `tester.getRect(...)`
  /// (global coordinates) lines up directly with pixel indices in the
  /// captured image.
  Widget bubbleOf(
    BCEvent e, {
    required ThemeData theme,
    required GlobalKey boundaryKey,
    bool outgoing = false,
    List<BCEvent> reactions = const [],
    VoidCallback? onRetry,
    VoidCallback? onViewProfile,
  }) {
    final bubble = BCMessageBubble(
      event: e,
      roomId: '!room:example.org',
      outgoing: outgoing,
      reactions: reactions,
      resolveMxc: (s) => s,
      onReact: (_) {},
      onDelete: () {},
      onRetry: onRetry,
      onViewProfile: onViewProfile,
    );
    return MaterialApp(
      theme: theme,
      home: Scaffold(
        body: RepaintBoundary(key: boundaryKey, child: bubble),
      ),
    );
  }

  /// Runs the standard "capture unfocused -> Tab to target -> capture
  /// focused -> assert real pixels changed inside the target's own rect"
  /// sequence, shared by every group below.
  Future<void> expectFocusIsVisible(
    WidgetTester tester, {
    required GlobalKey boundaryKey,
    required Finder target,
    String? reasonIfInvisible,
  }) async {
    await tester.pump();
    final before = await _captureRgba(tester, boundaryKey);

    final boundaryBox =
        boundaryKey.currentContext!.findRenderObject()!
            as RenderRepaintBoundary;
    final imageWidth = boundaryBox.size.width.round();
    final imageHeight = boundaryBox.size.height.round();

    final reached = await _tabUntilFocusedWithin(tester, target);
    expect(
      reached,
      isTrue,
      reason: 'target must be Tab-reachable to test focus visibility at all',
    );
    // Let InkWell's focus-highlight fade-in animation finish before capturing.
    await tester.pump(const Duration(milliseconds: 300));

    final targetRect = tester.getRect(target);
    final after = await _captureRgba(tester, boundaryKey);

    final changed = _differingPixelsInRect(
      before,
      after,
      imageWidth,
      imageHeight,
      targetRect,
    );
    expect(
      changed,
      greaterThan(0),
      reason:
          reasonIfInvisible ??
          'focusing this element must repaint at least one pixel within its '
              'own bounds — otherwise a keyboard-only sighted user has no way to '
              'see that it is focused',
    );
  }

  // covers: REQ-THEME-019
  group('REQ-THEME-019/focus-visible: message bubble sender avatar', () {
    testWidgets(
      'Tab-focusing the avatar changes real pixels (CircleBorder InkWell)',
      (tester) async {
        final theme = await _buildThemeIn(tester, Brightness.light);
        final boundaryKey = GlobalKey();
        await tester.pumpWidget(
          bubbleOf(
            event('1', body: 'hi'),
            theme: theme,
            boundaryKey: boundaryKey,
            onViewProfile: () {},
          ),
        );
        await expectFocusIsVisible(
          tester,
          boundaryKey: boundaryKey,
          target: find.bySemanticsLabel('Alice — tap to view profile'),
        );
      },
    );
  });

  // covers: REQ-THEME-019
  group('REQ-THEME-019/focus-visible: message bubble footer timestamp', () {
    testWidgets('Tab-focusing the timestamp area changes real pixels', (
      tester,
    ) async {
      final theme = await _buildThemeIn(tester, Brightness.light);
      final boundaryKey = GlobalKey();
      await tester.pumpWidget(
        bubbleOf(
          event('1', body: 'hi'),
          theme: theme,
          boundaryKey: boundaryKey,
        ),
      );
      final target = find.ancestor(
        of: find.byKey(ChatKeys.bcTimestampText),
        matching: find.byType(InkWell),
      );
      await expectFocusIsVisible(
        tester,
        boundaryKey: boundaryKey,
        target: target,
      );
    });
  });

  // The footer's "copy message ID" icon was removed in B4 (the action now
  // lives in the long-press sheet's ListTile), so its focus-visibility case
  // no longer has a target in the bubble footer.

  // covers: REQ-THEME-019
  group('REQ-THEME-019/focus-visible: message bubble retry-on-error icon', () {
    testWidgets('Tab-focusing the retry icon changes real pixels', (
      tester,
    ) async {
      final theme = await _buildThemeIn(tester, Brightness.light);
      final boundaryKey = GlobalKey();
      final e = event('1', body: 'failed');
      e.status = BCEventStatus.error;
      await tester.pumpWidget(
        bubbleOf(
          e,
          outgoing: true,
          theme: theme,
          boundaryKey: boundaryKey,
          onRetry: () {},
        ),
      );
      await expectFocusIsVisible(
        tester,
        boundaryKey: boundaryKey,
        target: find.bySemanticsLabel('Not sent — tap to retry'),
      );
    });
  });

  // covers: REQ-THEME-019
  group(
    'REQ-THEME-019/focus-visible: message bubble spoiler-reveal toggle',
    () {
      testWidgets(
        'Tab-focusing the (still-hidden) spoiler changes real pixels',
        (tester) async {
          final theme = await _buildThemeIn(tester, Brightness.light);
          final boundaryKey = GlobalKey();
          await tester.pumpWidget(
            bubbleOf(
              event('1', body: 'look: ||secret content|| ok?'),
              theme: theme,
              boundaryKey: boundaryKey,
            ),
          );
          final target = find.ancestor(
            of: find.text('secret content'),
            matching: find.byType(InkWell),
          );
          await expectFocusIsVisible(
            tester,
            boundaryKey: boundaryKey,
            target: target,
          );
        },
      );
    },
  );

  // covers: REQ-THEME-019
  group(
    'REQ-THEME-019/focus-visible: message bubble "+N more" reactions chip',
    () {
      testWidgets('Tab-focusing the chip changes real pixels', (tester) async {
        final theme = await _buildThemeIn(tester, Brightness.light);
        final boundaryKey = GlobalKey();
        final reactions = [
          for (final emoji in ['👍', '❤️', '😂', '😮', '😢', '🔥', '🎉'])
            reactionEvent(emoji, senderId: '@user-$emoji:example.org'),
        ];
        await tester.pumpWidget(
          bubbleOf(
            event('1', body: 'hi'),
            theme: theme,
            boundaryKey: boundaryKey,
            reactions: reactions,
          ),
        );
        await expectFocusIsVisible(
          tester,
          boundaryKey: boundaryKey,
          target: find.bySemanticsLabel('Show all reactions (1 more)'),
        );
      });
    },
  );

  // covers: REQ-THEME-019
  group('REQ-THEME-019/focus-visible: stories bar "add your story" slot', () {
    testWidgets('Tab-focusing the add-story slot changes real pixels', (
      tester,
    ) async {
      final theme = await _buildThemeIn(tester, Brightness.light);
      final boundaryKey = GlobalKey();
      await tester.pumpWidget(
        MaterialApp(
          // StoriesBar.build calls L10n.of(context) — needs the app's
          // generated localizations delegate registered, same precedent as the
          // StoryViewerScreen test below and every other L10n-dependent widget
          // in this file.
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          theme: theme,
          home: Scaffold(
            body: RepaintBoundary(
              key: boundaryKey,
              child: StoriesBar(
                onAddStory: () {},
                feedLoader: () async => [
                  {
                    'room_id': '!r1:x',
                    'user_id': '@a:x',
                    'display_name': 'Alice',
                    'avatar_url': null,
                    'latest_ts': 1000,
                    'has_unseen': true,
                  },
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await expectFocusIsVisible(
        tester,
        boundaryKey: boundaryKey,
        target: find.bySemanticsLabel('Add your story'),
      );
    });
  });

  // covers: REQ-THEME-019
  group('REQ-THEME-019/focus-visible: story viewer reply affordance', () {
    Map<String, dynamic> fakeFile() => {
      'url': 'mxc://localhost/abc123',
      'key': {
        'kty': 'oct',
        'key_ops': ['encrypt', 'decrypt'],
        'alg': 'A256CTR',
        'k': 'x',
        'ext': true,
      },
      'iv': 'x',
      'hashes': {'sha256': 'x'},
      'v': 'v2',
    };

    testWidgets('Tab-focusing "Reply to story" changes real pixels', (
      tester,
    ) async {
      final theme = await _buildThemeIn(tester, Brightness.light);
      final boundaryKey = GlobalKey();
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          theme: theme,
          home: RepaintBoundary(
            key: boundaryKey,
            child: StoryViewerScreen(
              authors: const [
                StoryAuthor(
                  roomId: '!r1:x',
                  userId: '@a:x',
                  displayName: 'Alice',
                ),
              ],
              initialIndex: 0,
              imageDuration: const Duration(seconds: 30),
              itemsLoader: (roomId) async => [
                {
                  'event_id': 'e1',
                  'sender': '@a:x',
                  'ts': 1000,
                  'story_media_msgtype': 'm.image',
                  'file': fakeFile(),
                  'info': {'mimetype': 'image/png', 'w': 1080, 'h': 1920},
                },
              ],
              onMarkSeen: (roomId, eventId) async {},
              onReply: () {},
            ),
          ),
        ),
      );
      // Nonzero-duration pump up front: L10n's generated delegate uses
      // deferred (`loadLibrary()`) per-locale imports, whose completion is
      // timer-based — a bare `pump()` (zero elapsed fake time) can leave
      // `Localizations` resolving only some of its delegates (e.g. the
      // built-in Material/Widgets ones) before the first rebuild, so
      // `L10n.of(context)` inside StoryViewerScreen null-checks.
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 5));
      // Extra settle time beyond keyboard_a11y_part4_test.dart's own
      // `_settleLoad` (which only cares about reachability, not a
      // pixel-stable frame): the fake `mxc://` media behind this pill goes
      // through an async load/error transition, and capturing "before" too
      // early — while that's still in flight — makes the two captures
      // land on different transient states for reasons unrelated to focus
      // at all, which can mask (or fake) a real diff. These two extra
      // pumps let it fully settle first.
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(const Duration(milliseconds: 500));

      await expectFocusIsVisible(
        tester,
        boundaryKey: boundaryKey,
        target: find.bySemanticsLabel('Reply to story'),
      );
    });
  });

  // covers: REQ-THEME-019
  group('REQ-THEME-019/focus-visible: room settings avatar-tap-to-change', () {
    const roomId = '!doesnotexist:localhost';

    testWidgets(
      'Tab-focusing the real BCRoomSettings avatar changes real pixels',
      (tester) async {
        final picker = _CountingCancelledImagePicker();
        ImagePickerPlatform.instance = picker;
        final theme = await _buildThemeIn(tester, Brightness.light);
        final boundaryKey = GlobalKey();

        // L10n uses deferred loading (l10n.yaml's use-deferred-loading: true).
        // Its `loadLibrary()` genuinely awaits I/O the FIRST time it runs in
        // this process, but is already-resolved (effectively synchronous) on
        // every call after that. BCRoomSettings.build() calls L10n.of(context)
        // unconditionally, so if this is the very first widget in the test to
        // touch L10n, its first frame can build before the delegate resolves
        // and throw a null-check from Localizations.of() — a real,
        // self-healing one-frame race in this codebase's existing deferred-
        // loading setup (not something introduced by wiring this screen to
        // L10n), not reproducible once some earlier pump has already resolved
        // the delegate once in this process. Warm it up here with a throwaway
        // widget so the real widget under test never races it.
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            home: Builder(
              builder: (context) => Text(L10n.of(context).roomSettingsTitle),
            ),
          ),
        );
        await tester.pumpAndSettle();
        tester.takeException(); // discard: only warming up the deferred load

        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            home: RepaintBoundary(
              key: boundaryKey,
              child: const BCRoomSettings(roomId: roomId),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 500));
        expect(tester.takeException(), isNull);

        await expectFocusIsVisible(
          tester,
          boundaryKey: boundaryKey,
          target: find.bySemanticsLabel('Change room avatar'),
        );
      },
    );
  });

  // covers: REQ-THEME-019
  group('REQ-THEME-019/focus-visible: video preview fullscreen chrome-toggle', () {
    late _FakeVideoPlayerPlatform fake;

    setUp(() {
      fake = _FakeVideoPlayerPlatform();
      VideoPlayerPlatform.instance = fake;
    });

    testWidgets(
      'in DARK theme, Tab-focusing the chrome-toggle area changes real pixels '
      '(white-tint default focusColor is visible against the black video Scaffold)',
      (tester) async {
        final theme = await _buildThemeIn(tester, Brightness.dark);
        final boundaryKey = GlobalKey();
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            theme: theme,
            home: RepaintBoundary(
              key: boundaryKey,
              child: const BCVideoPreview(
                videoUrl: 'https://example.com/v.mp4',
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await expectFocusIsVisible(
          tester,
          boundaryKey: boundaryKey,
          target: find.bySemanticsLabel('Show or hide video playback controls'),
        );
      },
    );

    testWidgets(
      'REGRESSION (found + fixed this pass): in LIGHT theme, the black-tint '
      "default focusColor over this screen's own black Scaffold background "
      'used to be invisible — Tab-focusing the chrome-toggle area must now '
      'still change real pixels after the fix',
      (tester) async {
        final theme = await _buildThemeIn(tester, Brightness.light);
        final boundaryKey = GlobalKey();
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            theme: theme,
            home: RepaintBoundary(
              key: boundaryKey,
              child: const BCVideoPreview(
                videoUrl: 'https://example.com/v.mp4',
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await expectFocusIsVisible(
          tester,
          boundaryKey: boundaryKey,
          target: find.bySemanticsLabel('Show or hide video playback controls'),
          reasonIfInvisible:
              'a light-theme black-on-black focus tint would be genuinely '
              'invisible to a sighted keyboard-only user — this must be fixed, '
              'not just documented',
        );
      },
    );
  });
}
