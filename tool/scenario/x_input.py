#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_AI_HEADER
# purpose: Drive the running app with real pointer and key input on its X display, finding elements by their schema
#   ids through the inspect server's /widgets.
# intent: A measured app must do what it does for a user. Driving it through the semantics tree made it build one
#   in every frame, which a user without a screen reader never pays for.
# context: Linux release app built with BARECHAT_INSPECT=true; xdotool. Used by perf_soak.py.
# PUBLIC_API: XInput(app, display): reset(), nodes(), wait(identifier, secs), tap(identifier, index),
#   scroll(identifier, forward, times), type_into(identifier, text), login(hs, user, password)
# END_AI_HEADER
"""Real input for the app under measurement."""
import os
import subprocess
import time

from generated import ids_g, inspect_g

LOGIN = ids_g.SEMANTICS_IDS["login"]
WHEEL_STEP = 53  # logical pixels one wheel click moves a list by in the GTK embedder


class XInput:
    def __init__(self, app, display):
        self.app, self.env = app, dict(os.environ, DISPLAY=display)
        self.reset()

    def reset(self):
        """A started app has its own window: find it again."""
        self.origin, self.view = None, {}

    def _do(self, *args):
        subprocess.run(["xdotool"] + [str(a) for a in args], env=self.env, check=True, timeout=60)

    def nodes(self):
        self.view = self.app.request(inspect_g.INSPECT_WIDGETS)[1]
        return self.view.get("nodes", [])

    def wait(self, identifier, secs=180):
        """The nodes once `identifier` is among them, None after `secs`."""
        end = time.monotonic() + secs
        while True:
            nodes = self.nodes()
            if any(n["identifier"] == identifier for n in nodes):
                return nodes
            if time.monotonic() > end:
                return None
            time.sleep(1)

    def _move(self, x, y):
        """Pointer to the logical point of the app."""
        if self.origin is None:
            for _ in range(100):
                self._do("mousemove", 600, 400)
                self._do("mousemove", 601, 401)
                time.sleep(0.3)
                self.nodes()
                if self.view.get("pointer"):
                    break
            else:
                raise SystemExit("x_input: the app sees no pointer on %s" % self.env["DISPLAY"])
            px, py = self.view["pointer"]
            self.origin = (601 - px * self.view["dpr"], 401 - py * self.view["dpr"])
        dpr = self.view["dpr"]
        self._do("mousemove", round(x * dpr + self.origin[0]), round(y * dpr + self.origin[1]))

    def _centre(self, identifier, index):
        found = [n for n in self.nodes() if n["identifier"] == identifier]
        if index >= len(found):
            return None
        left, top, right, bottom = found[index]["rect"]
        return (left + right) / 2, (top + bottom) / 2

    def tap(self, identifier, index=0):
        point = self._centre(identifier, index)
        if point is None:
            return False
        self._move(*point)
        self._do("click", 1)
        return True

    def scroll(self, identifier, forward, times=1):
        """Wheel over the element, `times` pages of about four fifths of the window; `forward` goes towards
        later rows. False when nothing moved: the list is at that end."""
        moved = False
        for _ in range(times):
            point = self._centre(identifier, 0)
            if point is None:
                break
            before = [(n["identifier"], n["rect"], n["text"]) for n in self.view["nodes"]]
            self._move(*point)
            clicks = max(1, int(0.8 * self.view["height"] / WHEEL_STEP))
            self._do("click", "--repeat", clicks, "--delay", 30, 5 if forward else 4)
            time.sleep(0.4)
            moved = before != [(n["identifier"], n["rect"], n["text"]) for n in self.nodes()] or moved
        return moved

    def type_into(self, identifier, text):
        """Click the field and type; True once the field shows the text. A busy app takes its focus late, so the
        keys wait for the field to have it, and the answer is what the field holds, not what was sent."""
        if not self.tap(identifier):
            return False
        time.sleep(0.3)
        self._do("key", "ctrl+a")
        self._do("type", "--delay", 5, "--", text)
        end = time.monotonic() + 20
        while time.monotonic() < end:
            if any(n["identifier"] == identifier and text in n["text"] for n in self.nodes()):
                return True
            time.sleep(0.5)
        return False

    def login(self, hs, user, password):
        for key, text in (("homeserver", hs), ("username", user), ("password", password)):
            if not self.type_into(LOGIN[key], text):
                raise SystemExit("x_input: no %s field on the sign-in screen" % key)
        # The button may not take a click while the screen is still checking the server: click until it goes,
        # and say how many it took.
        for clicks in range(1, 13):
            time.sleep(0.5)
            if not self.tap(LOGIN["sign-in"]):
                if clicks == 1:
                    raise SystemExit("x_input: no sign-in button")
                break
            end = time.monotonic() + 10
            while time.monotonic() < end and any(n["identifier"] == LOGIN["sign-in"] for n in self.nodes()):
                time.sleep(0.5)
            if time.monotonic() < end:
                break
        else:
            raise SystemExit("x_input: the sign-in screen stays after %d clicks" % clicks)
        print("x_input: signed in, %d click(s)" % clicks, flush=True)
