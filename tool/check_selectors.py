#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-or-later
# purpose: Lint guard for the UI scenario drivers (owner order 08.12): an element may be found ONLY by a stable
#   key (Semantics identifier: UIA AutomationId / AT-SPI / uiautomator resource-id). Finding it by visible text and
#   blind scrolling ("swipe until the text appears") is forbidden. The guard is RED on every NEW text selector or
#   blind scroll; the existing ones are frozen in tool/selector_baseline.json, which may only shrink.
# input: --root DIR (default: the repo this file is in) whose tool/{windows,linux,android_scenario} are scanned;
#   --baseline FILE (default: tool/selector_baseline.json next to this file); --write-baseline; --stats.
# output: rc 0 and "text selectors: N frozen, key selectors: M ..." when nothing is new and nothing in the baseline
#   is gone; rc 1 and one line per new finding / per vanished baseline entry otherwise.
# intent: findings are call sites of the helpers the drivers really use to locate an element (tables below, built by
#   reading the drivers). Python files are parsed with `ast`; shell files are tokenised into commands (quotes, $(...),
#   ${...}, heredocs, comments, continuations), never grepped as free text. A finding is identified by
#   (file, enclosing function or the step it belongs to, helper, needle), NOT by line number, so moving code does
#   not churn the baseline; a repeated identical call is counted.
# sideEffects: --write-baseline rewrites the baseline file.
import argparse
import ast
import json
import os
import re
import sys
from collections import Counter

HERE = os.path.dirname(os.path.abspath(__file__))
DEFAULT_BASELINE = os.path.join(HERE, "selector_baseline.json")

TEXT, KEY, SCROLL = "text", "key", "scroll"
LABEL = {TEXT: "text selector", SCROLL: "blind scroll"}

# ---- python helper tables: name -> (kind, needle positional index, needle keyword, receivers allowed) ----
# receivers: None = any receiver; a set = only those ("" is a bare call, "lib" is `lib.x(...)`).
_LIB = {"", "lib"}


def _t(idx, kw=None, recv=None):
    return (TEXT, idx, kw, recv)


def _k(idx=1, kw=None, recv=None):
    return (KEY, idx, kw, recv)


# Android (uiautomator dump): tool/android_scenario/*.py. find()/has_text() match the node's text OR
# content-description; by_label() a text line; the rest wrap find() with a text needle.
ANDROID = {
    "find": _t(1, "needles", _LIB), "has_text": _t(1, "needle", _LIB), "by_label": _t(1, "rx"),
    "menu_item": _t(0, "needles"), "message_node": _t(1, "text"), "message_visible": _t(1, "text"),
    "message_count": _t(1, "text"), "encrypted_message_visible": _t(1, "text"),
    "encrypted_message_reason": _t(1, "text"), "reaction_visible": _t(1, "emoji"),
    "own_reaction_chip": _t(1, "emoji"), "accept_button_for": _t(1, "room"),
    "room_still_invite": _t(1, "name"), "edit_mode": _t(1, "old"), "reply_mode": _t(1, "quoted"),
    "settings_visible": _t(1, "user_prefix"), "room_preview": _t(1, "room_name"),
    "deleted_bubble_count": _t(1, "markers"),
    "own_deleted_state": _t(1, "text"), "_room_in_share_list": _t(1, "room"), "open_room": _t(0, "room_name"),
    # key: resource-id (the ident after the last "/")
    "by_id": _k(1, "ident"), "visible_rid": _k(1, "ident"), "_by_id": _k(1, "ident"),
    "_node_with_desc": _k(1, "ident"),
}
# Windows stand (UIA via uia_reader / AT-SPI side B via wl_semantics.py): tool/windows/*.py.
WINDOWS = {
    "b_has": _t(1, "needle"), "b_act": _t(1, "needle"), "b_field": _t(1, "needle"), "b_sem": _t(1, "needle"),
    "b_sem_must": _t(2, "needle"), "wait_text": _t(1, "needle"), "await_text_a": _t(1, "needle"),
    "contains": _t(1, "needle"), "box_by_text": _t(1, "text"), "nodes_by_name": _t(1, "names"),
    "smallest_by_name": _t(1, "names"), "room_row": _t(1, "room"), "list_summary": _t(1, "room"),
    "room_header": _t(1, "room"), "bubble_point_uia": _t(0, "text"), "bubble_by_text": _t(1, "text"), "name_shown": _t(1, "name"),
    "has": _t(1, "rx", {""}), "has_text": _t(1, "needle", {""}), "_hits": _t(1, "rx", {""}),
    # key: AutomationId
    "node_by_id": _k(1, "automation_id"), "unique_node_by_id": _k(1, "automation_id"),
    "nodes_with_id": _k(1, "automation_id"),
    "box_by_id": _k(1, "automation_id"), "focus_of": _k(1, "automation_id"), "value_of": _k(1, "automation_id"),
    "semantics_id": _k(1, "key"), "find_widget": _k(4, "name"),
}
# Linux python drivers: tool/linux/*.py (wl_semantics.py is the AT-SPI engine itself; its internal plumbing is not a
# scenario selector and is not listed).
LINUX_PY = {"_match": _t(1, "text", {""})}
PY_TABLES = {"android_scenario": ANDROID, "windows": WINDOWS, "linux": LINUX_PY}

