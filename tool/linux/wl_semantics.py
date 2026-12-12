#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Read the app's accessibility tree over AT-SPI (the Flutter Linux embedder exposes its
semantics tree through ATK) instead of recognising text on a screenshot.

  wl_semantics.py dump  [--pid N] [--rects]       one JSON line per showing node (x y w h are -1
                                                  unless --rects: see _walk)
  wl_semantics.py tree  [--pid N]                 the FULL tree as text, one line per node, showing or not,
                                                  never pruned: depth, role, states, x,y,w,h (screen
                                                  rectangle only with --rects, else -1), name,
                                                  description (tab separated). For the evidence of a miss.
  wl_semantics.py ancestry [--pid N] [--regex] NEEDLE   every node of the full tree (showing or not) whose
                                                  name/description matches, each with its ancestor chain, root first
                                                  (tree lines indented by depth); rc 0 when any, 1 none
  wl_semantics.py text  [--pid N]                 the names and descriptions, one per line
  wl_semantics.py has   [--pid N] [--regex] [--role R] NEEDLE...   rc 0 when every needle is in some node's
                                                  name or description (case-insensitive substring,
                                                  or a regular expression with --regex); the
                                                  matching node lines are printed
  wl_semantics.py find  [--pid N] [--rects] NEEDLE          print "x y w h" of the first matching node
  wl_semantics.py act   [--pid N] [--regex] [--role R] [--action NAME] NEEDLE   run one action of the first showing
                                                  node that matches (name/description) and has an
                                                  action; the action is "Tap" (or click/press/
                                                  activate) when the node has one, else "Focus",
                                                  else its first action. Prints "ACTED <action>".
                                                  rc 0 done, 1 no match / no action / refused, 2
                                                  UNAVAILABLE. --role R keeps only nodes whose
                                                  AT-SPI role name is R ("text", "push button").
                                                  --action NAME runs the action of that name
                                                  (case-insensitive, e.g. LongPress) and keeps only
                                                  nodes that have it: no Tap/Focus fallback
  wl_semantics.py selectall [--pid N] [--regex] [--role R] NEEDLE   select every ROW of the first showing node that
                                                  matches (name/description) and has an AT-SPI Table interface
                                                  (a GTK file chooser's file table in multi-select mode: no key,
                                                  no coordinate). Prints "SELECTED n" (selected rows afterwards).
                                                  rc 0 done, 1 no such node / no Table / nothing selected,
                                                  2 UNAVAILABLE.
  wl_semantics.py focused [--pid N] [--regex] [--role R] NEEDLE   rc 0 when the first matching node
                                                  has the AT-SPI state FOCUSED (prints "FOCUSED"), 1
                                                  when it has not (prints "NOT FOCUSED"), 4 when no
                                                  node matches (the MISS line on stderr), 2 UNAVAILABLE
  wl_semantics.py field [--pid N] [--regex] [--role R] NEEDLE   print the text content (Atspi Text)
                                                  of the first matching node that has a Text
                                                  interface; rc 1 when there is none
  wl_semantics.py settext [--pid N] [--regex] [--role R] NEEDLE --text TEXT   set the text of the first matching node
                                                  that has an AT-SPI EditableText interface (set_text_contents: no
                                                  key is typed, so no leading character is lost to an
                                                  autocompletion) and read it back through the Text interface.
                                                  Prints "SET <read back>" rc 0 when it equals TEXT, rc 3 and
                                                  "MISMATCH <read back>" when it differs, rc 1 (reason on stderr)
                                                  when no node matches or none has EditableText, 2 UNAVAILABLE.

Every command takes --app-name REGEX: instead of the one application of --pid (or named "barechat"),
read EVERY application of the accessibility registry whose name matches the regular expression
(case-insensitive search; their nodes are merged). --pid then only picks the SESSION BUS (the app's
own private bus, read from /proc/PID/environ), it no longer picks the application. This is how a
window of another process on the same bus is read, e.g. the xdg-desktop-portal file chooser that the
app opens: it is D-Bus-activated on the app's session bus and registers on that bus's AT-SPI
registry. "^(?!barechat$)" means "every application except the app itself".

