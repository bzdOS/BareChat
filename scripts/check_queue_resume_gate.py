#!/usr/bin/env python3
"""Lint: who stops and wakes the send queue in the Rust core.

Parsed as data (the source text of native/barechat_core/src, no build). Only the
shape is checked here; the behaviour is held by the core tests named below
(tests_send_queue_resume.rs).
  1. `set_enabled(` is called only in e2ee_guard.rs, in two functions:
     refresh_rooms_before_queue_resume stops a room's queue (`false`) before the
     first device query, enable_send_queue wakes (`true`).
     Test: nothing_queued_is_encrypted_before_the_device_list_answers.
  2. Every wake comes after refresh_rooms_before_queue_resume.
     Test: restore_does_not_wake_persisted_requests_before_the_recipients_are_refreshed.
  3. A wake of one room is in a loop that leaves out `unanswered`; the global
     wake is only under `if unanswered.is_empty()`.
     Tests: a_dependent_only_room_goes_while_another_room_is_held (the others
     go), a_device_list_that_never_arrives_holds_the_queue_no_longer_than_the_limit
     (the unanswered room waits), member_without_any_device_does_not_block_the_queue_after_the_budget
     (a room without devices does not stall the account).
  4. The hold has an end: enable_send_queue compares with QUEUE_RESUME_HOLD_LIMIT.
     Test: a_device_list_that_never_arrives_holds_the_queue_no_longer_than_the_limit.
  5. Reading a user's devices and listing a room's members each go through ONE
     function of e2ee_guard.rs: `.get_user_devices(` only inside
     `read_user_devices`, `.get_user_ids(` only inside `active_members`, and
     both bodies log a WARN on the error (no silent `if let Ok` / unwrap_or_default).
Usage: check_queue_resume_gate.py [--root <repo>]. Exit 1 with the offences.
"""
import pathlib
import re
import sys

root = pathlib.Path(__file__).resolve().parent.parent
if len(sys.argv) == 3 and sys.argv[1] == "--root":
    root = pathlib.Path(sys.argv[2])
src = root / "native/barechat_core/src"
OWNER = "e2ee_guard.rs"
bad = []


def fn_body(text, name):
    m = re.search(r"\n(?:pub(?:\([a-z]+\))? )?async fn " + name + r"\b", text)
    if not m:
        return None
    i = text.index("{", text.index(")", m.end()))
    depth, j = 0, i
    while j < len(text):
        depth += {"{": 1, "}": -1}.get(text[j], 0)
        if depth == 0:
            return text[i:j + 1]
        j += 1
    return None


for p in sorted(src.rglob("*.rs")):
    if p.name.startswith("tests_") or p.name.endswith("_tests.rs"):
        continue
    text = re.sub(r"//[^\n]*", "", p.read_text(encoding="utf-8"))
    for call, fn in (("get_user_devices", "read_user_devices"), ("get_user_ids", "active_members")):
        pat = r"\.\s*" + call + r"\s*\("
        if p.name != OWNER and re.search(pat, text):
            bad.append(f"{p.relative_to(root)}: {call} outside e2ee_guard::{fn}")
    if p.name != OWNER and re.search(r"\.set_enabled\(", text):
        bad.append(f"{p.relative_to(root)}: set_enabled outside e2ee_guard.rs")
owner = (src / OWNER).read_text(encoding="utf-8")
owner_nc = re.sub(r"//[^\n]*", "", owner)


def blocks(text, header):
    """(start, end) of the brace block each match of `header` (ending in `{`) opens."""
    for m in re.finditer(header, text):
        depth, j = 0, m.end() - 1
        while j < len(text):
            depth += {"{": 1, "}": -1}.get(text[j], 0)
            if depth == 0:
                yield m.end(), j
                break
            j += 1


def within(pos, text, header):
    return any(a <= pos < b for a, b in blocks(text, header))


body = fn_body(owner_nc, "enable_send_queue")
refresh = fn_body(owner_nc, "refresh_rooms_before_queue_resume")
if body is None or refresh is None:
    bad.append(f"{OWNER}: fn enable_send_queue or refresh_rooms_before_queue_resume not found")
else:
    calls = lambda t: len(re.findall(r"\.set_enabled\(", t))
    if calls(owner_nc) != calls(body) + calls(refresh):
        bad.append(f"{OWNER}: set_enabled outside the two functions that may call it")
    stops = [m.start() for m in re.finditer(r"\.set_enabled\(false\)", refresh)]
    query = refresh.find("refresh_recipient_devices(")
    if calls(refresh) != len(stops) or not stops or query < 0 or min(stops) > query:
        bad.append(f"{OWNER}: refresh_rooms_before_queue_resume must only stop queues, before the first query")
    wakes = [m.start() for m in re.finditer(r"\.set_enabled\(true\)", body)]
    if calls(body) != len(wakes) or not wakes:
        bad.append(f"{OWNER}: enable_send_queue must only wake, and must wake")
    first = body.find("refresh_rooms_before_queue_resume(")
    if first < 0 or any(w < first for w in wakes):
        bad.append(f"{OWNER}: the queue is woken before refresh_rooms_before_queue_resume")
    for w in wakes:
        if body[:w].rstrip().endswith("client.send_queue()"):
            if not within(w, body, r"if unanswered\.is_empty\(\) \{"):
                bad.append(f"{OWNER}: the global wake is not limited to an empty `unanswered`")
        elif not within(w, body, r"for [^{}]*!unanswered\.contains\([^{}]*\{"):
            bad.append(f"{OWNER}: a room is woken without leaving out `unanswered`")
    if not re.search(r">=\s*QUEUE_RESUME_HOLD_LIMIT", body):
        bad.append(f"{OWNER}: the hold of an unanswered room has no limit")
for call, fn in (("get_user_devices", "read_user_devices"), ("get_user_ids", "active_members")):
    pat = r"\.\s*" + call + r"\s*\("
    fb = fn_body(owner_nc, fn)
    if fb is None:
        bad.append(f"{OWNER}: fn {fn} not found")
        continue
    if len(re.findall(pat, owner_nc)) != len(re.findall(pat, fb)):
        bad.append(f"{OWNER}: {call} outside {fn}")
    if len(re.findall(pat, fb)) != 1 or "tracing::warn!" not in fb:
        bad.append(f"{OWNER}: {fn} must read once and log a WARN on the error")
if bad:
    print("\n".join(bad))
    sys.exit(1)
print("queue resume gate: ok")
