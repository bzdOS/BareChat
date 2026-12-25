#!/usr/bin/env python3
"""Falsifies check_queue_resume_gate.py in both directions on copies of the
source: the real tree passes; each seeded defect makes it fail."""
import pathlib, shutil, subprocess, sys, tempfile

HERE = pathlib.Path(__file__).resolve().parent
ROOT = HERE.parent
SCRIPT = HERE / "check_queue_resume_gate.py"
GOOD = (ROOT / "native/barechat_core/src/e2ee_guard.rs").read_text()


def run(e2ee, extra=None):
    with tempfile.TemporaryDirectory() as d:
        s = pathlib.Path(d) / "native/barechat_core/src"
        s.mkdir(parents=True)
        (s / "e2ee_guard.rs").write_text(e2ee)
        (s / "other.rs").write_text(extra or "fn f() {}\n")
        r = subprocess.run([sys.executable, "-I", str(SCRIPT), "--root", d], capture_output=True, text=True)
        return r.returncode, r.stdout


def mutated(old, new):
    """The guard source with one seeded defect; a stale anchor is an error, not
    a silent run on the untouched source."""
    assert old in GOOD, f"mutation anchor is gone from e2ee_guard.rs: {old!r}"
    return GOOD.replace(old, new, 1)


GLOBAL = "        client.send_queue().set_enabled(true).await;\n"
STOP = "        room.send_queue().set_enabled(false);\n"
ONE = "if let Some(room) = client.get_room(room_id) { room.send_queue().set_enabled(true); }"
fails = 0
def expect(name, code, got):
    global fails
    ok = got[0] == code
    print(("ok   " if ok else "FAIL ") + name + f" (rc={got[0]}) {got[1].strip()}")
    fails += 0 if ok else 1

expect("untouched source passes", 0, run(GOOD))
expect("set_enabled in another file", 1, run(GOOD, "fn f(c: &C) { c.send_queue().set_enabled(true); }\n"))
expect("global wake whatever is unanswered", 1, run(mutated("    if unanswered.is_empty() {\n        ResumeEpisode::end", "    client.send_queue().set_enabled(true).await;\n    if unanswered.is_empty() {\n        ResumeEpisode::end")))
expect("global wake in the branch that holds rooms", 1, run(mutated(ONE, "client.send_queue().set_enabled(true).await;")))
expect("a room woken though unanswered", 1, run(mutated(".filter(|r| !unanswered.contains(r))", "")))
expect("wake before the refresh", 1, run(mutated("    let episode = ResumeEpisode::enter", GLOBAL + "    let episode = ResumeEpisode::enter")))
expect("a queue not stopped before the query", 1, run(mutated(STOP, "")))
expect("a wake while only stopping is due", 1, run(mutated(STOP, STOP.replace("false", "true"))))
expect("a wake in a third function", 1, run(GOOD + "\nasync fn sneaky0(r: &Room) { r.send_queue().set_enabled(true); }\n"))
expect("a hold without a limit", 1, run(mutated(">= QUEUE_RESUME_HOLD_LIMIT", ">= Duration::MAX")))
expect("get_user_devices in another file", 1, run(GOOD, "fn f(c: &C) { c.encryption().get_user_devices(u); }\n"))
expect("get_user_ids in another file", 1, run(GOOD, "fn f(c: &C) { c.state_store().get_user_ids(r, m); }\n"))
expect("get_user_devices read elsewhere in e2ee_guard", 1, run(GOOD + "\nasync fn sneaky(c: &Client, u: &UserId) -> usize { c.encryption().get_user_devices(u).await.map(|d| d.devices().count()).unwrap_or(0) }\n"))
expect("get_user_ids unwrap_or_default elsewhere in e2ee_guard", 1, run(GOOD + "\nasync fn sneaky2(r: &Room) { r.client().state_store().get_user_ids(r.room_id(), M).await.unwrap_or_default(); }\n"))
expect("read_user_devices without a WARN", 1, run(mutated('tracing::warn!("recipient_devices_read: read=err");', "")))
expect("active_members without a WARN", 1, run(mutated('tracing::warn!("recipient_members_read: read=err, counted as no members");', "")))
expect("get_user_devices mentioned in a comment only passes", 0, run(GOOD, "// c.encryption().get_user_devices(u)\nfn f() {}\n"))
sys.exit(1 if fails else 0)
