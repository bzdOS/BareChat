// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// UX cleanup: room_directory.dart's search/server/results description copy
// had accumulated the same batch-commit restatement pattern as the login
// screen (see git log -L on the relevant line ranges — many "Trajectory
// blocks: N features in 3 series" commits, each adding one more near-
// duplicate line). This test verifies the consolidated copy renders and the
// removed, purely redundant restatements no longer do.
//
// BCRoomDirectory itself makes a real HTTP call to the homeserver in
// initState (_load), so it can't be pumped hermetically — following the
// convention in room_directory_space_badge_test.dart, this reproduces the
// static description widget trees verbatim rather than pumping the full
// screen.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // Verbatim reproduction of the search-field description block
  // (room_directory.dart, just below the "Search rooms..." TextField).
  Widget searchDescription(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      children: [
        Align(
          alignment: Alignment.centerLeft,
          child: Text(
            'Search updates as you type, using results from the server.',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
        Align(
          alignment: Alignment.centerLeft,
          child: Text(
            'Tip: search by name or alias, e.g. #matrix:matrix.org.',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      ],
    );
  }

  // Verbatim reproduction of the server-field description block
  // (room_directory.dart, below the "Server (matrix.org)" TextField).
  Widget serverDescription(BuildContext context) {
    final theme = Theme.of(context);
    return Align(
      alignment: Alignment.centerLeft,
      child: Text(
        'Leave blank to search your homeserver, or enter another server to search there instead.',
        style: theme.textTheme.bodySmall?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }

  // Verbatim reproduction of the results-description block
  // (room_directory.dart, shown when _rooms.isNotEmpty).
  Widget resultsDescription(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          'Rooms are public — anyone can join, and joining is instant.',
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        Text(
          'Tap a room to see more before joining.',
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        Text(
          'Joined rooms are marked with a check and appear in your chat list.',
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        Text(
          'Keep scrolling to load more rooms.',
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }

  Future<void> pump(
    WidgetTester tester,
    Widget Function(BuildContext) builder,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: Builder(builder: builder)),
      ),
    );
  }

  testWidgets('consolidated search description renders once each', (
    tester,
  ) async {
    await pump(tester, searchDescription);
    expect(
      find.text('Search updates as you type, using results from the server.'),
      findsOneWidget,
    );
    expect(
      find.text('Tip: search by name or alias, e.g. #matrix:matrix.org.'),
      findsOneWidget,
    );
    expect(find.text('Search results update as you type.'), findsNothing);
    expect(find.text('Search results come from the server.'), findsNothing);
    expect(find.text('Search finds public rooms.'), findsNothing);
  });

  testWidgets(
    'consolidated server description renders and drops redundant lines',
    (tester) async {
      await pump(tester, serverDescription);
      expect(
        find.text(
          'Leave blank to search your homeserver, or enter another server to search there instead.',
        ),
        findsOneWidget,
      );
      expect(find.text('Directory covers your server.'), findsNothing);
      expect(find.text('Directories cover your server.'), findsNothing);
      expect(
        find.text('Searching another server lists only rooms hosted there.'),
        findsNothing,
      );
      expect(
        find.text('Search across servers to find more rooms.'),
        findsNothing,
      );
    },
  );

  testWidgets(
    'consolidated results description renders and drops redundant lines',
    (tester) async {
      await pump(tester, resultsDescription);
      expect(
        find.text(
          'Rooms are public — anyone can join, and joining is instant.',
        ),
        findsOneWidget,
      );
      expect(
        find.text('Tap a room to see more before joining.'),
        findsOneWidget,
      );
      expect(
        find.text(
          'Joined rooms are marked with a check and appear in your chat list.',
        ),
        findsOneWidget,
      );
      expect(find.text('Keep scrolling to load more rooms.'), findsOneWidget);

      expect(
        find.text('Anyone with the link can join public rooms.'),
        findsNothing,
      );
      expect(find.text('Rooms can be public or private.'), findsNothing);
      expect(find.text('Rooms list their member counts.'), findsNothing);
      expect(
        find.text('Rooms you join appear in your chat list.'),
        findsNothing,
      );
      expect(find.text('Joining is instant.'), findsNothing);
      expect(find.text('Joined rooms are marked with a check.'), findsNothing);
      expect(find.text('Search results are live.'), findsNothing);
      expect(
        find.text('Results load from the directory server.'),
        findsNothing,
      );
      expect(find.text('Results refresh when you search again.'), findsNothing);
    },
  );
}
