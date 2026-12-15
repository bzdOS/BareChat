#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_DESKTOP_EXIT_GUARD_MODULE
# MODULE: desktop_exit_guard.py
# purpose: The guard of the desktop exit-lifecycle: after a relaunch that restores the session, closing
#   the window must end the process within N seconds. Red on the unfixed app (the process lives on after
#   its window is gone), green once the exit hook disposes the backends (lib/barechat/features/desktop_exit.dart).
# intent: The defect is the process surviving its window, so the check is the process list, not a frame:
#   one priming launch-and-close, then N relaunches (each restoring the session the previous one left) that
#   must each be gone within --exit-timeout. The launching/closing and the process query are the existing
#   tool/windows commands (guest_launch, and guest_close_loop's wait_gone), called as they are, not copied.
# input: --exe guest path of barechat.exe; --settle seconds the app runs before close (default 10);
#   --exit-timeout seconds to wait for the process to end (default 30); --rounds guarded relaunches
#   (default 2); --run-as or BC_GUEST_RUN_AS/BC_GUEST_DOMAIN.
# output: one line per round `EXIT-GUARD round=<k> exit_s=<s>`, then
#   `EXIT-GUARD OK relaunch_rounds=N max_exit_s=X` or `EXIT-GUARD FAIL round=<k>: <reason>`; exit 0/1.
# sideEffects: starts and closes the app in the guest (guest_launch), frame file in a host temp dir.
# usedBy: [operators, build runners]
# END_DESKTOP_EXIT_GUARD_MODULE
"""Close-after-relaunch exit guard for the desktop app (see the module contract)."""
import argparse
import ntpath
import os
import shutil
import sys
import tempfile
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "windows"))
import guest_agent as G  # noqa: E402
import guest_close_loop as loop  # noqa: E402

# Test seams: the unit test replaces these so it never touches the guest.
launch = None   # callable(argv: list[str]) -> (exit code: int, output: str)
gone = None     # callable(stem: str, timeout: int) -> None; raises G.GuestError on timeout
clock = time.monotonic


def _launch(argv):
    return loop.call(loop.guest_launch, argv)


def _gone(stem, timeout):
    loop.wait_gone(stem, timeout)


# START_DESKTOP_EXIT_GUARD_RUN
# CONTRACT: exe path -> priming launch+close, N guarded relaunches -> one verdict line
# purpose: measure each relaunch-close: window closed -> process gone, in seconds
# input: exe, settle, exit_timeout, rounds, run_as; launch/gone seams (default: the guest)
# output: (ok: bool, lines: list[str], max_exit_s: float)
# sideEffects: [the guest launches under the default seams]
# tags: [io]
# usedBy: [main]
def run(exe, settle=10, exit_timeout=30, rounds=2, run_as=""):
    stem = ntpath.basename(exe)
    if stem.lower().endswith(".exe"):
        stem = stem[:-4]
    frame_dir = tempfile.mkdtemp(prefix="bc-exit-guard-")
    run_launch = launch or _launch
    wait_gone = gone or _gone
    lines, max_s = [], 0.0
    try:
        try:
            wait_gone(stem, exit_timeout)
        except G.GuestError as exc:
            return False, [f"EXIT-GUARD FAIL before launch: {exc}"], max_s
        # Priming round: leave a session on disk, so every guarded round below is a
        # relaunch that restores it (the case the defect was seen in).
        for k in range(0, rounds + 1):
            argv = ["--exe", exe, "--frame", os.path.join(frame_dir, "f.png"),
                    "--wait", str(settle), "--close"]
            if run_as:
                argv += ["--run-as", run_as]
            code, out = run_launch(argv)
            if code != 0:
                last = out.strip().splitlines()[-1] if out.strip() else "?"
                return False, [f"EXIT-GUARD FAIL round={k}: launch {last}"], max_s
            t0 = clock()
            try:
                wait_gone(stem, exit_timeout)
            except G.GuestError as exc:
                return False, [f"EXIT-GUARD FAIL round={k}: {exc}"], max_s
            took = clock() - t0
            if k:
                max_s = max(max_s, took)
                lines.append(f"EXIT-GUARD round={k} exit_s={took:.1f}")
        return True, lines, max_s
    finally:
        shutil.rmtree(frame_dir, ignore_errors=True)
# END_DESKTOP_EXIT_GUARD_RUN


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--exe", required=True, help="guest path of barechat.exe")
    ap.add_argument("--settle", type=int, default=10)
    ap.add_argument("--exit-timeout", type=int, default=30)
    ap.add_argument("--rounds", type=int, default=2)
    ap.add_argument("--run-as", default=os.environ.get("BC_GUEST_RUN_AS", ""))
    args = ap.parse_args(argv)
    if args.rounds < 1:
        print("EXIT-GUARD FAIL --rounds must be at least 1")
        return 1
    ok, lines, max_s = run(args.exe, args.settle, args.exit_timeout, args.rounds,
                           args.run_as)
    for line in lines:
        print(line)
    if ok:
        print(f"EXIT-GUARD OK relaunch_rounds={args.rounds} max_exit_s={max_s:.1f}")
        return 0
    return 1


if __name__ == "__main__":
    sys.exit(main())
