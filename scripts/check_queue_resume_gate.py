#!/usr/bin/env python3
"""Lint: the Rust core wakes the send queue in ONE place, and that place holds
back every room whose recipients are not verified.

Parsed as data (the source text of native/barechat_core/src, no build):
  1. `set_enabled(` is called only inside `fn enable_send_queue` of e2ee_guard.rs
     (test files tests_*.rs are fixtures and are skipped).
  2. enable_send_queue calls `refresh_rooms_before_queue_resume(` BEFORE its
     only `set_enabled(`, retries the held rooms in a `while !held.is_empty()`
     loop bounded by the deadline and QUEUE_RESUME_RETRY_PAUSE, and wakes the
     queue globally ONCE after that loop, unconditionally (no `held.is_empty()`
     condition around it: held rooms must not stall the account's sending).
  3. refresh_rooms_before_queue_resume marks a room ready only under
     `report.all_ok() && every_member_has_a_device` (the retry's criterion).
  4. Reading a user's devices and listing a room's members each go through ONE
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
        bad.append(f"{p.relative_to(root)}: set_enabled outside e2ee_guard::enable_send_queue")
owner = (src / OWNER).read_text(encoding="utf-8")
owner_nc = re.sub(r"//[^\n]*", "", owner)
body = fn_body(owner_nc, "enable_send_queue")
if body is None:
    bad.append(f"{OWNER}: fn enable_send_queue not found")
else:
    total = len(re.findall(r"\.set_enabled\(", owner_nc))
    if total != len(re.findall(r"\.set_enabled\(", body)):
        bad.append(f"{OWNER}: set_enabled outside enable_send_queue")
    r = body.find("refresh_rooms_before_queue_resume(")
    first = body.find(".set_enabled(")
    if r < 0 or (first >= 0 and r > first):
        bad.append(f"{OWNER}: enable_send_queue wakes the queue before refresh_rooms_before_queue_resume")
    loop_m = re.search(r"while !held\.is_empty\(\) \{.*?\n    \}\n", body, re.S)
    if not loop_m or "QUEUE_RESUME_RETRY_PAUSE" not in loop_m.group(0) or "deadline" not in loop_m.group(0):
        bad.append(f"{OWNER}: no retry loop over the held rooms bounded by the deadline")
    elif ".set_enabled(" in loop_m.group(0) or body.find(".set_enabled(") < loop_m.end():
        bad.append(f"{OWNER}: the wake must come once, after the retry loop")
    if re.search(r"if\s+held\.is_empty\(\)\s*\{[^}]*set_enabled", body) or re.search(r"if\s+[^{]*\{[^}]*set_enabled", body):
        bad.append(f"{OWNER}: the wake is conditional (a held room could stall sending)")
    if len(re.findall(r"\.set_enabled\(", body)) != 1:
        bad.append(f"{OWNER}: enable_send_queue must hold exactly one wake")
refresh = fn_body(owner_nc, "refresh_rooms_before_queue_resume")
if refresh is None or "if report.all_ok() && every_member_has_a_device {" not in refresh \
        or not re.search(r"if report\.all_ok\(\) && every_member_has_a_device \{\s*ready\.lock\(\)", refresh):
    bad.append(f"{OWNER}: a room becomes ready without all_ok() && every_member_has_a_device")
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
