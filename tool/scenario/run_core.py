# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_RUN_CORE_MODULE
# MODULE: run_core.py
# purpose: The run machinery the stand scenarios share (Android tool/android_scenario, Windows
#   tool/windows, Linux tool/linux): ONE step-table entry format (needs, dirty, ...), ONE
#   skip-on-failed-dependency rule, ONE reset hook between independent steps, ONE steps.tsv writer
#   (the columns of each platform are data in COLUMNS), ONE summary line. The platforms keep their
#   dependency tables as data and thin drivers that call this module. Also the one pacing budget
#   (steps.tsv wall-ms sum) and the one settle-tail rule of a screen wait that reached its goal.
# input: a list of (name, fn) steps, a plan name -> entry, the callbacks call/skip/reset/recover.
# output: Outcome (status per step, steps done, failures); tsv text; the SCENARIO line.
# sideEffects: write_table writes one file; the CLI prints.
# usedBy: tool/windows/stand_scenario.py, tool/android_scenario/scenario_lib.py,
#   tool/linux/test_wl_scenario.sh (the column check), tool/scenario/test_run_core.py
# CLI: python3 tool/scenario/run_core.py deps <windows|android>   -> step TAB needs TAB dirty rows
#      python3 tool/scenario/run_core.py columns <platform>       -> the steps.tsv header of a platform
#      python3 tool/scenario/run_core.py total <steps.tsv>        -> "total wall_ms=N" summed from the ms column (5th, Linux)
# END_RUN_CORE_MODULE
import os
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
# Steps that END with the scenario room on screen: the openers, and the steps that are not room steps
# but read the chat last. A passed room step ends there by contract (it works in the open room).
ENDS_IN_ROOM = ("chat_open", "open_encrypted_chat", "open_room", "restart_history", "agent_return",
                "recv_after_restore", "send_after_restore", "e2ee_reaction_withdraw")

# -- the step table -------------------------------------------------------------------------------
# A plan is {step name: entry}. An entry (all keys but needs and dirty are optional):
#   needs         steps that must have PASSED, else the step is a SKIP row "needs <root>" (the root is
#                 the first failed step of the chain) and is not called;
#   after_attempt steps that must have been RUN (passed or failed, not skipped); they need not pass;
#   always        runs whatever else failed or was skipped, also after a failed reset (a cleanup), but
#                 only after_attempt;
#   dirty         a failure of the step leaves the app in a state nobody knows, so reset runs before the
#                 next step;
#   room          the step expects the scenario room open: if any step since the last reset failed
#                 without a reset or was skipped, a reset comes first;
#   recover       a failed step runs recover(name); when that fails every LATER recover step is skipped.


# purpose: One entry of the step table. output: the dict the engine reads.
def entry(needs=(), dirty=True, **more):
    return {"needs": tuple(needs), "dirty": dirty, **more}


# purpose: The root named by "needs <root>", or "" when the step may run. A need that is not in the
#   schedule at all is no failure (scheduled None: no such filter, an unseen need is unmet).
def unmet(plan_entry, status, scheduled=None):
    for key in ("needs", "after_attempt"):
        for n in plan_entry.get(key, ()):
            st = status.get(n)
            if key == "needs" and st == "ok":
                continue
            if key == "after_attempt" and st in ("ok", "fail"):
                continue
            if scheduled is not None and n not in scheduled:
                continue
            return st[1] if isinstance(st, tuple) else n
    return ""


class Outcome:
    """status: name -> "ok" | "fail" | ("skip", root); done: steps that passed; fails: [(name, why)]."""

    def __init__(self):
        self.status, self.done, self.fails = {}, 0, []

    def tri(self):
        """The Android form: name -> True (passed), False (failed), None (skipped)."""
        return {n: (True if s == "ok" else None if isinstance(s, tuple) else False)
                for n, s in self.status.items()}


