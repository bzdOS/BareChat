# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_UIA_FAKE_MODULE
# MODULE: uia_fake.py
# purpose: A fake of side A's UIA tree for the scenario tests, no guest. It
#   renders its nodes in the line format of uia_reader.UIA_SCRIPT (so the
#   real parse_tree runs) behind Scenario.ps1, and as a fake of the guest's
#   input verb it moves the keyboard focus to the clicked Edit node and fills
#   the focused one with the typed text (a secret typed on stdin only sets the
#   password node's length, as the reader reports it).
# input: none
# output: none
# sideEffects: none
# usedBy: [test_stand_scenario.py, test_uia_reader.py, test_uia_lookups.py]
# END_UIA_FAKE_MODULE
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
sys.path.insert(0, os.path.join(HERE, "..", "scenario", "generated"))
import uia_reader as U  # noqa: E402


def line(n):
    """One node as the guest script prints it."""
    x0, y0, x1, y1 = n["box"]
    if n["secret"] is not None:
        val = f"#{n['secret']}"
    elif n["value"] is not None:
        val = f"={n['value']}"
    else:
        val = ""
    return (f"UIA1\t{n['id']}\t{n['type']}\t{x0}\t{y0}\t{x1 - x0}\t{y1 - y0}"
            f"\t{int(n['off'])}\t{n['name']}\t{1 if n['focus'] else 0}\t{val}")


class FakeUia:
    def __init__(self):
        self.nodes, self.reads, self.calls = [], 0, []
        self.on_read = None      # called with (self) before each read
        self.replace_next = False
        self.drop_typing = 0     # swallow this many typings (lost keys)
        self.drop_clicks = 0     # swallow this many clicks (no focus move)
        self.ctrl_a_noop = False  # Ctrl+A selects nothing (the RU-layout defect)
        self.layout = "0419 (ru-RU)"   # what the foreground-layout read answers
        self.ctrl_a_stacks = []  # per Ctrl+A: names of the calling functions

    def add(self, id="", name="", box=(0, 0, 10, 10), type="Text",
            focus=False, value=None, secret=None, off=False, msaa=False):
        # msaa=True: the node comes from the guest's MSAA walk (BcMsaa), i.e.
        # printed after the UIAM header line and, as under MSAA, id-less
        n = {"id": "" if msaa else id, "name": name, "box": tuple(box),
             "type": type, "focus": focus, "value": value, "secret": secret,
             "off": off, "msaa": msaa}
        self.nodes.append(n)
        return n

    def edit(self, id="", name="", box=(0, 0, 10, 10), value="", **kw):
        return self.add(id, name, box, "ControlType.Edit", value=value, **kw)

    def clear(self):
        self.nodes[:] = []

    def render(self):
        managed = [n for n in self.nodes if not n.get("msaa")]
        walked = [n for n in self.nodes if n.get("msaa")]
        out = "UIAW\t1\n" + "".join(line(n) + "\n" for n in managed)
        if walked or getattr(self, "msaa_header", False):
            out += f"UIAM\tviews=1 nodes={len(walked)}\n"
            out += "".join(line(n) + "\n" for n in walked)
        return out

    def ps1(self, script):
        if "GetKeyboardLayout" in script:   # the foreground keyboard layout read
            return 0, self.layout + "\n"
        if "BcWake" in script:       # the MSAA wake query: always answered
            self.wakes = getattr(self, "wakes", 0) + 1
            return 0, "UIAV\tvia=msaa-wake views=1 sent=2\n"
        self.reads += 1
        if self.on_read is not None:
            self.on_read(self)
        return 0, self.render()

    # the guest's input verb
    def gi(self, *args, stdin=None):
        self.calls.append((args, stdin))
        if args[0] == "click":
            pt = [a for a in args[1:] if a != "--right"]
            x, y = int(pt[0]), int(pt[1])
            if self.drop_clicks > 0:
                self.drop_clicks -= 1
                return "OK"
            hit = [n for n in self.nodes if "Edit" in n["type"]
                   and n["box"][0] <= x <= n["box"][2]
                   and n["box"][1] <= y <= n["box"][3]]
            for n in self.nodes:
                n["focus"] = False
            for n in hit:
                n["focus"] = True
        elif args[0] == "key" and args[1] == "Ctrl+A":
            import sys
            f, names = sys._getframe(1), []
            while f is not None:
                names.append(f.f_code.co_name)
                f = f.f_back
            self.ctrl_a_stacks.append(names)
            self.replace_next = not self.ctrl_a_noop
        elif args[0] == "key" and args[1] == "Backspace":
            for n in self.nodes:
                if n["focus"] and n["secret"] is None and n["value"]:
                    n["value"] = "" if self.replace_next else n["value"][:-1]
            self.replace_next = False
        elif args[0] == "type":
            if self.drop_typing > 0:
                self.drop_typing -= 1
                return "OK"
            text = stdin if args[1] == "--stdin" else args[1]
            for n in self.nodes:
                if not n["focus"]:
                    continue
                if n["secret"] is not None or n["id"] == U.login_ids()[
                        "password"]:
                    n["secret"] = len(text) + (
                        0 if self.replace_next else n["secret"] or 0)
                else:
                    n["value"] = text if self.replace_next else (
                        (n["value"] or "") + text)
            self.replace_next = False
        return "OK"

    def attach(self, sc):
        """Wire a Scenario (or any fake with ps1/gi) to this tree."""
        sc.ps1 = self.ps1
        sc.gi = self.gi
        return self


