#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_AI_HEADER
# purpose: An X display that draws on the graphics card, for a measured run: a headless sway on the render node
#   and a rootful Xwayland on it.
# intent: Xvfb has no GPU, so the raster thread of a measured app draws on the processor and its frames say
#   nothing about a user's machine.
# context: Needs sway and Xwayland, and the caller in the group that may open the render node (BC_RENDER_NODE,
#   default /dev/dri/renderD128). No monitor, seat or DRM master is used. stand_session.sh starts `Xvfb`
#   itself: path_entry() holds a stand-in that lets it keep this display.
# PUBLIC_API: GpuScreen(display, work).start() / .stop(), path_entry()
# END_AI_HEADER
"""A GPU-drawn X display without a monitor."""
import os
import shutil
import subprocess
import tempfile
import time

HERE = os.path.dirname(os.path.abspath(__file__))
RENDER_NODE = "/dev/dri/renderD128"


def path_entry():
    """The directory to put first in PATH for stand_session.sh."""
    return os.path.join(HERE, "gpu_screen")


class GpuScreen:
    def __init__(self, display, work):
        self.display, self.work = display, work
        self.processes, self.runtime = [], None

    def _spawn(self, argv, env, log):
        with open(os.path.join(self.work, log), "ab") as out:
            self.processes.append(subprocess.Popen(argv, env=env, stdout=out, stderr=subprocess.STDOUT))

    def _wait(self, ready, what, secs=120):
        end = time.monotonic() + secs
        while not ready():
            if any(p.poll() is not None for p in self.processes) or time.monotonic() > end:
                self.stop()
                raise SystemExit("screen_gpu: %s did not come up, see %s" % (what, self.work))
            time.sleep(0.1)

    def start(self):
        node = os.environ.get("BC_RENDER_NODE", RENDER_NODE)
        if not os.access(node, os.R_OK | os.W_OK):
            raise SystemExit("screen_gpu: no access to %s (the render group)" % node)
        socket = "/tmp/.X11-unix/X%s" % self.display.lstrip(":")
        if os.path.exists(socket):
            raise SystemExit("screen_gpu: display %s is taken" % self.display)
        self.runtime = tempfile.mkdtemp(prefix="gpu-screen-", dir="/dev/shm")
        config = os.path.join(self.runtime, "sway.conf")
        with open(config, "w") as f:
            f.write("xwayland disable\noutput HEADLESS-1 resolution 1280x800\ndefault_border none\n")
        env = {k: v for k, v in os.environ.items() if k not in ("DISPLAY", "WAYLAND_DISPLAY")}
        env["XDG_RUNTIME_DIR"] = self.runtime
        self._spawn(["sway", "-c", config], dict(env, WLR_BACKENDS="headless", WLR_LIBINPUT_NO_DEVICES="1",
                                                 WLR_RENDER_DRM_DEVICE=node, WLR_RENDERER="gles2"), "sway.log")
        wayland = os.path.join(self.runtime, "wayland-1")
        self._wait(lambda: os.path.exists(wayland), "sway")
        self._spawn(["Xwayland", self.display, "-geometry", "1280x800", "-nolisten", "tcp"],
                    dict(env, WAYLAND_DISPLAY="wayland-1"), "xwayland.log")
        self._wait(lambda: os.path.exists(socket), "Xwayland")
        return self

    def stop(self):
        # Xwayland removes its socket and lock when asked to end; a headless sway may sit out a SIGTERM.
        for p in reversed(self.processes):
            if p.poll() is None:
                p.terminate()
                try:
                    p.wait(10)
                except subprocess.TimeoutExpired:
                    p.kill()
                    p.wait(30)
        self.processes = []
        if self.runtime:
            shutil.rmtree(self.runtime, ignore_errors=True)
            self.runtime = None
