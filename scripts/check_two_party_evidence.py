#!/usr/bin/env python3

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Verify every "implemented" two-party requirement has a REVIEWED reason.

The bug this exists to catch
-----------------------------
REQ-E2EE-003's <verify> text was exact: "User A sends message in encrypted
room; User B on different device receives, decrypts, and reads identical
content." It was marked VERDICT="implemented" on evidence that was real,
detailed, and entirely produced by ONE client: a message was sent and read
back through `barechat_get_messages` by the SAME account that sent it. The
sender always holds the megolm session it created, so that test cannot fail
on the one thing the requirement actually asks about. Two real clients on a
real server later proved room-key sharing was completely broken in both
directions — the "implemented" verdict was wrong, and had been wrong since
the evidence was written, because nobody asked whether the SECOND party in a
two-party requirement was ever actually a second, independent party.

A 2026-08-27 audit pass swept every implemented requirement whose <verify>
text names a second participant and found this exact pattern repeated across
at least a dozen other requirements — restore-on-a-second-device, encrypted
call signaling, self-destruct messages, read receipts, presence, custom
profile fields, and more. Some were genuine self-tests wrongly marked
implemented; some were fine (the "second party" in the evidence really was
an independent account/process); a few were flagged by the phrase search but
aren't actually at risk (e.g. a same-account multi-device UI feature with no
privileged shortcut). All three outcomes are legitimate — what is NOT
legitimate is an implemented verdict on two-party verify text that nobody
has actually looked at.

