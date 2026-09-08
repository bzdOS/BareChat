<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-ROOM-033 — reconciliation
VERDICT IN AUDIT: implemented
VERIFY QUALITY: ok
FIXED: 1 (C1/C2 assertion strengthened)
ANNOTATED: 2 tests now carry `covers: REQ-ROOM-033`
## Clauses
| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | Add multiple accounts; open room from Account A; verify details show Account A's content | TEST-WEAK | TEST | account_manager_test.dart:266-296 `switchTo to an account with no real session...` now asserts `expect(BareChatBackend().dbPath, bDbPath, reason: '...re-point the backend at the target account's own store...')` after `switchTo` — dbPath is what determines which account's rooms the backend actually reads |
| C2 | Switch to Account B; verify room shows Account B's content | TEST-WEAK | TEST | same test/assertion as C1 — the dbPath check is exactly "switch to B, verify content source is B's store" |
| C3 | Quick account switching works for all accounts | TEST-WEAK | TEST | account_manager_test.dart:298-330 (new) `switchTo works quickly and correctly across every registered account, in sequence...` — cycles through 3 accounts in 2 different orders, asserting `activeIndex` and `BareChatBackend().dbPath` land on the right account after every hop |
## Test quality
| test | check | action |
|------|-------|--------|
| account_manager_test.dart:266 | TEST-WEAK -> TEST | strengthened: added `expect(AccountManager().activeIndex, bIndex, ...)` and `expect(BareChatBackend().dbPath, bDbPath, ...)` after the existing `switchTo` call, keeping the pre-existing crash/no-fake-session assertions |
| account_manager_test.dart:298 (new) | new test for C3 | added; falsifiability checked below |
| account_switcher_orientation_test.dart:156 | still TEST — orthogonal concern (rotation doesn't reset selection), left as-is per its own header comment | no change |
## Duplicates
None
## ESCALATE
None
## Notes
The previous report's TEST-WEAK verdict rested only on
`account_switcher_orientation_test.dart`, which its own header comment
explicitly scopes to "does rotation ever change which account reads as
selected" — never actually calling `switchTo` with a live backend, by design
(it needs the native `.so`). That test still covers a real but different
thing (REQ-THEME-010's rotation-survival clause) and is left untouched.

What was actually missing was a test that calls the real `switchTo()` (the
`.so`-gated tests in `account_manager_test.dart` already do this, just
without checking `BareChatBackend().dbPath` against the target account
afterward) and asserts the backend ends up pointed at the target account's
own store — which is the mechanism by which "room shows Account B's content"
is true at all (the room list and any open room read through whichever
sqlite store the singleton backend is currently `init()`'d against, see
`account_manager.dart:224-244`). Two changes close this:

1. Strengthened the existing `switchTo` no-real-session test (C1/C2) to also
   assert `AccountManager().activeIndex` and `BareChatBackend().dbPath` match
   the target account after the switch.
2. Added a new test (C3) that round-trips `switchTo` across three accounts,
   in two different orders, asserting the same two facts after every hop —
   "quick switching works for all accounts" is exactly a sequence of
   single switches, each of which must land correctly.

Both are gated the same way every other `switchTo`-exercising test in this
file already is: `skip: soAvailable ? false : 'SKIP: ... not built'` — they
run whenever `native/barechat_core/target/debug/libbarechat_core.so` exists
(it does in this worktree, hardlinked/copied per the setup instructions), and
self-skip otherwise, matching the surrounding tests' convention exactly.

Falsifiability: temporarily changed `account_manager.dart:232` from
`await b.init(dbPath: target.dbPath);` to `await b.init(dbPath: null);` —
both the strengthened test and the new test failed with
`Expected: '/tmp/barechat_....db' Actual: <null>`. Reverted (confirmed via
`git diff --stat lib/barechat/app/account_manager.dart` showing no diff)
and reran the full file to confirm all 15 tests pass again.

Full room-*content* verification (message bodies, membership lists, etc.
actually differing per account) still needs a live homeserver and is
correctly out of hermetic-test reach here — `multi_account_sync_test.dart`
is the live-Synapse extension point for that, per this file's own comments,
and was not touched (out of scope: no new live-server dependency).

SUMMARY: REQ-ROOM-033 clauses=3 test=3 test-weak=0 e2e-tool=0 device-done=0 device-todo=0 none=0 unknown=0 annotated=2 fixed=1 added=1 deleted=0 dupes=0 escalations=0
