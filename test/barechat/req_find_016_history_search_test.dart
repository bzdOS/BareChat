// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-FIND-016 (requirements/map/search_filter.xml,
// requirements/audit/search_filter.xml): "a user in a chat room with more
// history than is currently loaded searches for a word that appears only in
// an older message the timeline has not paged in yet, and the message is
// found without the user first having to scroll the room's history back to
// it."
//
// `barechat_search_messages` (the server-side /search FFI call) existed with
// zero callers anywhere in `lib/` before this change — grepped fresh across
// both `lib/` and `test/`, confirmed only bound (rust_sdk_backend.dart) and
// forwarded (barechat_backend.dart), never called. Its own behavior against
// a real homeserver is proven separately, at the Rust layer, by
// native/barechat_core/src/lib.rs's `search_messages_ffi_e2e` test module
// (a real, live mrgd-homeserver-reachability probe also found that specific
// homeserver's own `/search` endpoint returns `M_UNRECOGNIZED` — confirmed
// independent of this project's code via a bare curl call with no BareChat
// involved at all — while a real, unmodified Synapse instance answers the
// exact same request correctly; see this change's own report for both raw
// results). These tests cover the DART-side merge/wiring logic added on top
// of that now-verified FFI call: [ChatController]'s debounced call into it,
// scoped to this room and deduplicated against what the existing, always-on
// local [filterSearchResults] pass already covers, and its two required
// degradations — never called for an encrypted room (server-side search
// only ever sees ciphertext there) and a graceful, non-crashing fallback to
// "nothing extra" when the homeserver's call fails (e.g. exactly the
// M_UNRECOGNIZED case above) rather than surfacing an error for a feature
// that is, from the user's perspective, purely additive to a local search
// that already works.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:flutter_test/flutter_test.dart';

/// Same fake-`MatrixBackend`/`noSuchMethod`-fallback shape as
/// req_e2ee_020_chat_list_encryption_claim_test.dart's own `_FakeBackend` —
/// a scripted `searchMessages` answer (or a scripted failure), with a call
/// counter so a test can assert the encrypted-room path never calls it at
/// all, not merely that it ignores whatever comes back.
class _FakeSearchBackend implements MatrixBackend {
  final List<BCSearchResult> Function(String query)? onSearch;
  final Object? throwOnSearch;
  int searchCallCount = 0;
  final List<String> queriesSeen = [];

  _FakeSearchBackend({this.onSearch, this.throwOnSearch});

  @override
  String? get userId => '@me:localhost';