# purpose: Run the steps in order under the plan. A step whose needs did not pass is not called and is
#   skip(name, reason)ed; after a failed dirty step reset(after, passed) brings the app back (it is no
#   step row); a failed reset ends the run for every later step but the "always" ones when
#   reset_failure is "dead" (reason "reset failed after <step>: <why>"), and is ignored when "ignore".
# input: steps [(name, fn)]; plan {name: entry}; call(name, fn) -> (ok, why) runs one step and never
#   raises for a failed step; skip(name, reason); reset(after, passed) or None; recover(name) -> bool;
#   reset_needs: steps that must have passed before a reset is tried; skip_text: the "needs" reason;
#   ignore_unscheduled: a need that is not among the steps is no failure (Windows; Android counts it unmet).
# output: Outcome.
def run_steps(steps, plan, call, skip, reset=None, recover=None, reset_needs=(),
              reset_failure="dead", skip_text="needs {root}", ignore_unscheduled=True):
    out = Outcome()
    status = out.status
    dead = ""          # why the reset failed, once it did
    broken = None      # the recover step that failed: later recover steps are skipped
    last_bad = ""      # last step that failed or was skipped since a reset
    unsettled = False  # such a step exists: the screen is not known
    room_ready = False # a room-open step passed or a reset re-opened the room
    # env seam (push_build / manual): a room-requiring step is reset to the room first when a passed
    # step may have left it ("not in room" fail-fast via reset). Not after a step that ends there: a
    # reset is a relaunch of the app, ~22 s on Windows, and 24 of them per green run were 9 minutes.
    force_room_precheck = os.environ.get("SCENARIO_ROOM_PRECHECK", "") == "1"
    sched = {n for n, _ in steps} if ignore_unscheduled else None   # None: a need never scheduled counts as unmet

    def passed():
        return {n for n, st in status.items() if st == "ok"}

    def do_reset(after):
        nonlocal dead, unsettled, room_ready
        if reset is None or any(n not in passed() for n in reset_needs):
            return
        try:
            reset(after, passed())
        except Exception as exc:
            if reset_failure == "dead":
                dead = f"reset failed after {after}: " + " ".join(
                    (str(exc) or type(exc).__name__).split())[:120]
                return
        unsettled = False
        room_ready = True

    for name, fn in steps:
        ent = plan.get(name, {})
        always = ent.get("always", False)
        if ent.get("recover") and broken:
            root = status[broken][1] if isinstance(status.get(broken), tuple) else broken
            status[name] = ("skip", root)
            skip(name, f"chat not recoverable after {broken}")
            continue
        if always:
            root = unmet({"after_attempt": ent.get("after_attempt", ())}, status, sched)
            reason = skip_text.format(root=root) if root else ""
        else:
            root = unmet(ent, status, sched)
            reason = dead or (skip_text.format(root=root) if root else "")
        chat_ok = any(n in passed() for n in ("chat_open", "open_encrypted_chat", "open_room"))
        room_need = ent.get("room") and not dead and reset is not None
        # Precondition: a room-requiring step runs only after a known room-open state.
        # Unsettled screen: reset (existing contract). Forced precheck (env seam,
        # default on for Windows push_build): when chat_open already passed, reset before
        # the room step so a lost "in room" state becomes a fail-fast reset error
        # ("not in room" precondition) instead of driving the step on a wrong screen.
        force = force_room_precheck and chat_ok and not room_ready
        if not reason and room_need and (unsettled or force):
            do_reset(last_bad or name)
            reason = dead
            if reason and force and not unsettled:
                reason = f"not in room (precondition before {name}): " + reason
        if reason:
            status[name] = ("skip", root or name)
            skip(name, reason)
            if not always:
                last_bad, unsettled = name, True
                room_ready = False
            continue
        ok, why = call(name, fn)
        if ok:
            status[name] = "ok"
            out.done += 1
            if name in ENDS_IN_ROOM:
                room_ready = True
            elif not ent.get("room") and ent.get("dirty", False):
                # it drove the app somewhere else (settings, a restart): the room is not known
                room_ready = False
            continue
        status[name] = "fail"
        out.fails.append((name, why))
        last_bad, unsettled = name, True
        room_ready = False
        if ent.get("recover") and recover:
            try:
                if not recover(name):
                    broken = name
            except Exception:
                broken = name
        if ent.get("dirty", False) and not dead:
            do_reset(name)
    return out