# ---- shell helper table: command word -> (kind, needle argument index after the command word) ----
SH_TEXT = {"sem_has": 0, "sem_act": 0, "media_sem_act": 1, "sem_field": 0, "sem_select_all": 0, "wait_text": 2,
           "has_all": 1}
# the AT-SPI reader called directly: `wl_semantics.py <verb> ... <needle>`; the needle is the last word.
WLSEM_VERBS = {"has", "act", "field", "focused", "selectall", "settext"}
# shell helpers whose own body drives the reader (the call sites are the findings, not their plumbing)
SH_PLUMBING = set(SH_TEXT)
SH_SKIP_WORDS = {"!", "if", "while", "until", "then", "do", "else", "elif", "{", "}", "time", "with_b", "case",
                 "in", "esac", "fi", "done", "local", "return", "echo", "printf"}

SKIP_BASENAME = re.compile(r"^test_.*|^check_selectors\.py$")


# ------------------------------------------------------------------------------------------------ python
def _lit(node):
    """A string literal needle as such, otherwise a short stable rendering of the expression."""
    if node is None:
        return "<expr>"
    if isinstance(node, ast.Constant) and isinstance(node.value, str):
        return node.value
    try:
        s = ast.unparse(node)
    except Exception:
        return "<expr>"
    s = " ".join(s.split())
    return "<expr %s>" % s if len(s) <= 60 else "<expr>"


def _str_args(call):
    return [a.value if isinstance(a, ast.Constant) and isinstance(a.value, str) else None for a in call.args]