  @override
  Future<List<BCSearchResult>> searchMessages(String query) async {
    searchCallCount++;
    queriesSeen.add(query);
    if (throwOnSearch != null) throw throwOnSearch!;
    return onSearch?.call(query) ?? const [];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  const roomId = '!room:s.org';
  const otherRoomId = '!other:s.org';

  tearDown(BareChatBackend.resetBackend);

  testWidgets('a query the user typed is, after the debounce, answered by the real '
      'searchMessages call, scoped to this room and excluding anything the '
      'local (loaded-timeline) search already covers', (tester) async {
    final loadedMatch = BCSearchResult(
      roomId: roomId,
      eventId: 'already-loaded',
      sender: '@a:s.org',
      body: 'token in a loaded message',
      ts: 1,
    );
    final newMatch = BCSearchResult(
      roomId: roomId,
      eventId: 'not-loaded-yet',
      sender: '@b:s.org',
      body: 'token in an OLDER message',
      ts: 2,
    );
    final wrongRoomMatch = BCSearchResult(
      roomId: otherRoomId,
      eventId: 'wrong-room',
      sender: '@c:s.org',
      body: 'token in a different room',
      ts: 3,
    );

    final backend = _FakeSearchBackend(
      onSearch: (q) => [loadedMatch, newMatch, wrongRoomMatch],
    );
    BareChatBackend.injectTestBackend(backend);

    final ctrl = ChatController(roomId, BareChatBackend());
    // The loaded timeline already contains `already-loaded` — the pure
    // local filterSearchResults pass over this already surfaces it, so
    // the server-side merge must not duplicate it.
    ctrl.events = [
      BCEvent(
        'already-loaded',
        senderId: '@a:s.org',
        body: 'token in a loaded message',
        messageType: 'm.text',
        eventType: 'm.room.message',
      ),
    ];

    ctrl.toggleSearch();
    ctrl.setSearch('token');

    // Immediately after setSearch: debounced, not yet fired.
    expect(
      ctrl.historySearchLoading,
      isTrue,
      reason:
          'a non-empty query in an unencrypted room must start the debounced history search',
    );
    expect(
      ctrl.historyMatches,
      isEmpty,
      reason: 'must not show anything until the debounce actually fires',
    );
    expect(
      backend.searchCallCount,
      0,
      reason: 'must not call the backend before the debounce elapses',
    );

    await tester.pump(const Duration(milliseconds: 600));

    expect(backend.searchCallCount, 1);
    expect(backend.queriesSeen, ['token']);
    expect(ctrl.historySearchLoading, isFalse);
    expect(
      ctrl.historyMatches.map((r) => r.eventId).toSet(),
      {'not-loaded-yet'},
      reason:
          'REQ-FIND-016: only the genuinely new, same-room, '
          'not-yet-loaded match should surface — the already-loaded '
          'match is excluded (the local filter already shows it), and '
          'the other room\'s match is excluded (this room\'s search '
          'must not leak matches from a different room)',
    );
    ctrl.dispose();
  });

  testWidgets('an encrypted room never calls the server-side search at all', (tester) async {
    final backend = _FakeSearchBackend(
      onSearch: (q) => [
        BCSearchResult(
          roomId: roomId,
          eventId: 'e1',
          sender: '@a:s.org',
          body: 'token here',
          ts: 1,
        ),
      ],
    );
    BareChatBackend.injectTestBackend(backend);

    final ctrl = ChatController(roomId, BareChatBackend());
    ctrl.isEncrypted = true;

    ctrl.toggleSearch();
    ctrl.setSearch('token');
    await tester.pump(const Duration(milliseconds: 600));

    expect(
      backend.searchCallCount,
      0,
      reason:
          'REQ-FIND-016: Matrix server-side search only ever sees '
          'ciphertext in an encrypted room (confirmed live at the Rust '
          'layer — see search_messages_ffi_e2e::does_not_find_content_in_'
          'encrypted_rooms) — the UI must not even attempt the call there, '
          'and must never claim to search full history it fundamentally '
          'cannot search',
    );
    expect(ctrl.historyMatches, isEmpty);
    expect(
      ctrl.historySearchLoading,
      isFalse,
      reason:
          'must not show a perpetual loading state for a call that will never be made',
    );
    ctrl.dispose();
  });

  testWidgets(
    'a homeserver that fails the search call (e.g. one that does not '
    'implement /search at all — confirmed live against this project\'s own '
    'real test homeserver, which returns M_UNRECOGNIZED) degrades to no '
    'extra matches instead of throwing or leaving the UI stuck loading',
    (tester) async {
      final backend = _FakeSearchBackend(
        throwOnSearch: Exception('search failed'),
      );
      BareChatBackend.injectTestBackend(backend);

      final ctrl = ChatController(roomId, BareChatBackend());

      ctrl.toggleSearch();
      ctrl.setSearch('token');
      await tester.pump(const Duration(milliseconds: 600));

      expect(
        backend.searchCallCount,
        1,
        reason: 'the call must actually have been attempted',
      );
      expect(ctrl.historyMatches, isEmpty);
      expect(
        ctrl.historySearchLoading,
        isFalse,
        reason:
            'a failed server call must resolve the loading state, not '
            'leave the UI showing "Searching full history…" forever',
      );
      ctrl.dispose();
    },
  );

  testWidgets('clearing the search after results are shown drops them and resets '
      'the loading/search-mode state', (tester) async {
    final backend = _FakeSearchBackend(
      onSearch: (q) => [
        BCSearchResult(
          roomId: roomId,
          eventId: 'e1',
          sender: '@a:s.org',
          body: 'token here',
          ts: 1,
        ),
      ],
    );
    BareChatBackend.injectTestBackend(backend);

    final ctrl = ChatController(roomId, BareChatBackend());

    ctrl.toggleSearch();
    ctrl.setSearch('token');
    await tester.pump(const Duration(milliseconds: 600));
    expect(
      ctrl.historyMatches,
      isNotEmpty,
      reason: 'precondition: a match is showing',
    );

    ctrl.clearSearch();
    expect(ctrl.historyMatches, isEmpty);
    expect(ctrl.historySearchLoading, isFalse);
    expect(ctrl.searchMode, isFalse);
    ctrl.dispose();
  });

  testWidgets('closing search before the debounce elapses cancels the pending call '
      'entirely — it is never made at all, not merely ignored', (tester) async {
    final backend = _FakeSearchBackend(onSearch: (q) => const []);
    BareChatBackend.injectTestBackend(backend);

    final ctrl = ChatController(roomId, BareChatBackend());

    ctrl.toggleSearch();
    ctrl.setSearch('token');
    // Well under the 400ms debounce — the timer has not fired yet.
    await tester.pump(const Duration(milliseconds: 300));
    expect(backend.searchCallCount, 0, reason: 'precondition: debounce pending');
    ctrl.toggleSearch();

    await tester.pump(const Duration(milliseconds: 600));

    expect(
      backend.searchCallCount,
      0,
      reason:
          'closing search before the debounce fires must cancel the '
          'scheduled call outright, not let it fire into a closed search',
    );
    ctrl.dispose();
  });
}