What this checker enforces
---------------------------
For every requirement whose <verify> text (requirements/map/*.xml) matches
a curated "this describes a two-party interaction" phrase list, AND whose
audit entry (requirements/audit/*.xml) carries VERDICT="implemented": that
requirement ID must appear in the REVIEWED dict below, with a one-line
reason for the classification (PROVEN two real independent participants,
NARROWED to a scope the evidence actually supports with the unproven half
split into its own tracked ID, or NOT-TWO-PARTY because the phrase match
was a false positive and no real second-party risk exists). An unreviewed
match fails the build loudly instead of silently staying "implemented".

This is the same shape as check_backend_reachability.py's ALLOWED dict and
check_sdk_pinned.py's EXPECTED constants: a mechanically-enforced list that
must be updated, with a reason, by whoever adds or changes the requirement
it covers. It does not try to infer "genuineness" from the evidence prose
itself (see LIMITS below for why).

Design choice: ALLOWED-dict vs. an in-file marker convention
--------------------------------------------------------------
An earlier design considered a stronger mechanism: require every such audit
entry to end with a literal `TWO-PARTY-STATUS: PROVEN|NARROWED|NOT-APPLICABLE`
tag inside its own <gap>, checked structurally rather than via a lookup
table here. That is more durable in principle (the reviewed status lives
next to the evidence it describes, not in a separate script), but it would
have required retrofitting a tag onto every one of the ~30 entries this
first pass already found, in files this script does not own, as a
mechanical afterthought rather than a reviewed judgment call at write time.
This project's own two existing precedents for "list of reviewed exceptions
with reasons" (ALLOWED / EXPECTED, cited above) live in the checker, not the
data — so REVIEWED follows that precedent. If this dict grows past what's
comfortable to review in one file, migrating to the in-file tag is the
natural next step; it was scoped out of this pass only for time, not
because the idea is wrong.

Why a curated phrase list, not a cleverer heuristic
-----------------------------------------------------
A phrase list is a floor, not a ceiling: "on a second device", "another
user", "the recipient" and similar catch most genuinely two-party verify
text, and they also catch some requirements that only incidentally mention
another person without needing one to prove the requirement (REQ-CHAT-023,
"pin a message FROM another user", is a local action on an
already-delivered message — no live second party is needed to test it). A
cleverer heuristic (NLP-ish "is this describing an interaction") would
silently misfire on cases exactly like that one, and misfiring quietly is
worse than a simple list that is explicit about over-matching: every
over-match still needs a REVIEWED entry, and that entry says so.

LIMITS — read before trusting a PASS
--------------------------------------
1. This checker does NOT read the evidence text to judge whether a "PROVEN"
   classification is actually still true. It trusts the REVIEWED dict. If an
   audit entry's evidence is rewritten to something weaker while the ID
   stays in REVIEWED as PROVEN, this checker will not catch it. The dict is
   a claim that someone looked, at the time they looked — same limitation as
   check_backend_reachability's ALLOWED dict has always had.
2. The phrase list is English prose matching, approximate by construction.
   It will both over-match (harmless: those just need a NOT-TWO-PARTY
   REVIEWED entry) and can under-match (a two-party requirement phrased
   without any listed phrase, e.g. "the other side sees it", slips through
   silently). Widen TWO_PARTY_PHRASES if you find one.
3. It only ever looks at VERDICT="implemented" entries. A requirement marked
   "missing" or "unclear" for the right reasons is not re-litigated here.
4. It has no way to verify a NARROWED entry's split-target ID is honest
   beyond checking that ID exists with VERDICT="missing" in the same audit
   tree — it does not check that the split ID's own <verify> text actually
   covers the narrowed-away claim.

Usage: python3 scripts/check_two_party_evidence.py
Exit 0 = every two-party-phrased implemented requirement is reviewed.
Exit 1 = at least one is not, or a REVIEWED entry's split ID is dangling.
Exit 2 = the extraction regex found nothing at all (loud failure, not a
         vacuous pass — see check_backend_reachability's `main()` for the
         same convention).
"""
import glob
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
MAP_GLOB = os.path.join(ROOT, 'requirements/map/*.xml')
AUDIT_GLOB = os.path.join(ROOT, 'requirements/audit/*.xml')

# Curated, deliberately over-inclusive. See "Why a curated phrase list"
# above. Matched case-insensitively as a plain substring of <verify> text.
TWO_PARTY_PHRASES = [
    'second device', 'different device', 'another device', 'other device',
    'second account', 'another account', 'two accounts',
    'another user', 'other user', 'another person', 'other person',
    'another client', 'other client', 'recipient', 'invitee',
    'another real user', 'have another user', 'a second real',
]

# Each entry: REQ ID -> (status, reason). status is one of:
#   'PROVEN'        — evidence names two real, independent accounts/clients/
#                      processes, and the interaction genuinely could have
#                      failed (no privileged shortcut like self-decrypt).
#   'NARROWED'      — the implemented verdict was narrowed to the part the
#                      evidence actually supports; the unproven two-party
#                      half was split into a new ID (must be VERDICT=missing
#                      in the same audit tree — checked below).
#   'NOT-TWO-PARTY' — the phrase match is a false positive: no genuine
#                      second-party risk exists for this requirement.
REVIEWED = {
    'REQ-CHAT-068': ('NARROWED',
        'REQ-CHAT-072: the status icon, state derivation and remote-deleted mark are exercised in one process only is not proven; split to REQ-CHAT-072'),
    'REQ-CHAT-071': ('NARROWED',
        'REQ-CHAT-073: local hide, restart persistence and dialog text are proven in one process with synthetic events is not proven; split to REQ-CHAT-073'),
    'REQ-MEDIA-059': ('NARROWED',
        'REQ-MEDIA-069: at-rest encryption, forget-room erase and erase on a synthetic redaction are proven in one process; real second-account delete is not proven; split to REQ-MEDIA-069'),
    'REQ-MEDIA-060': ('NARROWED',
        'REQ-MEDIA-070: index-based erase after store reopen is proven through the raw-event function in one process; real-sync redaction by a second account is not proven; split to REQ-MEDIA-070'),
    'REQ-CHAT-002': ('NARROWED',
        'multi-file send proven; recipient-side delivery split to REQ-CHAT-066'),
    'REQ-CHAT-007': ('PROVEN',
        'REQ-CHAT-013 evidence: bob marks read, alice reads the receipt via '
        "her own independent sync — genuine cross-account round trip"),
    'REQ-CHAT-013': ('PROVEN',
        'tool/e2e_server_check.dart: bob marks read, alice sees the real '
        'm.read receipt via her own independent client/sync'),
    'REQ-CHAT-023': ('NOT-TWO-PARTY',
        'pin/unpin is a local action on an already-delivered message; no '
        'live second party is needed to prove or disprove this behavior'),
    'REQ-CHAT-035': ('NARROWED',
        'merge/ordering algorithm proven by unit test; live lock-screen + '
        'real second-account delivery split to REQ-CHAT-067'),
    'REQ-CHAT-046': ('PROVEN',
        "live beacon test explicitly reads bob's own independent session, "
        "not alice's own local state, for both position updates and stop"),
    'REQ-CHAT-052': ('PROVEN',
        "bob's own independent sync reads back alice's custom state event"),
    'REQ-CHAT-053': ('PROVEN',
        'backup/recovery UI and multi-account support proven here; the '
        'actual cross-device restore-of-content claim is the same clause '
        'tracked as REQ-E2EE-017, which has since been proven there with a '
        'real two-OS-process test'),
    'REQ-CHAT-060': ('PROVEN',
        "alice reads a real presence value for bob via her own independent "
        "sync, not a value bob's own client reported about itself"),
    'REQ-E2EE-002': ('PROVEN',
        'recovery-key RPC plumbing proven here; genuine second-device '
        'restore-of-content was split to REQ-E2EE-017 and has since been '
        'proven there with a real two-OS-process test — together the two '
        'entries now cover both halves of this clause'),
    'REQ-E2EE-003': ('PROVEN',
        'send-side encryption proven here; receive/decrypt was split to '
        'REQ-E2EE-016 (the finding this whole checker exists to generalize '
        'from), which was root-caused and fixed 2026-08-28 with its own '
        'genuinely-separate-OS-process acceptance evidence — together the '
        'two entries now cover both halves of the two-party claim'),
    'REQ-E2EE-006': ('PROVEN',
        'plain-room signaling relay and sender-side encryption proven here; '
        'receiver decrypting an ENCRYPTED call invite was split to '
        'REQ-E2EE-018 and has since been proven there with a real '
        'two-OS-process test — together the two entries now cover both '
        'halves of encrypted call signaling'),
    'REQ-E2EE-010': ('PROVEN',
        'expiry field survives the send path here; a genuine second '
        'recipient decrypting/expiring the message was split to '
        'REQ-E2EE-019 and has since been proven there with a real '
        'two-OS-process test — together the two entries now cover both '
        'halves of this requirement'),
    'REQ-EMOJI-015': ('NARROWED',
        'local suppression/text-building logic proven; live cross-account '
        'reaction notification split to REQ-EMOJI-022'),
    'REQ-MEDIA-003': ('NARROWED',
        'unrestricted-upload path proven; recipient actually viewing the '
        'video split to REQ-MEDIA-048'),
    'REQ-MEDIA-027': ('NARROWED',
        'strip() exists and is wired in; it has never run against a real '
        'photo with GPS data on any device — split to REQ-MEDIA-050'),
    'REQ-MEDIA-055': ('NOT-TWO-PARTY',
        '"open a room" only names where the composer under test lives; the '
        'requirement itself (a picked file staging in the pending-'
        'attachment bar, including after a simulated process-death '
        'recovery) is single-account, single-process — no second device or '
        'account is needed to prove it, and none is used in the evidence'),
    'REQ-MEDIA-045': ('NARROWED',
        'real OS-level AGC/echo-cancel/noise-suppress flags proven passed '
        'to the recorder; second-user audibility split to REQ-MEDIA-049'),
    'REQ-MISC-012': ('NOT-TWO-PARTY',
        'device rename/collision is single-account, multi-device-of-your-'
        'own-account UI state; deviceNameCollides is unit-tested directly '
        'with no privileged shortcut a second account would expose'),
    'REQ-MISC-016': ('NARROWED',
        'field set/get/delete/list proven for the owning account; '
        'visibility to a second account split to REQ-MISC-027'),
    'REQ-PUSH-001': ('NARROWED',
        'cold-launch tap routing proven against a synthesized payload; live '
        'cross-account send-while-closed split to REQ-PUSH-029'),
    'REQ-PUSH-008': ('PROVEN',
        'two real accounts, live in-process AND real on-device force-stop + '
        'UnifiedPush wake, confirmed via adb dumpsys/logcat correct '
        'per-account attribution — the most thorough two-party evidence in '
        'this tree'),
    'REQ-PUSH-020': ('NOT-TWO-PARTY',
        'suppression toggles evaluate identically regardless of who '
        'triggered the underlying event; a synthetic event exercises the '
        'exact same code path a real cross-account one would, no '
        'privileged shortcut like self-decrypt exists here'),
    'REQ-ROOM-005': ('NARROWED',
        'single-device accept/decline proven; idempotent multi-device join '
        'split to REQ-ROOM-038'),
    'REQ-ROOM-006': ('NARROWED',
        'local filter/count/refresh UI proven; cross-device room-added-to-'
        'space visibility split to REQ-ROOM-039'),
    'REQ-ROOM-011': ('NARROWED',
        'local rendering + listener-driven re-render proven; cross-device '
        'change propagation split to REQ-ROOM-040'),
    'REQ-ROOM-016': ('NARROWED',
        'display name survives set/self-read-back; visibility to a genuinely '
        'second account split to REQ-ROOM-037'),
    'REQ-ROOM-024': ('NARROWED',
        'local unread indicator + server-side receipt send proven; cross-'
        'device propagation split to REQ-ROOM-041'),
    'REQ-SMALL-001': ('PROVEN',
        "plain-room call signaling: bob's own independent getMessages sees "
        "alice's exact SDP/ICE/hangup content; media transport itself is "
        'already tracked separately as REQ-CALL-005'),
    'REQ-THEME-031': ('PROVEN',
        "live kick test: alice kicks bob, bob's own independent sync "
        'reports membership=leave, confirming the real protocol assumption '
        '_checkStillMember relies on'),
    'REQ-E2EE-021': ('PROVEN',
        'receive-side verify text asks to CONSTRUCT a synthetic undecryptable '
        'event, not to obtain one from a live second party -- message_bubble_test.dart '
        'does exactly that. Send-side is the same live test as REQ-E2EE-024/025: a '
        "recipient's zero-device state is confirmed by a genuine /keys/query round trip "
        'against the real homeserver, which is the arbiter this verify text names, not '
        'either client\'s in-process state'),
    'REQ-E2EE-024': ('PROVEN',
        "e2ee_zero_recipient_send::true_zero_recipient_devices_blocks_the_checked_send: "
        "bob is a real registered account whose client never once calls sync_once, so "
        "matrix-sdk never uploads his device_keys (upload is a side effect of "
        "send_outgoing_requests, only ever invoked from sync_once/sync_stream). A live "
        "/keys/query against the real homeserver at 127.0.0.1:8449 confirms zero known "
        "devices -- the verify text's own bar ('confirmed via a live /keys/query') -- and "
        "the checked send correctly errors where the raw primitive still 'succeeds'. Both "
        "clients run in one test process, which is sufficient here and is NOT the "
        "REQ-E2EE-003 shape (a sender trivially holding its own megolm session): the fact "
        "under test is server-side state (does the homeserver have any keys for bob), not "
        "client-side state either process could fake by sharing memory"),
    'REQ-E2EE-025': ('PROVEN',
        'e2ee_no_olm_withheld: a real device is published via a raw, direct POST '
        '/keys/upload this test builds itself (never through sync_once), with device_keys '
        'present and one_time_keys deliberately left at their empty default -- exactly '
        "the verify text's own scenario. The send observably proceeds as ordinary success "
        "today (an m.room_key.withheld/m.no_olm to-device message replaces the real share, "
        "silently) confirmed against the live server, which is what makes this PROVEN "
        "rather than NARROWED: the defect and the fix both rest on the homeserver's real "
        "/keys/claim response, not on any one-process shortcut"),
    'REQ-MISC-025': ('PROVEN',
        "this entry's own evidence is single-process (author-gating, local-viewer "
        "removal) and would only be NARROWED on its own. But the verify text's two-party "
        "half is fully proven, just in a linked entry rather than this one's own text: "
        "REQ-MISC-032 (VERDICT=implemented) uses two genuinely separate OS processes "
        "(tool/harness/req_misc_032_story_delete.dart, modeled on phase1_e2ee.dart's "
        "proven two-independent-FFI-clients shape) to confirm the deletion is a real "
        "server-side redaction a second, independent account observes. The claim as a "
        "whole is proven; it is simply split across two requirement entries instead of "
        "carried by one"),
}


def load_verify_text() -> dict:
    """ID -> verify text (raw, unescaped) from requirements/map/*.xml."""
    out = {}
    for path in sorted(glob.glob(MAP_GLOB)):
        with open(path) as fh:
            text = fh.read()
        for m in re.finditer(
                r'<(\w+)_req ID="(REQ-[A-Z0-9-]+)"[^>]*>(.*?)</\1_req>',
                text, re.S):
            req_id, body = m.group(2), m.group(3)
            vm = re.search(r'<verify>(.*?)</verify>', body, re.S)
            if vm:
                out[req_id] = re.sub(r'\s+', ' ', vm.group(1)).strip()
    return out


def load_verdicts() -> dict:
    """ID -> VERDICT from requirements/audit/*.xml."""
    out = {}
    for path in sorted(glob.glob(AUDIT_GLOB)):
        with open(path) as fh:
            text = fh.read()
        for m in re.finditer(
                r'ID="(REQ-[A-Z0-9-]+)"\s+VERDICT="(\w+)"', text):
            out[m.group(1)] = m.group(2)
    return out


def is_two_party(verify_text: str) -> bool:
    low = verify_text.lower()
    return any(phrase in low for phrase in TWO_PARTY_PHRASES)


def main() -> int:
    verify = load_verify_text()
    verdicts = load_verdicts()

    if not verify or not verdicts:
        print('check_two_party_evidence: parsed 0 requirements from '
              f'{os.path.relpath(MAP_GLOB, ROOT)} / '
              f'{os.path.relpath(AUDIT_GLOB, ROOT)} — the extraction regex '
              'has probably drifted from the XML shape. Failing loudly '
              'rather than reporting a vacuous pass.')
        return 2

    candidates = sorted(
        req_id for req_id, text in verify.items()
        if is_two_party(text) and verdicts.get(req_id) == 'implemented'
    )

    print(f'check_two_party_evidence: {len(verify)} requirements scanned, '
          f'{len(candidates)} implemented + two-party-phrased.')

    unreviewed = [c for c in candidates if c not in REVIEWED]
    stale = sorted(
        set(REVIEWED) - set(candidates)
        # a REVIEWED entry for an ID no longer implemented, or no longer
        # two-party-phrased, or renamed/removed, is stale — not wrong, just
        # needs a human to confirm and drop it
    )

    dangling_splits = []
    for req_id in candidates:
        if req_id not in REVIEWED:
            continue
        status, reason = REVIEWED[req_id]
        if status == 'NARROWED':
            m = re.search(r'REQ-[A-Z0-9]+-\d+', reason)
            if not m:
                dangling_splits.append(
                    (req_id, 'NARROWED reason names no split ID'))
                continue
            split_id = m.group(0)
            if verdicts.get(split_id) != 'missing':
                dangling_splits.append((
                    req_id,
                    f'split target {split_id} is not VERDICT="missing" '
                    f'in the audit tree (got {verdicts.get(split_id)!r})'))

    if unreviewed:
        print('\nImplemented, two-party-phrased, and NOT in REVIEWED:')
        for req_id in unreviewed:
            print(f'  {req_id}: {verify[req_id][:100]}')
        print('\nEach of these claims a real second participant in its own '
              '<verify> text and is marked VERDICT="implemented". Read its '
              'evidence: does it show two genuinely independent accounts/'
              'clients/processes, or one process/account acting on itself? '
              'Add a REVIEWED entry (PROVEN / NARROWED / NOT-TWO-PARTY) with '
              'a concrete reason — do not guess, an honest UNCLEAR verdict '
              'in the audit XML is fine too.')

    if dangling_splits:
        print('\nNARROWED entries whose split target does not check out:')
        for req_id, why in dangling_splits:
            print(f'  {req_id}: {why}')

    if stale:
        print('\nREVIEWED entries that no longer match a candidate '
              '(confirm and remove):')
        for req_id in stale:
            print(f'  {req_id}')

    if unreviewed or dangling_splits:
        return 1
    print('OK: every implemented, two-party-phrased requirement has a '
          'reviewed classification, and every NARROWED split target exists.')
    return 0


if __name__ == '__main__':
    sys.exit(main())