class _PyScan(ast.NodeVisitor):
    def __init__(self, table, rel):
        self.table, self.rel, self.out, self.stack = table, rel, [], []
        self.in_def = False

    def _ctx(self):
        return ".".join(self.stack) if self.stack else "<module>"

    def _add(self, kind, helper, needle, line):
        self.out.append((self.rel, self._ctx(), helper, needle, kind, line))

    def visit_ClassDef(self, n):
        self.stack.append(n.name)
        self.generic_visit(n)
        self.stack.pop()

    def visit_FunctionDef(self, n):
        # nested defs and lambdas belong to the outermost enclosing def: the context name stays stable
        if self.in_def:
            self.generic_visit(n)
            return
        self.stack.append(n.name)
        self.in_def = True
        self.generic_visit(n)
        self.in_def = False
        self.stack.pop()

    visit_AsyncFunctionDef = visit_FunctionDef

    def visit_Subscript(self, n):
        # a resource-id read of a uiautomator node: n["rid"] is a key lookup
        if "android_scenario" in self.rel:
            sl = n.slice
            if isinstance(sl, ast.Constant) and sl.value == "rid":
                self._add(KEY, 'node["rid"]', "<rid>", n.lineno)
        self.generic_visit(n)

    # inline matching on a node's text: `needle in n["desc"]`, `n["text"].strip() == album`
    def _textsub(self, node):
        keys = ("text", "desc") if "android_scenario" in self.rel else ("name",) if "windows" in self.rel else ()
        bases = ("n", "node", "x", "chip", "mk") if "windows" in self.rel else None
        for s in ast.walk(node):
            if (isinstance(s, ast.Subscript) and isinstance(s.slice, ast.Constant) and s.slice.value in keys
                    and (bases is None or (isinstance(s.value, ast.Name) and s.value.id in bases))):
                return True
        return False

    def visit_Compare(self, n):
        sides = [n.left] + list(n.comparators)
        hit = [x for x in sides if self._textsub(x)]
        if hit:
            other = [x for x in sides if x not in hit]
            empty = any(isinstance(x, ast.Constant) and x.value in ("", None) for x in other)
            if not empty and other:
                self._add(TEXT, "node-text compare", _lit(other[0]), n.lineno)
        self.generic_visit(n)

    def visit_Call(self, n):
        f = n.func
        name = f.attr if isinstance(f, ast.Attribute) else f.id if isinstance(f, ast.Name) else None
        recv = ""
        if isinstance(f, ast.Attribute):
            try:
                recv = ast.unparse(f.value)
            except Exception:
                recv = "?"
        if name in ("search", "match", "fullmatch", "startswith", "endswith") and self._text_call(n, name):
            pass
        elif name:
            self._call(n, name, recv)
        self.generic_visit(n)

    def _text_call(self, n, name):
        parts = list(n.args) + ([n.func.value] if isinstance(n.func, ast.Attribute) else [])
        sub = [x for x in parts if self._textsub(x)]
        if not sub:
            return False
        other = [x for x in n.args if x not in sub]
        self._add(TEXT, "node-text %s" % name, _lit(other[0]) if other else "<expr>", n.lineno)
        return True

    def _call(self, n, name, recv):
        sa = _str_args(n)
        # blind scroll: adb "shell input swipe" that is not a long press (same start and end point) / a mouse wheel
        if name in ("adb", "adb_full", "adb_stdin") and "input" in sa and "swipe" in sa:
            a = n.args
            i = sa.index("swipe")
            pts = [ast.unparse(x) for x in a[i + 1:i + 5]]
            if not (len(pts) == 4 and pts[0] == pts[2] and pts[1] == pts[3]):
                self._add(SCROLL, "swipe", "<blind>", n.lineno)
            return
        if name == "gi" and sa and sa[0] == "scroll":
            self._add(SCROLL, "scroll", "<blind>", n.lineno)
            return
        ent = self.table.get(name)
        if not ent:
            return
        kind, idx, kw, recvs = ent
        if recvs is not None and recv not in recvs:
            return
        # a helper told its target by `ident=` (a resource-id / Semantics identifier) selects by key, not text
        ident = [k.value for k in n.keywords if k.arg == "ident"]
        if ident and not n.args:
            self._add(KEY, name, _lit(ident[0]), n.lineno)
            return
        node = None
        if len(n.args) > idx and not isinstance(n.args[idx], ast.Starred):
            node = n.args[idx]
        else:
            for k in n.keywords:
                if k.arg == kw:
                    node = k.value
        self._add(kind, name, _lit(node), n.lineno)


def scan_py(path, rel, table):
    with open(path, encoding="utf-8") as fh:
        tree = ast.parse(fh.read(), filename=rel)
    v = _PyScan(table, rel)
    v.visit(tree)
    return v.out


