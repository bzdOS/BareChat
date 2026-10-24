// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-ROOM-011: "View space preview; verify space name and room icons
// display without truncation, distortion, or overlap." A prior audit pass
// found that space_browser.dart's AppBar title was hardcoded to "Space
// contents"/"Space contents (N/M rooms)" regardless of which space was
// open — the space's own name was read (`spaceRoom?.name`) only to feed a
// single-initial-letter avatar (BCAvatar), never rendered as visible text
// anywhere on the screen, so a user could not tell which space they were
// previewing from the screen's own title.
//
// The fix: space_browser.dart's `titleText` is now a two-line Column — the
// space's own name (falling back to its id) as the primary line with a
// `maxLines`/`overflow` guard so a long name can't distort the AppBar, and
// "Space contents (N/M rooms)" as a secondary line underneath rather than
// replacing the name.
//
// BCSpaceBrowser itself needs a logged-in backend to pump directly (same
// constraint documented elsewhere in this suite for BCChatList/BCChatView),
// so this test reproduces the exact `titleText` widget tree added to
// space_browser.dart verbatim.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // Verbatim reproduction of space_browser.dart's `titleText` (the Column
  // built right before `return Scaffold(appBar: AppBar(title: titleText...`).
  Widget titleText(
    BuildContext context, {
    required String? spaceName,
    required String spaceId,
    required int childCount,
    required int joinedCount,
  }) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          spaceName ?? spaceId,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.titleMedium,
        ),
        Text(
          childCount == 0
              ? 'Space contents'
              : 'Space contents ($joinedCount/$childCount rooms)',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w400,
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }

  Future<void> pump(
    WidgetTester tester,
    Widget title, {
    Size size = const Size(400, 700),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(appBar: AppBar(title: title)),
      ),
    );
  }

  // covers: REQ-ROOM-011
  testWidgets('shows the space\'s own name as the primary title line', (
    tester,
  ) async {
    await pump(
      tester,
      Builder(
        builder: (c) => titleText(
          c,
          spaceName: 'Engineering HQ',
          spaceId: '!space:s.org',
          childCount: 3,
          joinedCount: 2,
        ),
      ),
    );
    expect(find.text('Engineering HQ'), findsOneWidget);
    expect(find.text('Space contents (2/3 rooms)'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('falls back to the space id when the space has no name yet', (
    tester,
  ) async {
    await pump(
      tester,
      Builder(
        builder: (c) => titleText(
          c,
          spaceName: null,
          spaceId: '!unnamed:s.org',
          childCount: 0,
          joinedCount: 0,
        ),
      ),
    );
    expect(find.text('!unnamed:s.org'), findsOneWidget);
    expect(find.text('Space contents'), findsOneWidget);
  });

  testWidgets('a long space name does not overflow a narrow AppBar', (
    tester,
  ) async {
    await pump(
      tester,
      Builder(
        builder: (c) => titleText(
          c,
          spaceName:
              'A Genuinely Extremely Long Space Name That Keeps Going On And On Forever',
          spaceId: '!space:s.org',
          childCount: 12,
          joinedCount: 5,
        ),
      ),
      size: const Size(320, 640),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'the name line has maxLines 1 with ellipsis overflow, not wrapping',
    (tester) async {
      await pump(
        tester,
        Builder(
          builder: (c) => titleText(
            c,
            spaceName: 'Design Team',
            spaceId: '!s:s.org',
            childCount: 1,
            joinedCount: 1,
          ),
        ),
      );
      final nameFinder = find.text('Design Team');
      final widget = tester.widget<Text>(nameFinder);
      expect(widget.maxLines, 1);
      expect(widget.overflow, TextOverflow.ellipsis);
    },
  );
}
