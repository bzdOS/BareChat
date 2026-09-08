<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# REQ-E2EE-016 — reconciliation

VERDICT IN AUDIT: missing
VERIFY QUALITY: ok
FIXED: 0
ANNOTATED: 0 tests

## Clauses

| # | clause | before | after | evidence |
|---|--------|--------|-------|----------|
| C1 | Two genuinely independent BareChat clients, each its own real account, in the same real encrypted room on a real homeserver: a message sent by one renders as decrypted plaintext on the other, in both directions; confirm server-side whether `/keys/claim` ever happened. | (new) | DEVICE-DONE | 2026-08-27: real two-client session (`@bc_alice:localhost`/`@bc_bob:localhost`, registered via open `m.login.dummy`, isolated Linux desktop builds each with its own `$HOME`/sqlite store/D-Bus session/Xvfb display). Both directions rendered "Unsupported message type" instead of decrypted content (screenshots + "View source" event dumps taken). `POST /_matrix/client/v3/keys/upload` with an empty body (spec: returns the caller's own `one_time_key_counts` without uploading) showed both accounts still at `signed_curve25519: 50` — untouched — after two sends in both directions and a full restart of the receiving client. See requirements/audit/e2ee_crypto.xml for the full evidence and reasoning ruling out host/sync contention as the cause. |

## Test quality

| test | check | action |
|------|-------|--------|
| (none) | — | No automated test exists for this; it requires two live, independent clients and a real homeserver, exactly what this pass used by hand |

## Duplicates

| a | b | identical in | action |
|---|---|--------------|--------|
| REQ-E2EE-016 | REQ-E2EE-003 | REQ-E2EE-016 is the receive/decrypt half of REQ-E2EE-003's C1, split out because it is proven false while the send half is proven true | REQ-E2EE-003 keeps the send-side claim; this entry owns receive/decrypt |

## ESCALATE

- **This blocks the rest of the E2EE real-device task.** E2 (device verification), E3 (key backup), E4 (cross-device restore), and E5 (recovery-key reset) all depend on messages being decryptable at all to be meaningfully checked end to end; with this broken, any of those that appeared to "work" would need re-verification once this is fixed, since they were only checkable at the account/API level, not by actually reading recovered plaintext.
- **Compounding UX defect, same investigation:** BareChat has no "Unable to decrypt" state anywhere in `lib/barechat/` (grep for that exact phrase and its usual variants returns nothing). A failed-to-decrypt event and a genuinely-unsupported event type both render as the same muted "Unsupported message type" placeholder (`lib/barechat/ui/widgets/message_bubble.dart`'s `_isUnsupported`/`_unsupportedBody`), so there is no way for a user — or anyone debugging this exact defect — to tell a security-relevant decrypt failure apart from an unrelated unsupported-content-type case from the UI alone.

## Notes

New requirement, split out of REQ-E2EE-003 (see that entry's updated audit `<gap>` and its
own reconcile report's 2026-08-27 update) rather than softening REQ-E2EE-003's existing
`implemented` verdict, per this project's standing rule that a partial outcome must split
into a proven-true part and a proven-false part instead of resting as a partial or as a
downgraded whole.

Root cause, updated 2026-08-27 after two further passes. The original "zero `/keys/claim`
calls" reading was a symptom consistent with several distinct mechanisms, and the mechanism it
suggested was NOT the one that mattered. Corrected account:

**Most of the cause was EXTERNAL and is now fixed upstream, pending re-verification.** An
in-process diagnostic run against the same homeserver, with matrix-sdk tracing enabled, showed
that `/keys/query` and `/keys/claim` DO fire and succeed once enough ordinary `sync_once` rounds
elapse, and that `share_room_key` completes with `PUT /sendToDevice/... status=200`. The room key
still never arrived: `SyncResponse.to_device.len()` was 0 on every sync round for both accounts
across three runs, including the round that delivered the message's own timeline event. Measured
off the field directly, not inferred from log silence.

That was a bug in the homeserver (`mrgd`'s `matrix-hs`, not ours). Its owner root-caused it: the
to-device drain used the ROOM sync `since` token as its acknowledgement cursor, while room events
and to-device messages share one global `stream_pos` counter — so a to-device message whose
position fell below the room cursor was garbage-collected as "already delivered" without ever
having been delivered. That explains the SHAPE of our data, not merely the fact: a race would
have produced scatter, and we saw a stable zero in every round of every run. Fixed upstream with
a per-device watermark (their commit b8ddd96); not yet deployed to the server we measured against.

**What remains OURS is smaller but real, and must not be masked by that fix:**

1. Device discovery completes only after several sync rounds following invite/join. Sending before
   then makes `share_room_key` succeed against ZERO known devices — no error, no warning.
   **Status: CONFIRMED 2026-08-27, reproduced twice against a proven-working server.**

   The homeserver's own to-device bug was fixed and deployed first, and a bare `curl` probe
   confirmed to-device now delivers once and exactly once (`PUT` 200, then
   `to_device events=1` in the next round and 0 after). So the server is out of the picture.

   A dedicated test then differed from the passing reference run by exactly one thing — the
   sender transmits the instant the other party has joined, without the two sync rounds that let
   her observe his `m.room.member` event.

   **That isolation took two attempts, and the first was invalid.** The first version also
   removed the recipient's own post-join sync rounds, which are what let his client upload its
   `device_keys` at all — a member's devices cannot appear in anyone's `/keys/query` until that
   member has uploaded them. So "0 devices" could equally have meant "the recipient never
   uploaded" rather than "the sender never queried": two variables removed, the result attributed
   to one. The homeserver's maintainer caught it. With the recipient's sync restored and only the
   sender's headroom removed, the result is unchanged, so the attribution now holds:

       [race] AT SEND TIME: erin's local members=[frank, erin]
       [race] AT SEND TIME: erin knows Ok(0) device(s) for frank
       [race] send SUCCEEDED: event_id=$dpKiXcz...
       [race] frank sees type=m.room.encrypted body=""
       [race] RACE CONFIRMED

   This REFUTES the earlier hypothesis recorded here, that the local member list was incomplete.
   It is not — both users are present. What is empty is the **device** list, because `/keys/query`
   has not completed. So `preshare_room_key` reads members successfully,
   `claim_one_time_keys` finds no devices to claim from, and `share_room_key` shares with zero
   recipients and SUCCEEDS. `matrix-sdk-base-0.18.0/src/client.rs:1021` picks recipients from the
   local state store and never fetches, so nothing upstream corrects it either.

   With two sync rounds of headroom the same code on the same server succeeds.

   **Scope correction, 2026-08-27, and it weakens the claim above.** An independent GUI run on a
   second node, two real processes against the patched server, sent immediately after the invite
   was accepted and the recipient READ THE PLAINTEXT. The operator was precise about why rather
   than deferring to our result: their `swaymsg`/`wtype` chain took roughly 1-3 seconds between
   the accept click and Return, not microseconds.

   That exposes an imprecision in this entry's own test. It removed the sender's SYNC ROUNDS, not
   wall-clock time — and those are not the same thing. A user who takes three seconds to type and
   press Enter accrues sync rounds during those three seconds. So the in-process test proves the
   MECHANISM exists (share_room_key succeeds against zero known devices, silently) but does NOT
   establish that an ordinary user reaches it. The race window is evidently narrower than a
   second or two, and GUI automation structurally cannot probe below that.

   Status, stated precisely: mechanism CONFIRMED, real-world reachability UNKNOWN. Deciding it
   needs a sub-second send, which means driving through the semantics tree
   (`ext.barechat.activate`, which bypasses the OS input stack entirely) rather than through a
   window-system input chain. Until then this must not be described as "a real user loses the
   first message" — that was the earlier wording here and it outran the evidence.
2. No "Unable to decrypt" UI state (see ESCALATE above) — ours, unaffected by the server fix.
3. `native/barechat_core/src/lib.rs:1262` initialises tracing with
   `EnvFilter::from_default_env()`, which with `RUST_LOG` unset passes ERROR only, while
   matrix-sdk logs crypto-request failures at `warn!`. The diagnostics that would have exposed
   all of the above were invisible by construction. Empirically confirmed: hours of GUI-pass logs
   contain zero INFO/WARN/DEBUG lines.

The lesson for whoever reads this next: our three defects did not cause the failure, they
guaranteed nobody would notice it. Either fix alone would have left encryption whose brokenness
was still undetectable.

SUMMARY: REQ-E2EE-016 clauses=1 test=0 test-weak=0 e2e-tool=0 device-done=1 device-todo=0 none=0 unknown=0 annotated=0 fixed=0 added=0 deleted=0 dupes=1 escalations=2