# ------------------------------------------------------------------------------------------------ shell
class _Sh:
    """Tokeniser for the shell drivers: text -> [(line, [word, ...])], one entry per simple command, nested
    $(...) bodies included. A word keeps its quotes stripped; an expansion stays as its raw text."""

    def __init__(self, text):
        # heredoc bodies are data, not commands
        lines, out, end = text.split("\n"), [], None
        for ln in lines:
            if end is not None:
                if ln.strip() == end:
                    end = None
                out.append("")
                continue
            out.append(ln)
            m = re.search(r"<<-?\s*(['\"]?)([A-Za-z_][A-Za-z_0-9]*)\1", ln)
            if m:
                end = m.group(2)
        self.s = "\n".join(out)
        self.cmds = []

    def run(self):
        self._scan(0, len(self.s), self._line_at(0))
        return self.cmds

    def _line_at(self, i):
        return self.s.count("\n", 0, i) + 1

    def _match_close(self, i, open_c, close_c):
        """Index of the delimiter closing the one just before i (quote aware)."""
        s, depth = self.s, 1
        while i < len(s):
            c = s[i]
            if c == "\\":
                i += 2
                continue
            if c == "'":
                j = s.find("'", i + 1)
                i = (j if j >= 0 else len(s)) + 1
                continue
            if c == '"':
                i = self._skip_dq(i + 1)
                continue
            if c == open_c:
                depth += 1
            elif c == close_c:
                depth -= 1
                if depth == 0:
                    return i
            i += 1
        return len(s)

    def _skip_dq(self, i):
        s = self.s
        while i < len(s):
            c = s[i]
            if c == "\\":
                i += 2
                continue
            if c == '"':
                return i + 1
            if c == "$" and i + 1 < len(s) and s[i + 1] == "(":
                i = self._match_close(i + 2, "(", ")") + 1
                continue
            if c == "$" and i + 1 < len(s) and s[i + 1] == "{":
                i = self._match_close(i + 2, "{", "}") + 1
                continue
            i += 1
        return i

    def _scan(self, i, end, line):
        s = self.s
        words, cur, started, cmd_line = [], [], False, None

        def flush_word():
            nonlocal cur, started
            if started:
                words.append("".join(cur))
            cur, started = [], False

        def flush_cmd():
            nonlocal words, cmd_line
            flush_word()
            if words:
                self.cmds.append((cmd_line or self._line_at(i), words))
            words, cmd_line = [], None

        while i < end:
            c = s[i]
            if c == "\\" and i + 1 < end:
                if s[i + 1] == "\n":
                    i += 2
                    continue
                if cmd_line is None:
                    cmd_line = self._line_at(i)
                cur.append(s[i + 1]); started = True; i += 2
                continue
            if c == "#" and not started:
                j = s.find("\n", i)
                i = end if j < 0 else j
                continue
            if c in " \t":
                flush_word(); i += 1
                continue
            if c in "\n;":
                flush_cmd(); i += 1
                continue
            if c in "&|":
                flush_cmd(); i += 1
                while i < end and s[i] in "&|":
                    i += 1
                continue
            if c == ")" or (c == "(" and not started):
                flush_cmd(); i += 1
                continue
            if cmd_line is None:
                cmd_line = self._line_at(i)
            started = True
            if c == "'":
                j = s.find("'", i + 1); j = end if j < 0 else j
                cur.append(s[i + 1:j]); i = j + 1
            elif c == '"':
                j = self._skip_dq(i + 1)
                body = s[i + 1:j - 1]
                self._nested(body_start=i + 1, body_end=j - 1)
                cur.append(body); i = j
            elif c == "$" and i + 1 < end and s[i + 1] == "(":
                j = self._match_close(i + 2, "(", ")")
                self._scan(i + 2, j, self._line_at(i + 2))
                cur.append(s[i:j + 1]); i = j + 1
            elif c == "$" and i + 1 < end and s[i + 1] == "{":
                j = self._match_close(i + 2, "{", "}")
                cur.append(s[i:j + 1]); i = j + 1
            elif c == "`":
                j = s.find("`", i + 1); j = end - 1 if j < 0 else j
                cur.append(s[i:j + 1]); i = j + 1
            else:
                cur.append(c); i += 1
        flush_cmd()

    def _nested(self, body_start, body_end):
        """Commands inside $(...) that sits in a double-quoted word."""
        s, i = self.s, body_start
        while i < body_end:
            c = s[i]
            if c == "\\":
                i += 2
                continue
            if c == "$" and i + 1 < body_end and s[i + 1] == "(":
                j = self._match_close(i + 2, "(", ")")
                self._scan(i + 2, j, self._line_at(i + 2))
                i = j + 1
                continue
            i += 1


def _sh_needle(word):
    """A needle word: its text if it is a plain literal, else a short rendering of the expansion."""
    if "$" not in word and "`" not in word:
        return word
    w = " ".join(word.split())
    return "<expr %s>" % w if len(w) <= 60 else "<expr>"


def _sh_functions(text):
    """[(name, first_line, last_line)] of the shell functions defined in the file (`name() {` ... closing `}`)."""
    lines, res = text.split("\n"), []
    for i, ln in enumerate(lines):
        m = re.match(r"^(\s*)(?:function\s+)?([A-Za-z_][A-Za-z_0-9]*)\s*\(\)\s*\{(.*)$", ln)
        if not m:
            continue
        indent, name, rest = m.groups()
        if rest.rstrip().endswith("}") and rest.count("{") < rest.count("}") + 1:
            res.append((name, i + 1, i + 1))
            continue
        end = len(lines)
        for j in range(i + 1, len(lines)):
            if lines[j].rstrip() == indent + "}":
                end = j + 1
                break
        res.append((name, i + 1, end))
    return res


