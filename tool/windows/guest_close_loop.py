#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_GUEST_CLOSE_LOOP_MODULE
# MODULE: guest_close_loop.py
# purpose: Start the app N times in the guest's user session (explorer.exe's session), close it each time
#   with WM_CLOSE, then check the guest crash log for the whole run.
# intent: A crash on close is intermittent, so one launch proves nothing. The
#   launching and the crash query are guest_launch.py and guest_crashes.py,
#   called as they are; this command only loops, waits for each process to be
#   really gone before the next start, and joins the two verdicts into one line.
# input:
#   --exe: guest path of the exe; --count N (>= 1); --settle seconds the app
#   runs before it is closed (default 10); --run-as or BC_GUEST_RUN_AS
#   BC_GUEST_DOMAIN: env, required
# output:
#   last line `CLOSE-LOOP OK n=N crashes=0 exe=<path> ver=<file version>` or
#   `CLOSE-LOOP FAIL iteration=K: <reason>` / `CLOSE-LOOP FAIL crashes=C ...`;
#   exit 0/1; launch and crash lines of the submodules are printed before it
# sideEffects: whatever guest_launch does (starts and closes the app, scheduled
#   task bc-guest-launch, frame file in a host temp directory, removed at end)
# usedBy: [operators, build runners]
# END_GUEST_CLOSE_LOOP_MODULE
"""Start the app N times in the user session, close it with WM_CLOSE each time, then
check the crash log.

  guest_close_loop.py --exe C:\\...\\barechat.exe --count 10 [--settle 10]
                      [--run-as DOMAIN\\user]

Last line: `CLOSE-LOOP OK n=10 crashes=0 exe=... ver=...` or
`CLOSE-LOOP FAIL ...` (iteration number and reason); exit 0/1.
"""
import argparse
import contextlib
import io
import ntpath
import os
import re
import shutil
import sys
import tempfile
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import guest_agent as G  # noqa: E402
import guest_crashes  # noqa: E402
import guest_launch  # noqa: E402

EXIT_TIMEOUT = 60
EXIT_POLL = 2

CLOCK = r"""
$exe = @EXE@
Write-Output ('CLOCK=' + (Get-Date).ToString('yyyy-MM-dd HH:mm:ss'))
Write-Output ('VER=' + (Get-Item -LiteralPath $exe).VersionInfo.FileVersion)
"""

ALIVE = r"""
foreach ($p in @(Get-Process -Name @NAME@ -ErrorAction SilentlyContinue)) { Write-Output ('RUNNING pid=' + $p.Id) }
"""


# START_CLOSE_LOOP_CALL
# purpose: Run another guest_* command's main() in-process and capture its
#   verdict instead of letting it exit the interpreter.
# input:
#   mod: module with main(); argv: list of str for that command
# output:
#   return: (exit code: int, stdout text: str)
# sideEffects: [temporarily replaces sys.argv and sys.stdout]
# tags: [io]
# usedBy: [main]
def call(mod, argv):
    saved = sys.argv
    sys.argv = [mod.__name__ + ".py"] + argv
    buf = io.StringIO()
    code = 0
    try:
        with contextlib.redirect_stdout(buf):
            mod.main()
    except SystemExit as exc:
        code = exc.code if isinstance(exc.code, int) else 1
    finally:
        sys.argv = saved
    return code, buf.getvalue()
# END_CLOSE_LOOP_CALL


# START_CLOSE_LOOP_WAIT_GONE
# purpose: Wait until no process with the exe's name runs in the guest.
# input:
#   stem: str - process name without .exe; timeout: seconds
# output:
#   return: None when gone; raises GuestError naming the PIDs on timeout
# tags: [io]
# usedBy: [main]
def wait_gone(stem, timeout=EXIT_TIMEOUT):
    deadline = time.time() + timeout
    while True:
        rc, text = G.guest_ps(ALIVE.replace("@NAME@", G.ps_quote(stem)),
                              timeout=120)
        running = [l.strip() for l in text.splitlines()
                   if l.startswith("RUNNING")]
        if not running:
            return
        if time.time() >= deadline:
            raise G.GuestError(f"process still running {timeout}s after "
                               f"WM_CLOSE ({'; '.join(running)})")
        time.sleep(EXIT_POLL)
# END_CLOSE_LOOP_WAIT_GONE


# CONTRACT: argv -> N x (launch+close, wait gone) -> crash query -> one line
def main():
    # START_CLOSE_LOOP_ARGS
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--exe", required=True, help="guest path of barechat.exe")
    ap.add_argument("--count", type=int, required=True)
    ap.add_argument("--settle", type=int, default=10)
    ap.add_argument("--run-as", default=os.environ.get("BC_GUEST_RUN_AS", ""))
    args = ap.parse_args()
    if args.count < 1:
        print("CLOSE-LOOP FAIL --count must be at least 1")
        sys.exit(1)
    # END_CLOSE_LOOP_ARGS

    # START_CLOSE_LOOP_RUN
    base = ntpath.basename(args.exe)
    stem = base[:-4] if base.lower().endswith(".exe") else base
    frame_dir = tempfile.mkdtemp(prefix="bc-close-loop-")
    it = 0
    try:
        rc, text = G.guest_ps(CLOCK.replace("@EXE@", G.ps_quote(args.exe)),
                              timeout=120)
        m_clock = re.search(r"^CLOCK=(\d{4}-\d\d-\d\d \d\d:\d\d:\d\d)\s*$",
                            text, re.M)
        m_ver = re.search(r"^VER=(.*?)\s*$", text, re.M)
        if not m_clock or not m_ver:
            raise G.GuestError("cannot read guest clock or file version: "
                               + text.strip()[-200:])
        since, ver = m_clock.group(1), m_ver.group(1) or "unknown"
        for it in range(1, args.count + 1):
            wait_gone(stem)
            argv = ["--exe", args.exe, "--frame",
                    os.path.join(frame_dir, "f.png"), "--wait",
                    str(args.settle), "--close"]
            if args.run_as:
                argv += ["--run-as", args.run_as]
            code, out = call(guest_launch, argv)
            if code != 0:
                last = out.strip().splitlines()[-1] if out.strip() else "?"
                print(f"CLOSE-LOOP FAIL iteration={it}: {last}")
                sys.exit(1)
            wait_gone(stem)
        # END_CLOSE_LOOP_RUN
        # START_CLOSE_LOOP_VERDICT
        code, out = call(guest_crashes, ["--since", since, "--exe", base])
        if out.strip():
            print(out.strip())
        if code != 0:
            last = out.strip().splitlines()[-1] if out.strip() else "?"
            print(f"CLOSE-LOOP FAIL crashes after {args.count} iterations: "
                  f"{last}")
            sys.exit(1)
        print(f"CLOSE-LOOP OK n={args.count} crashes=0 exe={args.exe} "
              f"ver={ver}")
        sys.exit(0)
        # END_CLOSE_LOOP_VERDICT
    except G.GuestError as exc:
        print(f"CLOSE-LOOP FAIL iteration={it}: {exc}")
        sys.exit(1)
    finally:
        shutil.rmtree(frame_dir, ignore_errors=True)


if __name__ == "__main__":
    main()