Exit 0 ok, 1 no match, 3 (find) matched but no screen rectangle exists for the node (x y w h
are -1), 2 with one line "UNAVAILABLE <reason>" when there is no accessibility bus or no app (the
caller falls back to something else). The app is found by its process id when
--pid is given (its session bus is taken from the process's environment), else by the name
"barechat". The matching is in plain functions that take node lists, testable without a bus.
"""
import json
import os
import re
import sys
import time


class Unavailable(Exception):
    pass


def node_text(node):
    """The searchable text of a node: its name and its description."""
    return "%s\n%s" % (node.get("name") or "", node.get("description") or "")


def _hit(node, needle, regex):
    text = node_text(node)
    if regex:
        return re.search(needle, text, re.IGNORECASE) is not None
    return needle.lower() in text.lower()


def _id_ok(node, ident):
    """Whether node's accessible id is ident: the whole id, or the last "/"-separated segment of it."""
    nid = node.get("id") or ""
    return nid == ident or nid.rsplit("/", 1)[-1] == ident


def _sel(node, needle, regex, ident):
    """The node matches by accessible id when ident is given, else by needle in name/description."""
    return _id_ok(node, ident) if ident is not None else _hit(node, needle, regex)


def _acc_id(acc):
    """The accessible id (Flutter Semantics identifier) of acc, "" when the object has no
    get_accessible_id (AT-SPI before 2.34), it raises or answers None."""
    fn = getattr(acc, "get_accessible_id", None)
    if fn is None:
        return ""
    try:
        return str(fn() or "")
    except Exception:
        return ""


def match_all(nodes, needles, regex=False):
    """(ok, hits): ok when every needle is found in some node; hits are the nodes that matched
    any needle (each once, in tree order)."""
    hits = []
    ok = True
    for needle in needles:
        found = [n for n in nodes if _hit(n, needle, regex)]
        if not found:
            ok = False
        for n in found:
            if n not in hits:
                hits.append(n)
    return ok, hits


def find_first(nodes, needle, regex=False):
    """'x y w h' of the first node that matches, or None."""
    for n in nodes:
        if _hit(n, needle, regex):
            return "%d %d %d %d" % (n["x"], n["y"], n["w"], n["h"])
    return None


TAP_NAMES = ("tap", "click", "press", "activate")


def pick_action(actions, want=None):
    """Index of the action to run, or None. A Flutter node lists its SemanticsActions by name
    (Tap, Focus, LongPress, ...): a tap-like name wins, then Focus (the only one a text field
    needs besides Tap), then the first one. want (an action name, case-insensitive) asks for that
    action ONLY: its index, or None when the node lacks it."""
    if not actions:
        return None
    low = [str(a).lower() for a in actions]
    if want:
        return low.index(want.lower()) if want.lower() in low else None
    for want in TAP_NAMES + ("focus",):
        if want in low:
            return low.index(want)
    return 0


# AT-SPI role names that mean the same role: at-spi2-core 2.52 names ATSPI_ROLE_BUTTON "button", older ones
# "push button" (05.12 Linux run: the GTK chooser's Open was role 'button' and an act asked for 'push button' missed).
ROLE_ALIASES = {"push button": "button"}


def _role_norm(role):
    r = (role or "").lower()
    return ROLE_ALIASES.get(r, r)


def _role_ok(node, role):
    return not role or _role_norm(node.get("role")) == _role_norm(role)


def select_actionable(nodes, needle, regex=False, role=None, action=None, ident=None):
    """(node, index) of the first matching node that has an action (see pick_action), or None.
    A matching node without actions (a label, a merged child) is skipped, not an answer: the
    button that holds the same text may follow it."""
    for n in nodes:
        if _role_ok(n, role) and _sel(n, needle, regex, ident):
            i = pick_action(n.get("actions"), action)
            if i is not None:
                return n, i
    return None


def miss_reason(nodes, needle, regex=False, role=None, action=None, ident=None):
    """One line for a miss of act: why no node was acted on. It lists what the needle matches when the
    role and the actions are ignored (role and action names of each, at most 3), so a wrong role or a node
    without a Tap shows at once; none listed means the name/description never matched in this tree."""
    if ident is not None:
        seen = [n for n in nodes if _id_ok(n, ident)]
        if not seen:
            return "MISS no node of %d has accessible id %r" % (len(nodes), ident)
        needle = "id=" + ident
    else:
        seen = [n for n in nodes if _hit(n, needle, regex)]
    if not seen and ident is None:
        return "MISS no node of %d matches /%s/ in name or description" % (len(nodes), needle)
    parts = ["role=%r actions=%s" % (n.get("role"), n.get("actions")) for n in seen[:3]]
    return "MISS %d node(s) match /%s/ but none with role %r and %s: %s" % (
        len(seen), needle, role or "any", "the action %r" % action if action else "an action", "; ".join(parts))


def select_node(nodes, needle, regex=False, role=None, ident=None):
    """The first node that matches needle (and role), or None."""
    for n in nodes:
        if _role_ok(n, role) and _sel(n, needle, regex, ident):
            return n
    return None


def select_field(nodes, needle, regex=False, role=None, ident=None):
    """The first matching node that has a Text interface (its "text" is not None), or None."""
    for n in nodes:
        if _role_ok(n, role) and _sel(n, needle, regex, ident) and n.get("text") is not None:
            return n
    return None


def node_line(node):
    # the accessible id is part of the JSON when there is one ("id": "chatlist.search-field"); an empty one
    # is left out so a dump without ids stays as it was
    if not node.get("id"):
        node = {k: v for k, v in node.items() if k != "id"}
    return json.dumps(node, ensure_ascii=False, sort_keys=True)


def session_bus_of_pid(pid):
    """DBUS_SESSION_BUS_ADDRESS of a running process (its own private session), or None."""
    try:
        with open("/proc/%s/environ" % pid, "rb") as f:
            for item in f.read().split(b"\0"):
                if item.startswith(b"DBUS_SESSION_BUS_ADDRESS="):
                    return item.split(b"=", 1)[1].decode()
    except OSError:
        pass
    return None


def pick_apps(names, pid_of, pid=None, app_name=None):
    """Indexes of the applications to read. names: the application names in registry order; pid_of(i):
    the process id of application i. app_name (regex, case-insensitive search) selects every
    application whose name matches; otherwise the first with process id pid, else the first named
    "barechat". Plain function over lists: testable without a bus."""
    found = []
    for i, name in enumerate(names):
        if app_name:
            if re.search(app_name, name or "", re.IGNORECASE):
                found.append(i)
        elif pid:
            if pid_of(i) == int(pid):
                return [i]
        elif (name or "").lower() == "barechat":
            return [i]
    return found


def pid_alive(pid):
    """Whether process pid exists (/proc), None when pid is not a number."""
    try:
        return os.path.isdir("/proc/%d" % int(pid))
    except (TypeError, ValueError):
        return None


def proc_state(pid):
    """(State letter, Threads) of /proc/<pid>/status, "unreadable" for what cannot be read."""
    state = threads = "unreadable"
    try:
        with open("/proc/%d/status" % int(pid)) as f:
            for line in f:
                if line.startswith("State:"):
                    state = (line.split(":", 1)[1].split() or ["unreadable"])[0]
                elif line.startswith("Threads:"):
                    threads = line.split(":", 1)[1].strip() or "unreadable"
    except (OSError, TypeError, ValueError):
        pass
    return state, threads


def registry_snapshot(apps, reads, pid=None, cap=12):
    """What the registry listed when the wait ended: apps = [(name, pid or None)], reads = how many times the
    registry was read. Text suffix for missing_reason (names and pids only)."""
    shown = ", ".join("%s(%s)" % (n or "?", "?" if p is None or p < 0 else p) for n, p in apps[:cap])
    more = " +%d more" % (len(apps) - cap) if len(apps) > cap else ""
    out = "; registry listed %d apps%s%s" % (len(apps), ": " if apps else "", shown + more)
    if pid:
        state, threads = proc_state(pid)
        out += "; pid state=%s threads=%s" % (state, threads)
    return out + "; reads=%d" % reads


def missing_reason(pid, app_name, waited, snapshot=None):
    """Why no application was found: names what was looked for and, for a pid, whether that process still runs
    (a dead process is an app crash, a live one an app the registry does not list). snapshot: the
    registry_snapshot suffix of what the registry did list, appended when the app is not a dead process."""
    snap = snapshot or ""
    if app_name:
        return "no accessibility application named /%s/ (waited %.1f s)%s" % (app_name, waited, snap)
    if pid:
        alive = pid_alive(pid)
        if alive is False:
            return "no accessibility application pid %s: the process is not running (the app exited or crashed)" % pid
        return "no accessibility application pid %s: the process runs but the registry does not list it (waited %.1f s)%s" % (pid, waited, snap)
    return "no accessibility application barechat (waited %.1f s)%s" % (waited, snap)


def collect(pid=None, atspi=None, rects=False, match=None, app_name=None, wait=None, sleep=None, clock=None, full=False):
    """Every showing node of the app as dicts. Raises Unavailable. rects=False skips the screen
    rectangles (x y w h stay -1): see _walk for why they are optional. app_name: read every application
    whose name matches (see the module doc); pid then only selects the session bus."""
    try:
        if atspi is None:
            if pid:
                addr = session_bus_of_pid(pid)
                if addr:
                    os.environ["DBUS_SESSION_BUS_ADDRESS"] = addr
            import gi
            gi.require_version("Atspi", "2.0")
            from gi.repository import Atspi as atspi
        atspi.init()
        try:
            atspi.set_timeout(3000, 3000)  # the app answers slowly while it starts; 15 s is the default
        except Exception:
            pass
        desktop = atspi.get_desktop(0)
        count = desktop.get_child_count()
    except Exception as e:  # no bus, no gi, no registry
        raise Unavailable("no accessibility bus: %s" % e)
    sleep = sleep or time.sleep
    clock = clock or time.monotonic
    if wait is None:
        try:
            wait = float(os.environ.get("WL_SEMANTICS_REGISTRY_WAIT", "2"))
        except ValueError:
            wait = 2.0
    t0 = clock()
    reads = 0
    while True:
        reads += 1
        cands, names = [], []
        for i in range(count):
            try:
                cand = desktop.get_child_at_index(i)
            except Exception:
                cand = None
            cands.append(cand)
            try:
                names.append(cand.get_name() or "" if cand is not None else "")
            except Exception:
                names.append("")

        def pid_of(i, cands=cands):
            try:
                return cands[i].get_process_id()
            except Exception:
                return -1

        apps = [cands[i] for i in pick_apps(names, pid_of, pid, app_name) if cands[i] is not None]
        if apps:
            break
        # the registry lists an application a moment after it started or re-registered: look again, bounded
        if pid and pid_alive(pid) is False:
            break  # a dead process does not come back
        if clock() - t0 >= wait:
            break
        sleep(0.5)
        try:
            desktop = atspi.get_desktop(0)
            count = desktop.get_child_count()
        except Exception as e:
            raise Unavailable("no accessibility bus: %s" % e)
    if not apps:
        listed = [(names[i], pid_of(i)) for i in range(len(names))]
        raise Unavailable(missing_reason(pid, app_name, clock() - t0, registry_snapshot(listed, reads, pid)))
    # Pruning is opt-in (WL_SEMANTICS_PRUNE=1): with it on by default every Linux run from 05.12 10:47Z
    # missed the login form at start_a (3 of 3, the run before it passed), so a hidden branch that still
    # held the content was cut while a named node above it kept the "read again" check from firing.
    prune = os.environ.get("WL_SEMANTICS_PRUNE", "0") == "1" and not full
    nodes, pruned = _read_apps(atspi, apps, rects, match, prune, full)
    # A pruned read that kept nothing named below the application cut away a branch that held the
    # app's content (a container above the semantics tree that reports neither SHOWING nor VISIBLE):
    # read once more without pruning, so pruning can only make a read cheaper, never emptier.
    if prune and pruned and not any(n["name"] for n in nodes[1:]):
        nodes, _ = _read_apps(atspi, apps, rects, match, False, full)
    if not nodes:
        raise Unavailable("the application's tree is empty")
    return nodes


def _read_apps(atspi, apps, rects, match, prune, full=False):
    """-> (nodes, number of pruned branches) of one walk over every application object."""
    nodes = []
    st = {"rects": rects, "match": match, "pruned": 0, "prune": prune, "full": full}
    try:
        for app in apps:
            _walk(atspi, app, nodes, 0, st)
    except Exception as e:
        raise Unavailable("tree read failed: %s" % e)
    return nodes, st["pruned"]


def _live_fields(atspi, acc, node):
    """For a node the caller asked about (act / field): its action names, its text content (None
    without a Text interface) and the live accessible, which is not part of any printed line.
    Done only for the matching nodes: every call is a D-Bus round trip."""
    node["actions"] = []
    node["text"] = None
    node["_acc"] = acc
    try:
        node["selectable"] = acc.get_table_iface() is not None
    except Exception:
        node["selectable"] = False
    try:
        ai = acc.get_action_iface()
        if ai is not None:
            node["actions"] = [atspi.Action.get_action_name(ai, i) for i in range(atspi.Action.get_n_actions(ai))]
    except Exception:
        pass
    try:
        ti = acc.get_text_iface()
        if ti is not None:
            node["text"] = atspi.Text.get_text(ti, 0, atspi.Text.get_character_count(ti))
    except Exception:
        pass
    try:
        node["editable"] = acc.get_editable_text_iface() is not None
    except Exception:
        node["editable"] = False


def do_live_settext(node, text):
    """Set the text of a node taken from collect(match=...) through the AT-SPI EditableText interface and
    return what the Text interface reads back afterwards (None when the node has no EditableText)."""
    import gi
    gi.require_version("Atspi", "2.0")
    from gi.repository import Atspi
    acc = node["_acc"]
    ei = acc.get_editable_text_iface()
    if ei is None:
        return None
    if not Atspi.EditableText.set_text_contents(ei, text):
        raise RuntimeError("set_text_contents refused the text")
    ti = acc.get_text_iface()
    if ti is None:
        raise RuntimeError("no Text interface to read the text back")
    return Atspi.Text.get_text(ti, 0, Atspi.Text.get_character_count(ti))


def do_live_action(node, index):
    """Run action number index of a node taken from collect(match=...). True if the app took it."""
    import gi
    gi.require_version("Atspi", "2.0")
    from gi.repository import Atspi
    return bool(Atspi.Action.do_action(node["_acc"].get_action_iface(), index))


def do_live_selectall(node):
    """Select every row of a table node taken from collect(match=...) through the AT-SPI Table interface
    (add_row_selection per row; Selection.select_all is refused by a GTK tree view, measured on the portal
    file chooser). Returns the number of selected ROWS afterwards, or None when the node has no Table
    interface or no row ended up selected."""
    import gi
    gi.require_version("Atspi", "2.0")
    from gi.repository import Atspi
    ti = node["_acc"].get_table_iface()
    if ti is None:
        return None
    for r in range(Atspi.Table.get_n_rows(ti)):
        Atspi.Table.add_row_selection(ti, r)  # False for a row that is already selected
    n = len(Atspi.Table.get_selected_rows(ti))
    return n or None


def _full_node(atspi, acc, out, depth, st):
    """The `tree` read: every node, showing or not, with its depth, its AT-SPI states and its screen
    rectangle. Failed asks leave the field empty / -1 and never drop the node."""
    x = y = w = h = -1
    try:
        comp = acc.get_component_iface() if st["rects"] else None
        if comp is not None:
            r = comp.get_extents(atspi.CoordType.SCREEN)
            x, y, w, h = r.x, r.y, r.width, r.height
    except Exception:
        st["rects"] = False
    states = []
    try:
        for stt in acc.get_state_set().get_states():
            states.append(getattr(stt, "value_nick", None) or str(stt))
    except Exception:
        pass
    node = {"depth": depth, "role": "", "name": "", "description": "", "x": x, "y": y, "w": w, "h": h, "states": states,
            "id": _acc_id(acc)}
    for key, fn in (("role", "get_role_name"), ("name", "get_name"), ("description", "get_description")):
        try:
            node[key] = getattr(acc, fn)() or ""
        except Exception:
            pass
    out.append(node)


def tree_line(n):
    """One tab-separated line: depth, role, states, x,y,w,h, name, description (tabs and newlines in
    names become a space and a literal backslash-n, so a node is always one line)."""
    def flat(v):
        return str(v).replace("\t", " ").replace("\n", "\\n")
    cols = [str(n["depth"]), flat(n["role"]), ",".join(n["states"]) or "-",
            "%d,%d,%d,%d" % (n["x"], n["y"], n["w"], n["h"]), flat(n["name"]), flat(n["description"])]
    if n.get("id"):
        cols.append("id=" + flat(n["id"]))
    return "\t".join(cols)


def _walk(atspi, acc, out, depth, st):
    # Screen rectangles are OFF unless asked for (--rects). Measured live on the Flutter Linux
    # embedder: only the GTK widgets above the semantics tree (window, first panel) answer
    # get_extents; the semantics nodes mostly have no Component interface or never answer
    # (dbind timeout), and after a get_extents on the first semantics filler the subtree under it
    # stopped answering name/child calls for the later readers too. Names and descriptions are
    # what the scenario needs, so the default never touches extents. With --rects the walk stops
    # asking after the first failed call.
    if depth > 200:
        return
    visible = False
    known = True
    try:
        ss = acc.get_state_set()
        showing = ss.contains(atspi.StateType.SHOWING)
        vis_t = getattr(atspi.StateType, "VISIBLE", None)
        visible = showing or (vis_t is not None and ss.contains(vis_t))
    except Exception:
        # an unanswered state ask says nothing about the subtree: walk it, never prune on it
        showing = False
        known = False
    # the application object itself (depth 0) carries no SHOWING/VISIBLE state in AT-SPI: never prune it
    if (depth > 0 and known and st.get("prune", True) and not showing and not visible
            and st.get("pruned") is not None):
        # a node that is neither SHOWING nor VISIBLE has no showing descendant: its subtree is not asked for
        # (every node is D-Bus round trips; a chat list of hundreds of offscreen bubbles made the read grow)
        st["pruned"] += 1
        return
    pushed = False
    if st.get("full"):
        _full_node(atspi, acc, out, depth, st)
        # the ancestor chain of every node (root first), for `ancestry`: a node is its own list's last link
        stack = st.setdefault("stack", [])
        out[-1]["parents"] = list(stack)
        stack.append(out[-1])
        pushed = True
    elif showing:
        x = y = w = h = -1
        try:
            comp = acc.get_component_iface() if st["rects"] else None
            if comp is not None:
                r = comp.get_extents(atspi.CoordType.SCREEN)
                x, y, w, h = r.x, r.y, r.width, r.height
        except Exception:
            st["rects"] = False
        try:
            node = {"role": acc.get_role_name(), "name": acc.get_name() or "",
                    "description": acc.get_description() or "", "x": x, "y": y, "w": w, "h": h,
                    "id": _acc_id(acc)}
            try:
                node["focused"] = bool(acc.get_state_set().contains(atspi.StateType.FOCUSED))
            except Exception:
                node["focused"] = False
            if st.get("match") is not None and st["match"](node):
                _live_fields(atspi, acc, node)
            out.append(node)
        except Exception:
            pass  # a vanished node: the others are still good
    try:
        n = acc.get_child_count()
    except Exception:
        n = None  # the node went away while the app rebuilt its tree: skip its subtree
    for i in range(n or 0):
        try:
            child = acc.get_child_at_index(i)
        except Exception:
            continue
        if child is not None:
            _walk(atspi, child, out, depth + 1, st)
    if pushed:
        st["stack"].pop()


def ids_line(nodes):
    """How many nodes carry an accessible id: "ids: with_id=N of M". Printed on stderr by tree and dump only,
    because the scenario reads act/field/has/text with stderr merged into the answer (a composer's text would
    take the line in)."""
    return "ids: with_id=%d of %d" % (sum(1 for n in nodes if n.get("id")), len(nodes))


def main(argv, reader=collect, out=sys.stdout, performer=None, selector=None, setter=None):
    args = list(argv)
    if not args or args[0] not in ("dump", "tree", "text", "has", "find", "act", "field", "focused", "selectall", "settext", "ancestry"):
        print("usage: wl_semantics.py dump|tree|has|find|act|field|focused|selectall|settext [--pid N] [--regex] [--role R] [--action A] ...", file=sys.stderr)
        return 64
    performer = performer or do_live_action
    selector = selector or do_live_selectall
    setter = setter or do_live_settext
    new_text = None
    cmd, rest = args[0], args[1:]
    pid, regex, rects, words, role, app_name, action, ident = None, False, False, [], None, None, None, None
    i = 0
    while i < len(rest):
        if rest[i] == "--pid" and i + 1 < len(rest):
            pid = rest[i + 1]
            i += 2
        elif rest[i] == "--app-name" and i + 1 < len(rest):
            app_name = rest[i + 1]
            i += 2
        elif rest[i] == "--role" and i + 1 < len(rest):
            role = rest[i + 1]
            i += 2
        elif rest[i] == "--action" and i + 1 < len(rest):
            action = rest[i + 1]
            i += 2
        elif rest[i] == "--id" and i + 1 < len(rest):
            ident = rest[i + 1]
            i += 2
        elif rest[i] == "--text" and i + 1 < len(rest):
            new_text = rest[i + 1]
            i += 2
        elif rest[i] == "--rects":
            rects = True
            i += 1
        elif rest[i] == "--regex":
            regex = True
            i += 1
        else:
            words.append(rest[i])
            i += 1
    if cmd in ("act", "field", "focused", "selectall", "settext", "ancestry") and not words and ident is None:
        print("usage: wl_semantics.py %s [--role R] needle" % cmd, file=sys.stderr)
        return 64
    if cmd == "settext" and new_text is None:
        print("usage: wl_semantics.py settext [--role R] needle --text TEXT", file=sys.stderr)
        return 64
    nd = words[0] if words else ""
    kw = {"app_name": app_name} if app_name else {}
    try:
        if cmd in ("act", "field", "selectall", "settext"):
            nodes = reader(pid, rects=rects, match=lambda n: _role_ok(n, role) and _sel(n, nd, regex, ident), **kw)
        elif cmd in ("tree", "ancestry"):
            # no screen rectangles unless --rects: get_extents on a Flutter semantics node blocks the app's GTK main
            # thread inside atk-bridge (atspi_plug_component_get_extents waits on a D-Bus reply), so an evidence dump
            # froze the app and the next step read "tree did not answer" (live run 06.12, gdb stack in the stall dump)
            nodes = reader(pid, rects=rects, full=True, **kw)
        else:
            nodes = reader(pid, rects=rects, **kw)
    except Unavailable as e:
        print("UNAVAILABLE %s" % e, file=out)
        return 2
    if cmd == "act":
        sel = select_actionable(nodes, nd, regex, role, action, ident)
        if sel is None:
            print(miss_reason(nodes, nd, regex, role, action, ident), file=sys.stderr)
            return 1
        node, idx = sel
        try:
            done = performer(node, idx)
        except Exception as e:  # the app went away between the read and the action
            print("UNAVAILABLE action failed: %s" % e, file=out)
            return 2
        if not done:
            return 1
        print("ACTED %s" % node["actions"][idx], file=out)
        return 0
    if cmd == "selectall":
        cands = [n for n in nodes if _role_ok(n, role) and _sel(n, nd, regex, ident) and n.get("selectable")]
        if not cands:
            print(miss_reason(nodes, nd, regex, role, None, ident) + " (no node with a Table interface)", file=sys.stderr)
            return 1
        try:
            n_sel = selector(cands[0])
        except Exception as e:
            print("UNAVAILABLE selection failed: %s" % e, file=out)
            return 2
        if n_sel is None:
            print("no row of the node ended up selected", file=sys.stderr)
            return 1
        print("SELECTED %d" % n_sel, file=out)
        return 0
    if cmd == "settext":
        cands = [n for n in nodes if _role_ok(n, role) and _sel(n, nd, regex, ident) and n.get("editable")]
        if not cands:
            print(miss_reason(nodes, nd, regex, role, None, ident) + " (no node with an EditableText interface)", file=sys.stderr)
            return 1
        try:
            got = setter(cands[0], new_text)
        except Exception as e:
            print("UNAVAILABLE settext failed: %s" % e, file=out)
            return 2
        if got is None:
            print("the node has no EditableText interface", file=sys.stderr)
            return 1
        if got != new_text:
            print("MISMATCH %s" % got, file=out)
            return 3
        print("SET %s" % got, file=out)
        return 0
    if cmd == "focused":
        node = select_node(nodes, nd, regex, role, ident)
        if node is None:
            print(miss_reason(nodes, nd, regex, role, None, ident), file=sys.stderr)
            return 4
        print("FOCUSED" if node.get("focused") else "NOT FOCUSED", file=out)
        return 0 if node.get("focused") else 1
    if cmd == "field":
        node = select_field(nodes, nd, regex, role, ident)
        if node is None:
            return 1
        print(node["text"], file=out)
        return 0
    if cmd == "dump":
        print(ids_line(nodes), file=sys.stderr)
        for n in nodes:
            print(node_line(n), file=out)
        return 0
    if cmd == "tree":
        print(ids_line(nodes), file=sys.stderr)
        for n in nodes:
            print(tree_line(n), file=out)
        return 0
    if cmd == "ancestry":
        # every node of the FULL tree (showing or not) whose name/description matches, each with its chain of
        # ancestors, root first, one tab-separated tree_line per link indented by depth: what a stuck
        # "menu still open" needs as evidence (is it a ghost under no menu, or a real second sheet)
        hits = [n for n in nodes if _hit(n, nd, regex)]
        for k, n in enumerate(hits, 1):
            print("MATCH %d of %d" % (k, len(hits)), file=out)
            for link in n.get("parents", []) + [n]:
                print("  " * link["depth"] + tree_line(link), file=out)
        return 0 if hits else 1
    if cmd == "text":
        for n in nodes:
            for part in (n.get("name"), n.get("description")):
                if part:
                    print(part.replace("\n", " "), file=out)
        return 0
    if not words:
        print("usage: wl_semantics.py %s needle..." % cmd, file=sys.stderr)
        return 64
    if cmd == "has":
        if role:  # only nodes of this role count (e.g. the portal chooser's own window: role "file chooser")
            nodes = [n for n in nodes if _role_ok(n, role)]
        ok, hits = match_all(nodes, words, regex)
        for n in hits:
            print(node_line(n), file=out)
        return 0 if ok else 1
    r = find_first(nodes, words[0], regex)
    if r is None:
        return 1
    if r.startswith("-1 "):  # the node is there, the embedder gave no rectangle for it
        print("NORECT %s" % words[0], file=out)
        return 3
    print(r, file=out)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