def scan_sh(path, rel):
    with open(path, encoding="utf-8") as fh:
        text = fh.read()
    cmds = _Sh(text).run()
    funcs = _sh_functions(text)
    steps = sorted((ln, w[1]) for ln, w in cmds if w and w[0] == "step" and len(w) > 1)

    def ctx(line):
        inner = [f for f in funcs if f[1] <= line <= f[2]]
        if inner:
            return min(inner, key=lambda f: f[2] - f[1])[0]
        for sl, name in steps:
            if sl >= line:
                return "step:" + _sh_needle(name)
        return "<top>"

    out = []
    for line, words in cmds:
        i = 0
        while i < len(words) and (re.match(r"^[A-Za-z_][A-Za-z_0-9]*=", words[i]) or words[i] in SH_SKIP_WORDS):
            i += 1
        if i >= len(words):
            continue
        cmd, args = words[i], words[i + 1:]
        where = ctx(line)
        in_plumbing = any(f[0] in SH_PLUMBING and f[1] <= line <= f[2] for f in funcs)
        if cmd in SH_TEXT and not in_plumbing and any(w.startswith("SEM_ID=") for w in words[:i]):
            # the helper is told its target by SEM_ID=<accessible id> (wl_semantics.py --id, the id read from
            # tool/scenario/*.json): a key, not text
            sid = next(w for w in words[:i] if w.startswith("SEM_ID="))[7:]
            out.append((rel, where, cmd, _sh_needle(sid), KEY, line))
        elif cmd in SH_TEXT and not in_plumbing:
            idx = SH_TEXT[cmd]
            out.append((rel, where, cmd, _sh_needle(args[idx]) if len(args) > idx else "<expr>", TEXT, line))
        elif not in_plumbing:
            # the reader called directly
            for j, w in enumerate(words):
                if "wl_semantics" in w or "WL_SEMANTICS_CMD" in w:
                    rest = [a for a in words[j + 1:]]
                    verb = next((a for a in rest if a in WLSEM_VERBS or a in ("text", "tree")), None)
                    if verb in WLSEM_VERBS and "--id" in rest:
                        out.append((rel, where, "wl_semantics " + verb, _sh_needle(rest[rest.index("--id") + 1]), KEY, line))
                    elif verb in WLSEM_VERBS:
                        needle = rest[-1] if rest and rest[-1] != verb else "<expr>"
                        out.append((rel, where, "wl_semantics " + verb, _sh_needle(needle), TEXT, line))
                    break
        # blind scroll through the guest/host input tools
        low = [w for w in words]
        if cmd == "xdotool" and "click" in low and any(x in ("4", "5") for x in low[low.index("click") + 1:]):
            out.append((rel, where, "xdotool click wheel", "<blind>", SCROLL, line))
        if cmd in ("gi", "guest_input.py") and args[:1] == ["scroll"]:
            out.append((rel, where, "scroll", "<blind>", SCROLL, line))
        if "input" in low and "swipe" in low:
            out.append((rel, where, "swipe", "<blind>", SCROLL, line))
    return out


# ------------------------------------------------------------------------------------------------ driver
def files_of(root):
    res = []
    for sub in ("windows", "linux", "android_scenario"):
        d = os.path.join(root, "tool", sub)
        if not os.path.isdir(d):
            continue
        for fn in sorted(os.listdir(d)):
            if SKIP_BASENAME.match(fn):
                continue
            if fn.endswith(".py") or (fn.endswith(".sh") and sub == "linux"):
                res.append((sub, fn, os.path.join(d, fn)))
    return res


def scan(root):
    """-> [(file, context, helper, needle, kind, line)] of the whole scenario-driver tree."""
    out = []
    for sub, fn, path in files_of(root):
        rel = "tool/%s/%s" % (sub, fn)
        if fn.endswith(".py"):
            out += scan_py(path, rel, PY_TABLES[sub])
        else:
            out += scan_sh(path, rel)
    return out