# -- steps.tsv ------------------------------------------------------------------------------------
# The columns each platform's autobuild-parsed table has TODAY. HEADER: the file starts with this header
# line (Linux writes rows only). OPTIONAL_LAST: the last column may be left out (Android, no timing).
COLUMNS = {
    "windows": ("step", "result", "frame", "ms", "reason"),
    "android": ("step", "result", "method", "evidence", "reason", "ms", "execs"),
    "linux": ("step", "result", "frame", "reason"),
}
HEADER = {"windows": True, "android": True, "linux": False}
OPTIONAL_LAST = {"android"}
RESULTS = ("OK", "FAIL", "SKIP")


# purpose: One tsv cell: tabs and newlines become spaces, so a row stays one line of its columns.
def cell(value):
    return str(value).replace("\t", " ").replace("\n", " ")


# purpose: The text of a steps.tsv. rows: sequences in column order. comment: a first `# ...` line
#   (Android: mode and apk hash). with_last False leaves the OPTIONAL_LAST column out of header and rows.
#   drop: how many trailing columns to leave out (Android: 1 = no execs, 2 = no ms and no execs); it wins over with_last.
def table_text(platform, rows, comment="", with_last=True, drop=None):
    cols = COLUMNS[platform]
    if drop is None:
        drop = 0 if with_last else 1
    if drop:
        if platform not in OPTIONAL_LAST:
            raise ValueError(f"{platform}: the last column is not optional")
        cols = cols[:-drop]
    lines = [comment] if comment else []
    if HEADER[platform]:
        lines.append("\t".join(cols))
    for row in rows:
        if len(row) != len(cols):
            raise ValueError(f"{platform}: a row has {len(row)} cells, the table has {len(cols)} columns")
        lines.append("\t".join(cell(c) for c in row))
    return "\n".join(lines) + ("\n" if lines else "")


# purpose: Write the table; returns the path.
def write_table(path, platform, rows, comment="", with_last=True):
    with open(path, "w", encoding="utf-8") as fh:
        fh.write(table_text(platform, rows, comment, with_last))
    return path


# purpose: The rows of a table text as {column: value} dicts (a comment line and the header are skipped);
#   a row of another width than its columns raises.
def parse_table(platform, text):
    cols = COLUMNS[platform]
    out = []
    for ln in text.splitlines():
        if not ln or ln.startswith("#"):
            continue
        cells = ln.split("\t")
        if HEADER[platform] and cells[0] == "step" and cells[:2] == ["step", "result"]:
            cols = cols[:len(cells)]
            continue
        if len(cells) != len(cols):
            raise ValueError(f"{platform}: row {cells[:1]} has {len(cells)} cells, expected {len(cols)}")
        out.append(dict(zip(cols, cells)))
    return out


# -- per-step time and guest calls ----------------------------------------------------------------
# purpose: The wall time of each step (the `ms` column of the Windows and Android tables) and how many
#   guest commands it made, by kind (guest-exec calls: input, uia = UI Automation reads, other) plus the
#   agent round trips. begin() at the start of a step, add() for the calls a sub-process reported,
#   end() at its row: the wall ms of the step (0 when it was never begun, a skipped step) and the sums.
class StepMeter:
    def __init__(self, clock=None):
        self.clock = clock or (lambda: time.monotonic())   # looked up late: a test may patch time
        self.t0 = None
        self.execs, self.calls = {}, 0
        self.total_ms, self.total_execs, self.total_calls = 0, {}, 0
        self.last_execs, self.last_calls = {}, 0

    def begin(self):
        self.t0 = self.clock()
        self.execs, self.calls = {}, 0

    def add(self, execs=None, calls=0):
        for k, v in (execs or {}).items():
            self.execs[k] = self.execs.get(k, 0) + int(v)
        self.calls += int(calls)

    def end(self):
        ms = 0 if self.t0 is None else max(0, int(round((self.clock() - self.t0) * 1000)))
        self.t0 = None
        self.total_ms += ms
        for k, v in self.execs.items():
            self.total_execs[k] = self.total_execs.get(k, 0) + v
        self.total_calls += self.calls
        self.last_execs, self.last_calls = self.execs, self.calls
        self.execs, self.calls = {}, 0
        return ms

    # purpose: "execs input=2 uia=1 calls=40" of the step just ended, "" when it made no guest call
    def line(self, execs=None, calls=None):
        execs = self.last_execs if execs is None else execs
        calls = self.last_calls if calls is None else calls
        if not execs and not calls:
            return ""
        return "execs " + " ".join([f"{k}={v}" for k, v in sorted(execs.items())] + [f"calls={calls}"])

    def total_line(self):
        return (f"total wall_ms={self.total_ms} "
                + self.line(self.total_execs, self.total_calls)).rstrip()