# CONTRACT: side B's accessibility tree as tool/linux/wl_semantics.py answers
#   it, for the scenario tests: nodes {name, role, rect (x, y, w, h) or None,
#   text, focused, desc}; run(cmd, env=..., **kw) is a subprocess.run stand-in
#   that parses the real command line the scenario builds (verb, --regex,
#   --pid, --role, --rects, needle), answers with wl_semantics's exit codes
#   (0 ok, 1 no match, 2 UNAVAILABLE, 3 no rectangle, 4 focused: no node) and
#   records every (cmd, env). `type_text` is what a typed string does: it goes
#   into the focused node's text.
class FakeAtspi:
    def __init__(self, available=True, pid="4242"):
        import re
        self._re = re
        self.nodes = []
        self.calls = []
        self.available = available
        self.pid = pid
        self.acted = []
        self.on_act = None     # fn(node) called after an act

    def add(self, name, role="text", rect=(0, 0, 100, 40), text="",
            focused=False, desc="", ident=""):
        node = {"name": name, "role": role, "rect": rect, "text": text,
                "focused": focused, "desc": desc, "id": ident}
        self.nodes.append(node)
        return node

    def drop(self, pred):
        self.nodes[:] = [n for n in self.nodes if not pred(n)]

    def _match(self, needle, regex, role, ident=None):
        out = []
        for n in self.nodes:
            if ident is not None:      # --id: the accessible id decides, never the name
                if n.get("id") == ident and (role is None or n["role"] == role):
                    out.append(n)
                continue
            hay = n["name"] + "\n" + n["desc"]
            if regex:
                ok = self._re.search(needle, hay, self._re.I) is not None
            else:
                ok = needle.lower() in hay.lower()
            if ok and (role is None or n["role"] == role):
                out.append(n)
        return out

    def run(self, cmd, env=None, **kw):
        import subprocess
        self.calls.append((list(cmd), dict(env or {})))
        args = list(cmd[2:])
        verb = args.pop(0)
        regex = "--regex" in args
        rects = "--rects" in args
        role = args[args.index("--role") + 1] if "--role" in args else None
        ident = args[args.index("--id") + 1] if "--id" in args else None
        rest, skip = [], False
        for i, a in enumerate(args):
            if skip:
                skip = False
            elif a in ("--pid", "--role", "--id"):
                skip = True
            elif not a.startswith("--"):
                rest.append(a)
        needle = rest[0] if rest else None

        def done(rc, out="", err=""):
            return subprocess.CompletedProcess(cmd, rc, out + "\n", err)
        if not self.available:
            return done(2, "UNAVAILABLE no accessibility bus")
        if verb == "text":
            return done(0, "\n".join(n["name"] for n in self.nodes
                                     if n["name"]))
        hits = self._match(needle, regex, role, ident)
        if verb == "has":
            return done(0 if hits else 1, "FOUND" if hits else "")
        if not hits:
            return done(4 if verb == "focused" else 1, "", "no match")
        node = hits[0]
        if verb == "act":
            self.acted.append(node["name"])
            if self.on_act:
                self.on_act(node)
            return done(0, "ACTED Tap")
        if verb == "field":
            return done(0, node["text"])
        if verb == "focused":
            return done(0 if node["focused"] else 1,
                        "FOCUSED" if node["focused"] else "NOT FOCUSED")
        if verb == "find":
            if rects:
                if node["rect"] is None:
                    return done(3, "NORECT %s" % needle)
                return done(0, " ".join(str(v) for v in node["rect"]))
            return done(0, node["name"])
        raise AssertionError("verb " + verb)

    def attach(self, monkeypatch, sc, S):
        """Run the scenario's real wl_semantics call lines against this tree
        and give it a pid and a display."""
        sc.pid_b = self.pid
        sc.disp = ":99"
        monkeypatch.setattr(S.subprocess, "run", self.run)
        return self