def platform_of(rel):
    return rel.split("/")[1]


def key_of(f):
    return (f[0], f[1], f[2], f[3], f[4])


def to_baseline(findings):
    c = Counter(key_of(f) for f in findings if f[4] != KEY)
    return [{"file": k[0], "context": k[1], "helper": k[2], "needle": k[3], "kind": k[4], "count": n}
            for k, n in sorted(c.items())]


def load_baseline(path):
    with open(path, encoding="utf-8") as fh:
        data = json.load(fh)
    return Counter({(e["file"], e["context"], e["helper"], e["needle"], e["kind"]): e["count"]
                    for e in data["frozen"]})


def check(findings, baseline):
    """-> (new_lines, gone_lines)."""
    cur = Counter(key_of(f) for f in findings if f[4] != KEY)
    new, gone = [], []
    seen = Counter()
    for f in sorted(findings, key=lambda f: (f[0], f[5])):
        if f[4] == KEY:
            continue
        k = key_of(f)
        seen[k] += 1
        if seen[k] > baseline.get(k, 0):
            new.append("new %s: %s:%d %s %s in %s — use a Semantics identifier"
                       % (LABEL[f[4]], f[0], f[5], f[2], f[3] if len(f[3]) <= 100 else f[3][:97] + "...", f[1]))
    for k, n in sorted(baseline.items()):
        if cur.get(k, 0) < n:
            gone.append("baseline entry no longer exists: %s %s %s %s (%d -> %d)"
                        % (k[0], k[1], k[2], k[3], n, cur.get(k, 0)))
    return new, gone


def stats(findings):
    rows = {}
    for f in findings:
        p = platform_of(f[0])
        rows.setdefault(p, Counter())[f[4]] += 1
    return rows


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0] if __doc__ else None)
    ap.add_argument("--root", default=os.path.dirname(HERE))
    ap.add_argument("--baseline", default=DEFAULT_BASELINE)
    ap.add_argument("--write-baseline", action="store_true")
    ap.add_argument("--stats", action="store_true")
    a = ap.parse_args(argv)
    findings = scan(a.root)
    if a.stats:
        for p, c in sorted(stats(findings).items()):
            print("%-16s text=%d key=%d scroll=%d" % (p, c[TEXT], c[KEY], c[SCROLL]))
    if a.write_baseline:
        data = {"note": "Frozen text selectors and blind scrolls of the scenario drivers. May only shrink. "
                        "Regenerate with: python3 tool/check_selectors.py --write-baseline",
                "frozen": to_baseline(findings)}
        with open(a.baseline, "w", encoding="utf-8") as fh:
            # one entry per line: a changed selector is a one-line diff
            fh.write('{"note": %s,\n "frozen": [\n' % json.dumps(data["note"], ensure_ascii=False))
            fh.write(",\n".join("  " + json.dumps(e, ensure_ascii=False, sort_keys=True) for e in data["frozen"]))
            fh.write("\n]}\n")
        print("baseline written: %d entries, %d text selectors, %d blind scrolls, key selectors %d"
              % (len(data["frozen"]), sum(e["count"] for e in data["frozen"] if e["kind"] == TEXT),
                 sum(e["count"] for e in data["frozen"] if e["kind"] == SCROLL),
                 sum(1 for f in findings if f[4] == KEY)))
        return 0
    try:
        base = load_baseline(a.baseline)
    except (OSError, ValueError, KeyError) as e:
        print("check_selectors: cannot read the baseline %s: %s" % (a.baseline, e))
        return 2
    new, gone = check(findings, base)
    for line in new + gone:
        print(line)
    if gone:
        print("a frozen selector was removed or changed: run python3 tool/check_selectors.py --write-baseline "
              "so the baseline shrinks (deliberately, in the same change)")
    if new or gone:
        return 1
    nt = sum(n for k, n in base.items() if k[4] == TEXT)
    ns = sum(n for k, n in base.items() if k[4] == SCROLL)
    nk = sum(1 for f in findings if f[4] == KEY)
    print("text selectors: %d frozen, key selectors: %d (blind scrolls: %d frozen)" % (nt, nk, ns))
    return 0


if __name__ == "__main__":
    sys.exit(main())
