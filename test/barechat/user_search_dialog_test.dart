// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-FIND-011 (#1574): chat_list.dart's "New Direct Message" used to be a
// bare "User ID" text field with no search at all — you had to already
// know the exact @user:server.org. BCUserSearchDialog searches the
// homeserver's user directory (debounced) by display name/user id, while
// still accepting a full Matrix ID directly (some target users won't be in
// the directory — a different-server user, or a homeserver with the
// directory disabled — so the old capability isn't lost).
//
// The dialog takes a plain search callback (not the concrete
// BareChatBackend, which has no FFI mocking seam) specifically so it can be
// driven here with a fake, deterministic "backend".
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_list.dart';
import 'package:barechat/barechat/ui/widgets/bc_avatar.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

// covers: REQ-FIND-011
void main() {
  testWidgets('typing nothing shows the initial hint, no request made', (
    tester,
  ) async {
    var calls = 0;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: BCUserSearchDialog(
          search: (q) async {
            calls++;
            return [];
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Type a name or Matrix ID to search'), findsOneWidget);
    expect(calls, 0);
  });

  testWidgets(
    'a debounced search shows matching results with display name and id',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: BCUserSearchDialog(
            search: (q) async => [
              BCUser('@bob:example.org', displayName: 'Bob Smith'),
            ],
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField), 'bob');
      await tester.pump(
        const Duration(milliseconds: 400),
      ); // past the 350ms debounce
      await tester.pump();

      expect(find.text('Bob Smith'), findsOneWidget);
      expect(find.text('@bob:example.org'), findsOneWidget);
    },
  );

  testWidgets('search does not fire before the debounce window elapses', (
    tester,
  ) async {
    var calls = 0;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: BCUserSearchDialog(
          search: (q) async {
            calls++;
            return [];
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), 'b');
    await tester.pump(const Duration(milliseconds: 100));
    expect(
      calls,
      0,
      reason: 'must wait for the debounce, not search on every keystroke',
    );

    await tester.pump(const Duration(milliseconds: 300));
    expect(calls, 1);
  });

  testWidgets('tapping a result pops the dialog with that user\'s id', (
    tester,
  ) async {
    String? picked;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: Builder(
          builder: (context) => Scaffold(
            body: ElevatedButton(
              onPressed: () async {
                picked = await showDialog<String>(
                  context: context,
                  builder: (ctx) => BCUserSearchDialog(
                    search: (q) async => [
                      BCUser('@carol:example.org', displayName: 'Carol'),
                    ],
                  ),
                );
              },
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'car');
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Carol'));
    await tester.pumpAndSettle();

    expect(picked, '@carol:example.org');
  });

  testWidgets('no matches shows an empty-state message, not a blank list', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: BCUserSearchDialog(search: (q) async => []),
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), 'zzz-nobody');
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();

    expect(find.text('No matching users found'), findsOneWidget);
  });

  testWidgets(
    'a full-looking Matrix ID is always offered directly, even with no directory match',
    (tester) async {
      String? picked;
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                onPressed: () async {
                  picked = await showDialog<String>(
                    context: context,
                    // Simulates a cross-server user (or directory-disabled
                    // homeserver) that the directory search can't find at all.
                    builder: (ctx) =>
                        BCUserSearchDialog(search: (q) async => []),
                  );
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '@dave:otherserver.org');
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();

      expect(find.text('Use this Matrix ID directly'), findsOneWidget);
      // The typed text also shows up inside the TextField's own EditableText,
      // so target the ListTile's copy specifically.
      await tester.tap(find.widgetWithText(ListTile, '@dave:otherserver.org'));
      await tester.pumpAndSettle();

      expect(picked, '@dave:otherserver.org');
    },
  );

  testWidgets(
    'submitting a full Matrix ID via the keyboard action also works',
    (tester) async {
      String? picked;
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                onPressed: () async {
                  picked = await showDialog<String>(
                    context: context,
                    builder: (ctx) =>
                        BCUserSearchDialog(search: (q) async => []),
                  );
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '@erin:example.org');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();

      expect(picked, '@erin:example.org');
    },
  );

  testWidgets(
    'a search failure shows an error instead of crashing or hanging silently',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: BCUserSearchDialog(
            search: (q) async => throw Exception('network down'),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField), 'anyone');
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump();

      expect(find.text('Search failed'), findsOneWidget);
    },
  );

  testWidgets(
    'clearing the query back to empty clears results and goes back to the hint',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: BCUserSearchDialog(
            search: (q) async => [
              BCUser('@bob:example.org', displayName: 'Bob'),
            ],
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField), 'bob');
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump();
      expect(find.text('Bob'), findsOneWidget);

      await tester.enterText(find.byType(TextField), '');
      await tester.pump();

      expect(find.text('Bob'), findsNothing);
      expect(find.text('Type a name or Matrix ID to search'), findsOneWidget);
    },
  );

  testWidgets(
    'a result carrying an mxc:// avatar is wired through the given resolveMxc',
    (tester) async {
      // Regression check: BareChatBackend.resolveMxc turns an `mxc://` URI
      // into a real downloadable https URL; BCAvatar only does that
      // translation when given a `resolveMxc` callback. Since a homeserver
      // user-directory result's avatar_url (native/barechat_core/src/lib.rs's
      // barechat_search_user_directory) is a raw mxc:// string, the result
      // row must forward BCUserSearchDialog's own resolveMxc into BCAvatar —
      // otherwise the avatar silently never loads (NetworkImage doesn't
      // understand mxc://). Uses a fake resolveMxc (not BareChatBackend's
      // real one) because BareChatBackend's `_auth` is only initialized by
      // the real running app, not by this bare widget test.
      //
      // Once resolved, CircleAvatar actually attempts to fetch the resulting
      // "https://" URL for real, which flutter_test's offline HttpClient
      // always answers with a 400 (a harness artifact, not a bug in this
      // fix) — expected and consumed via tester.takeException() below,
      // exactly as Flutter's own test docs recommend for NetworkImage in
      // widget tests.
      var resolveCalls = 0;
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: BCUserSearchDialog(
            search: (q) async => [
              BCUser(
                '@bob:example.org',
                displayName: 'Bob Smith',
                avatarUrl: 'mxc://example.org/abc123',
              ),
            ],
            resolveMxc: (mxc) {
              resolveCalls++;
              return 'https://example.org/_matrix/media/v3/download/example.org/abc123';
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField), 'bob');
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump();
      // Consume the expected offline-harness NetworkImageLoadException so it
      // doesn't fail this test — resolveMxc having actually run (checked
      // below) is what this test cares about, not a real image fetch.
      tester.takeException();

      final avatar = tester.widget<BCAvatar>(find.byType(BCAvatar));
      expect(avatar.avatarUrl, 'mxc://example.org/abc123');
      expect(
        avatar.resolveMxc,
        isNotNull,
        reason:
            'without a resolveMxc callback, BCAvatar hands the raw mxc:// '
            'string straight to NetworkImage, which cannot load it',
      );
      expect(
        resolveCalls,
        greaterThan(0),
        reason:
            'BCAvatar must actually invoke the resolveMxc it was given for an mxc:// url',
      );
    },
  );

  testWidgets('Cancel pops with no selection', (tester) async {
    String? picked = 'unset';
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: Builder(
          builder: (context) => Scaffold(
            body: ElevatedButton(
              onPressed: () async {
                picked = await showDialog<String>(
                  context: context,
                  builder: (ctx) => BCUserSearchDialog(search: (q) async => []),
                );
              },
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();

    expect(picked, isNull);
  });
}