# -- the summary line -----------------------------------------------------------------------------
# purpose: The one `SCENARIO:` line push_build reads (step=<name> names the first failed step, never
#   another token; table=<path> is added by the caller). Two forms, kept as the harnesses print them today:
#   ran None (Windows):  SCENARIO: OK steps=N [skipped=K]  /  SCENARIO: FAIL step=<name> <reason> [skipped=K]
#                        [other_failed=M]  (not "failed=": push_build.sh reads that token as the step name)
#   ran given (Android): SCENARIO: OK steps=done/ran <extra> [skipped=K]  /  SCENARIO: FAIL step=<first>
#                        steps=done/ran <extra> [skipped=K] failed=<names>
def summary_line(ok, done, failed="", reason="", skipped=0, other_failed=0, ran=None, extra="",
                 failed_names=()):
    if ran is None:
        tail = f" skipped={skipped}" if skipped else ""
        if other_failed and not ok:
            tail += f" other_failed={other_failed}"
        if ok:
            return f"SCENARIO: OK steps={done}" + tail
        line = f"SCENARIO: FAIL step={failed}"
        if reason:
            line += " " + " ".join(reason.split())[:160]
        return line + tail
    tail = extra + (f" skipped={skipped}" if skipped else "")
    if skipped and not ran:
        return f"SCENARIO: FAIL step=none-ran steps=0/0 {tail} failed=none-ran"
    if ran and done == ran:
        return f"SCENARIO: OK steps={done}/{ran} {tail}"
    names = list(failed_names)
    return "SCENARIO: FAIL step=%s steps=%d/%d %s failed=%s" % (
        names[0] if names else "none-ran", done, ran, tail, ",".join(names) or "none-ran")


# -- the dependency tables as data (CLI) ----------------------------------------------------------
def _android_plan():
    sys.path.insert(0, os.path.join(HERE, "..", "android_scenario"))
    import scenario  # noqa: E402
    st = type("Stub", (), {})()
    st.peer_env = {}
    for attr in dir(scenario.Runner):
        if attr.startswith("s_") or attr == "recover_media_chat":
            setattr(st, attr, lambda *a, **k: None)
    st.media_plan = lambda: []
    st.logcat_on_fail = lambda name, fn: fn
    return {x["name"]: entry(x.get("needs", ()), bool(x.get("dirty")),
                             **({"always": True, "after_attempt": (x["cleanup_for"],)} if x.get("cleanup_for") else {}))
            for x in scenario.Runner.plan(st)}


def _windows_plan():
    sys.path.insert(0, os.path.join(HERE, "..", "windows"))
    import stand_scenario  # noqa: E402
    return stand_scenario.PLAN


# purpose: The dependency table of a platform as rows (step, needs joined by comma, dirty 0/1, extra).
def deps_rows(platform):
    if platform == "linux":
        raise SystemExit("run_core: linux runs fail-fast (the first failed step ends the run), "
                         "it has no per-step dependency table")
    plan = {"windows": _windows_plan, "android": _android_plan}[platform]()
    return [(n, ",".join(e.get("needs", ())) or "-", "1" if e.get("dirty") else "0") for n, e in plan.items()]


# purpose: The StepMeter.total_line of a Linux steps.tsv whose rows may carry the wall ms as a 5th column
#   (step, result, frame, reason, ms). Rows of 4 columns (old runs) or with a non-numeric 5th cell count 0 ms.
# input: path of the steps.tsv. output: "total wall_ms=<sum>" (the shared format, no guest-call counts).
def table_total_line(path):
    return "total wall_ms=%d" % table_total_ms(path)


