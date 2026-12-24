#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_AI_HEADER
# purpose: Every function the built core library exports for a client handle answers a null one. Dart holds
#   null after it released the client, and reading through it ends the process.
# intent: The list comes from the library itself, so an export made by a macro or added without a spec entry
#   is called like any other; no source text is read.
# input: argv[1]: libbarechat_core.so. ffi_spec.yaml names the functions that take no handle.
# output: one line per export that ended its process; rc 1 when there is one.
# END_AI_HEADER
"""Call every exported barechat_* function with a null handle, each in a process of its own."""
import ctypes
import os
import pathlib
import signal
import subprocess
import sys

import yaml

SPEC = pathlib.Path(__file__).resolve().parents[1] / "ffi_spec.yaml"


def exports(library):
    out = subprocess.run(["nm", "-D", "--defined-only", library], capture_output=True, text=True, check=True)
    return sorted(line.split()[-1] for line in out.stdout.splitlines() if line.split()[-1].startswith("barechat_"))


def no_handle():
    spec = yaml.safe_load(SPEC.read_text())["functions"]
    return {f["name"] for f in spec if not any(p["name"] == "handle" for p in f.get("params") or [])}


# What follows the handle. A call may refuse an argument before it touches the handle, so each export is called
# with null strings (the refusal records its reason in the handle), with room ids, and with a room id, a user id
# and an event id in the order the room actions take them.
ARGUMENTS = (
    (None,) * 7,
    (b"!r:example.org",) * 7,
    (b"!r:example.org", b"@u:example.org", b"$e:example.org", b"op", b"op", b"op", b"op"),
)


def ended_by(function):
    """The signal that ended a process calling `function` with a null handle, None when every call returned."""
    for arguments in ARGUMENTS:
        child = os.fork()
        if child == 0:
            signal.alarm(20)
            function.restype = ctypes.c_void_p
            function(None, *[ctypes.c_char_p(a) for a in arguments])
            os._exit(0)
        status = os.waitpid(child, 0)[1]
        if os.WIFSIGNALED(status):
            return signal.Signals(os.WTERMSIG(status)).name
    return None


def main():
    library = os.path.abspath(sys.argv[1])
    loaded = ctypes.CDLL(library)
    called = [name for name in exports(library) if name not in no_handle()]
    bad = [(name, how) for name in called for how in [ended_by(getattr(loaded, name))] if how]
    for name, how in bad:
        print("ends the process on a null handle: %s (%s)" % (name, how))
    print("check_ffi_null_handle: %d called, %d offending" % (len(called), len(bad)))
    return 1 if bad or not called else 0


if __name__ == "__main__":
    sys.exit(main())