# purpose: Sum the per-step wall time from a steps.tsv. Understands both layouts the harnesses write:
#   a header with an `ms` column (Android/Windows: named column, rows may have extra columns after it),
#   and the legacy Linux layout where wall ms is the 5th column (step, result, frame, reason, ms).
#   Comment lines (`# ...`) and a header line are skipped; a missing or non-numeric ms counts as 0.
# input: path of the steps.tsv. output: total milliseconds (int).
def table_total_ms(path):
    meter = StepMeter()
    with open(path, encoding="utf-8", errors="replace") as f:
        header = None
        for raw in f:
            line = raw.rstrip("\n")
            if not line or line.startswith("#"):
                continue
            cols = line.split("\t")
            if header is None and cols and cols[0] == "step":
                header = cols
                continue
            if header is not None and "ms" in header:
                idx = header.index("ms")
                cell = cols[idx].strip() if idx < len(cols) else ""
                if cell.isdigit():
                    meter.total_ms += int(cell)
            elif len(cols) >= 5 and cols[4].strip().isdigit():
                meter.total_ms += int(cols[4])
    return meter.total_ms


# purpose: Pacing guard for the autobuild band: the sum of step wall_ms in a steps.tsv must stay under
#   budget_ms (default 2_100_000 ms = 2100 s, 87% of the 2400 s band). A run that exceeds the budget
#   leaves the tail of the band unexecuted (the driver is killed by signal at the band limit).
# input: path of the steps.tsv; budget_ms. output: (ok, total_ms, budget_ms).
def pacing_budget(path, budget_ms=2_100_000):
    total = table_total_ms(path)
    return (total < budget_ms, total, budget_ms)


PACING_BUDGET_MS = 2_100_000  # 87% of the 2400 s autobuild band: room before the hard kill


# -- the settle tail of a screen wait --------------------------------------------------------------
# START_SETTLE_TAIL
# purpose: Whether a screen wait that reached its goal keeps polling for a late dialog. The tail
#   exists only for a dialog that appears AFTER the goal (a push-unavailable dialog, a permission
#   prompt): once the goal screen was read twice with no dialog due, a further late dialog is not
#   what the verdict reads, so the wait stops instead of burning the rest of a fixed tail on every
#   cold start. A dialog seen at any poll keeps the tail to its end.
# input: clean_polls: reads after the goal with no dialog on screen; dialog_due: a dialog was seen
#   at any poll so far; now, tail_end: epoch seconds; clean_needed: clean reads that cut the tail.
# output: True while the caller should keep polling (now < tail_end and the tail was not cut),
#   False when the tail is over, cut, or was never set (tail_end None/0).
# sideEffects: none.
def settle_tail(clean_polls, dialog_due, now, tail_end, clean_needed=2):
    if not tail_end or now >= tail_end:
        return False
    if dialog_due:
        return True
    return clean_polls < clean_needed
# END_SETTLE_TAIL


def main(argv):
    if len(argv) == 3 and argv[1] == "total":
        print(table_total_line(argv[2]))
        return 0
    if len(argv) in (3, 4) and argv[1] == "pacing":
        budget = int(argv[3]) if len(argv) == 4 else PACING_BUDGET_MS
        ok, total, budget = pacing_budget(argv[2], budget)
        if ok:
            print("PACING: OK total_ms=%d budget_ms=%d headroom_ms=%d" % (total, budget, budget - total))
            return 0
        print("PACING: FAIL total_ms=%d budget_ms=%d over_ms=%d" % (total, budget, total - budget))
        return 1
    if len(argv) == 3 and argv[1] == "deps":
        for row in deps_rows(argv[2]):
            print("\t".join(row))
        return 0
    if len(argv) == 3 and argv[1] == "columns":
        print("\t".join(COLUMNS[argv[2]]))
        return 0
    print("usage: run_core.py deps <windows|android> | columns <platform> | total <steps.tsv> | pacing <steps.tsv> [budget_ms]", file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
