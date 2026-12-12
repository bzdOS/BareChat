#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_UIA_READER_MODULE
# MODULE: uia_reader.py
# purpose: Read the UI Automation tree of the BareChat window in the Windows
#   guest and locate every app element the scenario acts on or checks (login
#   fields, focus, typed value, password length, group dialog, composer,
#   reaction chip, hover bar, menus, room rows, unread, preview, header) by
#   AutomationId (Flutter `Semantics.identifier`, from the generated
#   tool/scenario/generated/ids_g.py, source schema/barechat.xml), else by the
#   accessible Name the app builds (l10n arb, both locales). There is no frame
#   or OCR fallback: a miss is a reason string the caller turns into StepFail.
# input: a callable (script text -> (rc, text)) that runs the script in the
#   guest's interactive session 1 (guest_input.run_session1_text): the app and
#   its UIA tree are only there, the agent's session 0 sees an empty desktop.
# output: nodes = list of dicts {id, type, name, box=(x0,y0,x1,y1), offscreen,
#   focus, value, secret_len};
#   login_boxes(nodes) -> ({server,user,password: box}, missing ids list).
# sideEffects: one read-only PowerShell run in the guest (no input, no state).
# usedBy: [stand_scenario.py]
# END_UIA_READER_MODULE
"""UIA reader for the Windows stand scenario; see the module header."""
import importlib.util
import os
import re
import sys
import time

import guest_csharp

HERE = os.path.dirname(os.path.abspath(__file__))
IDS_PATH = os.path.join(os.path.dirname(HERE), "scenario", "generated",
                        "ids_g.py")
# scenario field name -> widget key under SEMANTICS_IDS["login"]
FIELD_WIDGETS = {"server": "homeserver", "user": "username",
                 "password": "password"}
PROCESS_NAME = "barechat"
MARK = "UIA1"   # first field of every node line of the guest script's output


def login_ids():
    """{field: AutomationId} from the generated ids file."""
    spec = importlib.util.spec_from_file_location("ids_g", IDS_PATH)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    login = mod.SEMANTICS_IDS["login"]
    return {f: login[w] for f, w in FIELD_WIDGETS.items()}


# CONTRACT: guest PowerShell, read-only: every descendant of every top-level
#   window of the BareChat process, one TSV line each:
#   UIA1 <id> <controltype> <x> <y> <w> <h> <offscreen 0/1> <name> <focus 0/1>
#   <value>  (tabs and newlines in the name and value are replaced by a space;
#   focus is HasKeyboardFocus; value is "=<text>" for an Edit node whose
#   ValuePattern answers, "#<length>" for a password node (IsPassword, or the
#   login password AutomationId): the text of a password is NEVER printed,
#   only its length; empty when there is no value), then one line
#   UIAW <n>: how many top-level windows of the process were found.
UIA_SCRIPT = r"""
Add-Type -AssemblyName UIAutomationClient
Add-Type -AssemblyName UIAutomationTypes
$wins = 0
$ids = @(Get-Process -Name @NAME@ -ErrorAction SilentlyContinue | ForEach-Object { $_.Id })
$root = [System.Windows.Automation.AutomationElement]::RootElement
$tops = $root.FindAll([System.Windows.Automation.TreeScope]::Children,
    [System.Windows.Automation.Condition]::TrueCondition)
foreach ($w in $tops) {
  if ($ids -notcontains $w.Current.ProcessId) { continue }
  $wins++
  $all = $w.FindAll([System.Windows.Automation.TreeScope]::Descendants,
      [System.Windows.Automation.Condition]::TrueCondition)
  foreach ($e in $all) {
    $c = $e.Current
    $r = $c.BoundingRectangle
    if ([double]::IsInfinity($r.X) -or [double]::IsInfinity($r.Width)) { $x=0;$y=0;$ww=0;$hh=0 }
    else { $x=[int]$r.X; $y=[int]$r.Y; $ww=[int]$r.Width; $hh=[int]$r.Height }
    $n = ($c.Name -replace "[\t\r\n]", " ")
    $off = if ($c.IsOffscreen) { 1 } else { 0 }
    $foc = if ($c.HasKeyboardFocus) { 1 } else { 0 }
    $val = ""
    if ($c.ControlType.ProgrammaticName -eq "ControlType.Edit") {
      $vp = $null
      try {
        if ($e.TryGetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern, [ref]$vp)) {
          $t = [string]$vp.Current.Value
          if ($c.IsPassword -or $c.AutomationId -eq @PWID@ -or $c.Name -match @PWNAME@) { $val = "#" + $t.Length }
          else { $val = "=" + ($t -replace "[\t\r\n]", " ") }
        }
      } catch { $val = "" }
    }
    Write-Output ("UIA1`t{0}`t{1}`t{2}`t{3}`t{4}`t{5}`t{6}`t{7}`t{8}`t{9}" -f $c.AutomationId, $c.ControlType.ProgrammaticName, $x, $y, $ww, $hh, $off, $n, $foc, $val)
  }
}
Write-Output ("UIAW`t{0}" -f $wins)
"""


# CONTRACT: guest PowerShell, session 1: finds the child window of class
#   FLUTTERVIEW under every top-level window of the BareChat process and sends
#   it WM_GETOBJECT for OBJID_CLIENT (MSAA) and for UiaRootObjectId. Flutter
#   Windows turns semantics on at exactly that message
#   (flutter_window.cc OnGetObject) and has a native UIA provider only when
#   built with FLUTTER_ENGINE_USE_UIA, so the tree is reached through MSAA and
#   the MSAA-to-UIA proxy. One line: "UIAV<TAB>via=msaa-wake views=<n> sent=<n>".
WAKE_CS = r"""
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
public static class BcWake {
  public delegate bool EnumProc(IntPtr h, IntPtr l);
  [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc p, IntPtr l);
  [DllImport("user32.dll")] static extern bool EnumChildWindows(IntPtr w, EnumProc p, IntPtr l);
  [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern int GetClassName(IntPtr h, System.Text.StringBuilder b, int n);
  [DllImport("user32.dll")] static extern IntPtr SendMessageTimeout(IntPtr h, uint m, IntPtr w, IntPtr l, uint f, uint t, out IntPtr r);
  public static int[] Wake(uint[] pids) {
    int views = 0, sent = 0;
    var tops = new List<IntPtr>();
    EnumWindows((h, l) => { uint p; GetWindowThreadProcessId(h, out p);
      if (Array.IndexOf(pids, p) >= 0) tops.Add(h); return true; }, IntPtr.Zero);
    foreach (var t in tops) {
      EnumChildWindows(t, (c, l) => {
        var b = new System.Text.StringBuilder(64); GetClassName(c, b, 64);
        if (b.ToString() == "FLUTTERVIEW") {
          views++; IntPtr r;
          foreach (long id in new long[] { -4, -25 }) {
            if (SendMessageTimeout(c, 0x3D, IntPtr.Zero, (IntPtr)id, 2, 2000, out r) != IntPtr.Zero) sent++;
          }
        }
        return true; }, IntPtr.Zero);
    }
    return new int[] { views, sent };
  }
}
"""
WAKE_SCRIPT = guest_csharp.preamble(WAKE_CS, "BcWake") + r"""
$ids = @(Get-Process -Name @NAME@ -ErrorAction SilentlyContinue | ForEach-Object { [uint32]$_.Id })
$r = [BcWake]::Wake($ids)
Write-Output ("UIAV`tvia=msaa-wake views={0} sent={1}" -f $r[0], $r[1])
"""


# MSAA reader of the Flutter subtree. The managed UI Automation client
# (System.Windows.Automation, UIAutomationClient.dll) showed ONLY the
# FLUTTERVIEW child as a Pane while Flutter answered MSAA queries (verdict
# 053926b1: wake rc=0, windows=1 nodes=1 types=Pane:1 for 30 s with the
# sign-in form up). Flutter Windows has a native UIA provider only under
# FLUTTER_ENGINE_USE_UIA (flutter_window.cc:795-840); otherwise only the
# IAccessible of OBJID_CLIENT answers. So the Flutter subtree is read from
# MSAA directly: oleacc AccessibleObjectFromWindow(FLUTTERVIEW, OBJID_CLIENT)
# (which also turns semantics on) and AccessibleChildren, recursively. The
# lines are the same UIA1 lines (AutomationId empty); the header line is
# "UIAM<TAB>views=<n> nodes=<n>". A password (STATE_SYSTEM_PROTECTED or a
# name matching the password regex) prints only "#<length>", never its text.
MSAA_CS = r"""
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.RegularExpressions;
using Accessibility;
public static class BcMsaa {
  public delegate bool EnumProc(IntPtr h, IntPtr l);
  [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc p, IntPtr l);
  [DllImport("user32.dll")] static extern bool EnumChildWindows(IntPtr w, EnumProc p, IntPtr l);
  [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern int GetClassName(IntPtr h, StringBuilder b, int n);
  [DllImport("oleacc.dll")] static extern int AccessibleObjectFromWindow(IntPtr hwnd, uint dwId, ref Guid riid,
      [MarshalAs(UnmanagedType.Interface)] out IAccessible acc);
  [DllImport("oleacc.dll")] static extern int AccessibleChildren(IAccessible c, int start, int count,
      [Out, MarshalAs(UnmanagedType.LPArray, SizeParamIndex = 2)] object[] kids, out int got);
  const uint OBJID_CLIENT = 0xFFFFFFFC;
  const int MAX_DEPTH = 60, MAX_NODES = 6000;
  const int ST_FOCUSED = 0x4, ST_READONLY = 0x40, ST_INVISIBLE = 0x8000, ST_OFFSCREEN = 0x10000,
            ST_FOCUSABLE = 0x100000, ST_PROTECTED = 0x20000000;
  static int nodes;
  static Regex pw;
  static List<string> lines;
  static string Clean(string s) {
    return s == null ? "" : s.Replace("\t", " ").Replace("\r", " ").Replace("\n", " ");
  }
  static string TypeOf(int role, int state, bool hasValue) {
    switch (role) {
      case 0x2B: return "ControlType.Button";
      case 0x2A: return (state & ST_READONLY) == 0 ? "ControlType.Edit" : "ControlType.Text";
      case 0x29: return "ControlType.Text";
      case 0x1E: return "ControlType.Hyperlink";
      case 0x2C: return "ControlType.CheckBox";
      case 0x0C: return "ControlType.MenuItem";
      case 0x22: return "ControlType.ListItem";
      case 0x14: return "ControlType.Group";
      case 0x0A: case 0x10: return "ControlType.Pane";
    }
    if ((state & ST_FOCUSABLE) != 0 && hasValue) return "ControlType.Edit";
    return "ControlType.Custom";
  }
  static void Node(IAccessible a, object id) {
    if (nodes >= MAX_NODES) return;
    string name = "", value = null; int role = 0, state = 0, l = 0, t = 0, w = 0, h = 0;
    try { name = a.get_accName(id); } catch (Exception) { }
    try { object r = a.get_accRole(id); if (r is int) role = (int)r; } catch (Exception) { }
    try { object s = a.get_accState(id); if (s is int) state = (int)s; } catch (Exception) { }
    try { a.accLocation(out l, out t, out w, out h, id); } catch (Exception) { }
    try { value = a.get_accValue(id); } catch (Exception) { }
    string type = TypeOf(role, state, !String.IsNullOrEmpty(value));
    string val = "";
    if (type == "ControlType.Edit" && value != null) {
      if ((state & ST_PROTECTED) != 0 || (name != null && pw.IsMatch(name))) val = "#" + value.Length;
      else val = "=" + Clean(value);
    }
    int off = (state & (ST_OFFSCREEN | ST_INVISIBLE)) != 0 ? 1 : 0;
    int foc = (state & ST_FOCUSED) != 0 ? 1 : 0;
    nodes++;
    lines.Add(String.Format("UIA1\t\t{0}\t{1}\t{2}\t{3}\t{4}\t{5}\t{6}\t{7}\t{8}", type, l, t, w, h, off,
        Clean(name), foc, val));
  }
  static List<string> diag;
  static string Vt(object k) {
    if (k == null) return "NULL";
    if (k is int) return "I4";
    return k is IAccessible ? "DISP" : k.GetType().Name;
  }
  static void Walk(IAccessible a, int depth) {
    Node(a, 0);
    if (depth >= MAX_DEPTH || nodes >= MAX_NODES) return;
    int count = 0, role = 0, hr = 0, got = 0;
    try { object r = a.get_accRole(0); if (r is int) role = (int)r; } catch (Exception) { }
    try { count = a.accChildCount; } catch (Exception) { count = -1; }
    object[] kids = new object[count > 0 ? count : 0];
    if (count > 0) {
      try { hr = AccessibleChildren(a, 0, count, kids, out got); } catch (Exception) { hr = -1; got = 0; }
    }
    if (depth <= 3 && diag.Count < 24) {
      var vts = new List<string>();
      for (int i = 0; i < got; i++) { string v = Vt(kids[i]); if (!vts.Contains(v)) vts.Add(v); }
      diag.Add(String.Format("MSAADIAG depth={0} role={1:X} childCount={2} got={3} vt={4} hr={5:X}", depth, role,
          count, got, vts.Count == 0 ? "-" : String.Join(",", vts.ToArray()), hr));
    }
    for (int i = 0; i < got; i++) {
      object k = kids[i];
      IAccessible c = k as IAccessible;               // VT_DISPATCH: a child object, walked on
      if (c != null) { Walk(c, depth + 1); continue; }
      if (k is int) {                                 // VT_I4: a child id of a; resolve it, never drop it
        object d = null;
        try { d = a.get_accChild(k); } catch (Exception) { }
        c = d as IAccessible;
        if (c != null) Walk(c, depth + 1);            // the id names a child object
        else Node(a, k);                              // a simple element, read through (a, id)
      }
    }
  }
  public static string[] Read(uint[] pids, string pwRegex) {
    nodes = 0; pw = new Regex(pwRegex, RegexOptions.IgnoreCase); lines = new List<string>();
    diag = new List<string>();
    int views = 0;
    var tops = new List<IntPtr>();
    EnumWindows((h, l) => { uint p; GetWindowThreadProcessId(h, out p);
      if (Array.IndexOf(pids, p) >= 0) tops.Add(h); return true; }, IntPtr.Zero);
    var iid = new Guid("618736E0-3C3D-11CF-810C-00AA00389B71");   // IID_IAccessible
    var views_h = new List<IntPtr>();
    foreach (var t in tops) {
      EnumChildWindows(t, (c, l) => {
        var b = new StringBuilder(64); GetClassName(c, b, 64);
        if (b.ToString() == "FLUTTERVIEW") views_h.Add(c);
        return true; }, IntPtr.Zero);
    }
    foreach (var v in views_h) {
      IAccessible root;
      if (AccessibleObjectFromWindow(v, OBJID_CLIENT, ref iid, out root) != 0 || root == null) continue;
      views++;
      // semantics are switched on by this very query and the tree is built on a
      // later frame: wait (at most ~3 s) until the root has children
      int waited = 0, cc = 0;
      while (true) {
        try { cc = root.accChildCount; } catch (Exception) { cc = 0; }
        if (cc > 0 || waited >= 3000) break;
        System.Threading.Thread.Sleep(250); waited += 250;
      }
      diag.Add("MSAADIAG depth=-1 role=0 childCount=" + cc + " got=0 vt=- hr=0 waited=" + waited);
      Walk(root, 0);
    }
    var res = new List<string>();
    res.Add("UIAM\tviews=" + views + " nodes=" + nodes);
    res.AddRange(diag);
    res.AddRange(lines);
    return res.ToArray();
  }
}
"""
MSAA_SCRIPT = r"""
try {
Add-Type -AssemblyName Accessibility
""" + guest_csharp.preamble(
    MSAA_CS, "BcMsaa", ("Accessibility",)) + r"""
$ids = @(Get-Process -Name @NAME@ -ErrorAction SilentlyContinue | ForEach-Object { [uint32]$_.Id })
[BcMsaa]::Read($ids, @PWNAME@) | ForEach-Object { Write-Output $_ }
} catch {
  Write-Output ("UIAM`tviews=0 nodes=0 error={0}" -f $_.Exception.GetType().Name)
  $m = ($_.Exception.Message -replace "[\t\r\n]+", " ")
  Write-Output ("MSAAERR {0}" -f $m.Substring(0, [Math]::Min(160, $m.Length)))
}
"""


def wake_script():
    return WAKE_SCRIPT.replace("@NAME@", "'%s'" % PROCESS_NAME)


def script():
    # the managed walk first (native dialogs), the Flutter subtree from MSAA
    return ((UIA_SCRIPT + MSAA_SCRIPT).replace("@NAME@", "'%s'" % PROCESS_NAME)
            .replace("@PWID@", "'%s'" % login_ids()["password"])
            .replace("@PWNAME@", "'%s'" % pw_name_regex()))


def parse_tree(text):
    """Node dicts from the guest output; lines not starting with the mark
    (banners, errors) are ignored, malformed node lines are skipped."""
    nodes = []
    seen = {}
    in_msaa = False      # lines after the UIAM header come from the MSAA walk
    for line in text.splitlines():
        p = line.rstrip("\r").split("\t")
        if p and p[0] == "UIAM":
            in_msaa = True
            continue
        if len(p) < 8 or p[0] != MARK:
            continue
        try:
            x, y, w, h, off = (int(v) for v in p[3:8])
        except ValueError:
            continue
        raw = p[10] if len(p) > 10 else ""
        value, secret_len = None, None
        if raw.startswith("="):
            value = raw[1:]
        elif raw.startswith("#") and raw[1:].isdigit():
            secret_len = int(raw[1:])
        name = p[8] if len(p) > 8 else ""
        # the managed walk and the MSAA walk both see the FLUTTERVIEW root:
        # an id-less node with the same type, name and box twice is one node
        key = (p[2], name, (x, y, w, h)) if not p[1] else None
        if key is not None and key[1] and key in seen:
            if in_msaa:      # the same node is also in Flutter's tree
                seen[key]["msaa"] = True
            continue
        nodes.append({"id": p[1], "type": p[2], "name": name,
                      "box": (x, y, x + w, y + h), "offscreen": bool(off),
                      "focus": len(p) > 9 and p[9].strip() == "1",
                      "value": value, "secret_len": secret_len,
                      "msaa": in_msaa})
        if key is not None:
            seen[key] = nodes[-1]
    return nodes


def msaa_count(text):
    """Nodes the MSAA walk reported (its UIAM line, "views=<n> nodes=<n>");
    None when the line is absent (an older script or a failed walk)."""
    for line in text.splitlines():
        p = line.rstrip("\r").split("\t")
        if len(p) >= 2 and p[0] == "UIAM":
            for part in p[1].split():
                if part.startswith("nodes=") and part[6:].isdigit():
                    return int(part[6:])
            return 0
    return None


def window_count(text):
    """Windows of the process the guest script found (its UIAW line); 0 when
    the line is absent."""
    for line in text.splitlines():
        p = line.rstrip("\r").split("\t")
        if len(p) == 2 and p[0] == "UIAW" and p[1].strip().isdigit():
            return int(p[1])
    return 0


def box_by_id(nodes, automation_id):
    """-> (box, None) when exactly one on-screen node with a non-empty box
    carries the AutomationId, else (None, "<id>:<n> hits"): a duplicate or an
    off-screen/empty one is missing, never guessed."""
    hit = [n for n in nodes if n["id"] == automation_id
           and not n["offscreen"]
           and n["box"][2] > n["box"][0] and n["box"][3] > n["box"][1]]
    if len(hit) == 1:
        return hit[0]["box"], None
    return None, f"{automation_id}:{len(hit)} hits"


def box_by_text(nodes, text):
    """-> (box, None) of the on-screen node whose accessible name contains
    text (case-insensitive); of several hits the smallest box is the text
    itself, not a container around it. (None, "<text>:0 hits") when none."""
    want = text.lower()
    hit = [n for n in nodes if want in n["name"].lower()
           and not n["offscreen"]
           and n["box"][2] > n["box"][0] and n["box"][3] > n["box"][1]]
    if not hit:
        return None, f"{text}:0 hits"
    best = min(hit, key=lambda n: (n["box"][2] - n["box"][0])
               * (n["box"][3] - n["box"][1]))
    return best["box"], None


COMPOSER_KEYS = ("chat-composer-emoji-stickers", "chat-composer-attach-file",
                 "chat-composer-field")


def timeline_area(nodes):
    """-> (box, None) of the message-timeline pane (the right panel of the
    chat), else (None, why). Taken from the read itself, one way: the ONE
    visible node of the generated id chat.message-list when the tree carries
    ids; else (MSAA, no AutomationId) the pane right of the chat list that
    starts at the left edge of the LEFTMOST composer control (emoji and
    stickers button, attach button or the input field, each found by id or by
    its l10n accessible name: the bubble of the peer lies left of the input
    field, but right of the leftmost control), up to the window's right edge,
    above the composer's bottom. The chat list lies left of the composer, so a
    node whose centre is outside this box is never a bubble."""
    lst = [n for n in nodes if n["id"] == semantics_id("chat", "message-list")
           and visible(n)]
    if len(lst) == 1:
        return lst[0]["box"], None
    found, whys = [], []
    for key in COMPOSER_KEYS:
        node, why = node_by_id(nodes, semantics_id("chat", key))
        if node is not None:
            found.append(node)
        else:
            whys.append(f"{key}: {why}")
    if not found:
        return None, (f"no timeline area: message-list {len(lst)} hits, no "
                      f"composer control ({'; '.join(whys)})")
    vis = [n for n in nodes if visible(n)]
    win = max(vis, key=area)["box"]
    left = min(n["box"][0] for n in found)
    bottom = max(n["box"][3] for n in found)
    return (left, win[1], win[2], bottom), None


def bubble_by_text(nodes, text):
    """The ONE lookup of a message bubble by its text: -> (box, None) of the
    smallest on-screen node whose name holds text AND whose centre lies in the
    message timeline (timeline_area). The same words in a chat-list preview
    (the list is left of the timeline) never match: -> (None, why) when the
    text is only outside the timeline or nowhere. Every scenario search of a
    bubble by text goes through here (guard: test_bubble_lookup_guard.py)."""
    area_box, why = timeline_area(nodes)
    if area_box is None:
        return None, why
    inside_nodes = [n for n in nodes if visible(n) and inside(n["box"], area_box)]
    box, why = box_by_text(inside_nodes, text)
    if box is not None:
        return box, None
    outside = box_by_text([n for n in nodes if n not in inside_nodes], text)[0]
    where = (" (the text is only outside the message timeline, e.g. in the "
             "chat list)" if outside is not None else "")
    return None, f"{text}:0 hits in the timeline{where}"


def composer_id():
    """AutomationId of the message composer field from the generated ids."""
    spec = importlib.util.spec_from_file_location("ids_g", IDS_PATH)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod.SEMANTICS_IDS["chat"]["chat-composer-field"]


def login_boxes(nodes, names=("server", "user", "password")):
    """-> ({name: box}, missing). A field counts only when exactly one on-screen
    node with a non-empty box carries its AutomationId; a duplicate or an
    off-screen/empty one is reported missing, never guessed."""
    ids = login_ids()
    found, missing = {}, []
    for name in names:
        node, why = node_by_id(nodes, ids[name])
        if node is not None:
            found[name] = node["box"]
        else:
            missing.append(f"{name}({why})")
    return found, missing


sys.path.insert(0, os.path.join(os.path.dirname(HERE), "scenario"))
import l10n_core  # noqa: E402  (the one arb reader of the three harnesses)

ARB_DIR = l10n_core.ARB_DIR
ARB_LOCALES = l10n_core.NAME_LOCALES


def arb_names(key):
    """Lower-case accessible names of one l10n key in every locale the stand
    can run in (lib/l10n/intl_<locale>.arb). A placeholder string is cut at
    its first "{": what the app builds is "<prefix><argument>", so the prefix
    is what is matched (chatViewReactWithLabel "React with {emoji}").
    Read by tool/scenario/l10n_core.py (shared with Android and Linux)."""
    return l10n_core.names(key, ARB_LOCALES)


def semantics_id(group, key):
    """AutomationId of widget `key` of SEMANTICS_IDS[group] (generated file)."""
    spec = importlib.util.spec_from_file_location("ids_g", IDS_PATH)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod.SEMANTICS_IDS[group][key]


def visible(n):
    """On screen with a non-empty box."""
    return (not n["offscreen"] and n["box"][2] > n["box"][0]
            and n["box"][3] > n["box"][1])


def viewport_bounds(nodes, list_id=None):
    """[(label, box)] of the areas a clicked node must lie in: the app window
    (the largest visible node of the read: the top Pane) and, when the tree
    exposes exactly one visible node with `list_id`, the chat list. Flutter
    keeps cache-extent items in the tree and MSAA does not flag them
    offscreen, so `visible` alone cannot tell a node below the list."""
    vis = [n for n in nodes if visible(n)]
    out = []
    if vis:
        out.append(("window", max(vis, key=area)["box"]))
    lst = [n for n in vis if list_id and n["id"] == list_id]
    if len(lst) == 1:
        out.append(("chat list", lst[0]["box"]))
    return out


WINDOW_TYPES = ("ControlType.Pane", "ControlType.Window")


# Guest screen work area, used when the read has no Pane/Window top (real MSAA
# reads: types=ControlType.Group/Button/Text only). Source: the guest frame
# agent-setup-app-settings of run 520e2f05: a 1280x720 screen whose taskbar
# occupies y 672..720.
SCREEN_WORK_AREA = ("screen work area", (0, 0, 1280, 672))


def window_bounds(nodes):
    """[(label, box)] of the area a click must lie in: the largest visible
    node of the read when it is a Pane or a Window ("window from the read"),
    else the guest screen work area (a read without such a container, as the
    MSAA tree, names no window, but a point on the taskbar is still wrong)."""
    vis = [n for n in nodes if visible(n)]
    if vis:
        top = max(vis, key=area)
        if top["type"] in WINDOW_TYPES:
            return [("window from the read", top["box"])]
    return [SCREEN_WORK_AREA]


def outside_bounds(pt, bounds):
    """(label, box) of the first area `pt` (x, y) is NOT inside, else None."""
    for label, b in bounds:
        if not (b[0] <= pt[0] < b[2] and b[1] <= pt[1] < b[3]):
            return label, b
    return None


def area(n):
    return (n["box"][2] - n["box"][0]) * (n["box"][3] - n["box"][1])


def centre(box):
    return round((box[0] + box[2]) / 2), round((box[1] + box[3]) / 2)


def node_point(node):
    """The ONE node-to-screen-point function of the Windows harness: the
    centre of the node's UIA rect, in the same screen coordinates the node
    was read in. Every click of a UIA node takes its point from here (through
    Scenario.click_in_window / uia_point_in_window, or directly for a node
    already picked)."""
    return centre(node["box"])


# Under the MSAA-to-UIA proxy (Flutter Windows without FLUTTER_ENGINE_USE_UIA)
# AutomationId is EMPTY: Semantics.identifier reaches UIA_AutomationIdPropertyId
# only through the native UIA provider (ax_platform_node_win.cc:2174
# GetAuthorUniqueId). The proxy still gives name, role, location, value and
# state, so every widget that has an id is also found by the accessible name
# its source draws, in en and ru (arb_names). NAME_SPECS: (group, key) ->
# (l10n keys, match mode, Edit nodes only, prefer Button nodes, source).
# A widget with NO label is not in it and is found by id alone:
#   chat.message-bubble (message_bubble.dart:2936, a bare container),
#   chatlist.room-row is matched by the room's name in room_row.
NAME_SPECS = l10n_core.NAME_SPECS   # data: tool/scenario/name_specs.json


def _ids_module():
    spec = importlib.util.spec_from_file_location("ids_g", IDS_PATH)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def name_spec_for_id(automation_id):
    """-> the NAME_SPECS entry of the widget with that generated id, or None
    (the widget has no label: id alone)."""
    ids = _ids_module().SEMANTICS_IDS
    for (group, key), spec in NAME_SPECS.items():
        if ids[group][key] == automation_id:
            return spec
    return None


def spec_names(spec):
    out = []
    for k in spec[0]:
        names = ([k[len("literal:"):].lower()] if k.startswith("literal:")
                 else arb_names(k))
        out += [n for n in names if n not in out]
    return out


def pw_name_regex():
    """Regex (PowerShell syntax, ASCII only) of the password field's name."""
    def esc(w):
        return "".join(c if c.isascii() and (c.isalnum() or c == " ")
                       else "\\u%04x" % ord(c) for c in w)
    return "^(" + "|".join(esc(n) for n in arb_names("password")) + ")"


def node_by_id(nodes, automation_id):
    """-> (node, None) of the widget with the AutomationId, else of the one
    its accessible name finds (NAME_SPECS: AutomationId is empty under MSAA);
    else (None, "id X: N hits; name /a|b/: M hits"), never a guess between
    several nodes of the same id. A widget with no label is by id alone."""
    hit = [n for n in nodes if n["id"] == automation_id and visible(n)]
    if len(hit) == 1:
        return hit[0], None
    spec = name_spec_for_id(automation_id)
    if spec is None:
        return None, (f"id {automation_id}: {len(hit)} hits; no label to "
                      f"match by name ({automation_id} has none)")
    names = spec_names(spec)
    by_name = nodes_by_name(nodes, names, mode=spec[1], edit=spec[2])
    if spec[3]:
        by_name = [n for n in by_name if "Button" in n["type"]] or by_name
    if by_name:
        return min(by_name, key=area), None
    return None, (f"id {automation_id}: {len(hit)} hits; name "
                  f"/{'|'.join(names)}/: 0 hits; buttons seen: "
                  f"[{button_names(nodes)}]")


def unique_node_by_id(nodes, automation_id):
    """-> (node, None) of the ONE visible node of the widget, by its
    AutomationId, else (when none carries it) by its NAME_SPECS accessible
    name; else (None, why). Several hits at either step are a miss, never a
    pick between them (node_by_id takes the smallest by name; this does not)."""
    hit = [n for n in nodes if n["id"] == automation_id and visible(n)]
    if len(hit) == 1:
        return hit[0], None
    if hit:
        return None, f"id {automation_id}: {len(hit)} hits"
    spec = name_spec_for_id(automation_id)
    if spec is None:
        return None, f"id {automation_id}: 0 hits; no label to match by name"
    names = spec_names(spec)
    by_name = nodes_by_name(nodes, names, mode=spec[1], edit=spec[2])
    if spec[3]:
        by_name = [n for n in by_name if "Button" in n["type"]] or by_name
    if len(by_name) == 1:
        return by_name[0], None
    return None, (f"id {automation_id}: 0 hits; name /{'|'.join(names)}/: "
                  f"{len(by_name)} hits")


def nodes_with_id(nodes, automation_id):
    """-> the visible nodes of the widget with that id, in tree order: those that carry the AutomationId, else
    (MSAA: no AutomationId at all) those its NAME_SPECS accessible name finds, else []. For a widget that
    repeats (replies, conversation rows) or whose text is then compared by the caller; unique_node_by_id is
    the one-node form."""
    hit = [n for n in nodes if n["id"] == automation_id and visible(n)]
    if hit:
        return hit
    spec = name_spec_for_id(automation_id)
    if spec is None:
        return []
    names = spec_names(spec)
    if spec[1] == "dynamic":
        return [n for n in nodes if visible(n) and n["name"]]
    by_name = [n for n in nodes if visible(n) and (not spec[2] or "Edit" in n["type"]) and any(
        low == w if spec[1] == "exact" else low.startswith(w) for low in name_forms(n["name"]) for w in names)]
    if spec[3]:
        by_name = [n for n in by_name if "Button" in n["type"]] or by_name
    return by_name


def provider_row(nodes, rx):
    """-> (node, None) of the provider ROW on the agent settings page whose
    title matches the regex rx (lower-case name forms), else (None, why).
    The default-provider dropdown shows the selected provider under the SAME
    title (after a saved key: Custom), so a name alone names two nodes and the
    smaller one is the dropdown. The row is told from it by the widget id when
    the tree carries ids (agent-settings.agent-provider-row; the dropdown is
    agent-settings.agent-provider-select and is never taken), and under MSAA
    (no AutomationId) by the page's own order: the provider rows come before
    the dropdown in the accessibility tree, so of several same-titled nodes the
    FIRST is the row. A node carrying the dropdown's id is never a row. The
    why names the counts only."""
    ids = _ids_module().SEMANTICS_IDS["agent-settings"]
    row_id, select_id = ids["agent-provider-row"], ids["agent-provider-select"]
    named = [n for n in nodes if visible(n) and n["id"] != select_id
             and any(re.search(rx, f) for f in name_forms(n["name"]))]
    by_id_hits = [n for n in named if n["id"] == row_id]
    if len(by_id_hits) == 1:
        return by_id_hits[0], None
    if len(by_id_hits) > 1:
        return None, f"provider row {row_id}: {len(by_id_hits)} hits for /{rx}/"
    if not named:
        return None, f"no provider row named /{rx}/ ({len(nodes)} nodes read)"
    return named[0], None


def nodes_by_name(nodes, names, mode="exact", edit=False, skip_ids=()):
    """Visible nodes whose accessible name matches one of `names` (lower
    case) case-insensitively: mode "exact" (whole name) or "prefix"; edit
    keeps only Edit nodes; skip_ids drops nodes carrying one of those ids."""
    out = []
    for n in nodes:
        if not visible(n) or n["id"] in skip_ids:
            continue
        if edit and "Edit" not in n["type"]:
            continue
        if any(low == w if mode == "exact" else low.startswith(w)
               for low in name_forms(n["name"]) for w in names):
            out.append(n)
    return out


def name_forms(name):
    """The lower-case forms an accessible name is matched by: the whole name
    and, when it is several parts, each part. The accessible name of a Flutter
    node is its label with its tooltip appended, and the engine's separator
    differs by layer (a line break in the semantics update, ". " in the MSAA
    get_accName text), so parts split on either: a button labelled and
    tooltipped "More" reads "More. More" or "More\nMore" and matches "more"."""
    low = name.strip().lower()
    parts = [p.strip() for p in re.split(r"\r?\n|\. ", low)]
    return [low] + [p for p in parts if p and p != low]


_MASKS = ((re.compile(r"b[ce]_[a-z]+_[a-z0-9]+"), "<L>"),
          (re.compile(r"sy[td]_[A-Za-z0-9_]+"), "<T>"),
          (re.compile(r"![A-Za-z0-9_]{10,}:\S+"), "<R>"))


def button_names(nodes, limit=30, width=40):
    """-> 'a | b | ...' the names of the visible Button nodes the read saw (at
    most `limit`, each cut to `width` chars, line breaks shown as '/'), with
    account names, tokens and room ids masked (<L> <T> <R>); the evidence a
    name miss carries so the next fix does not guess the engine's name."""
    out = []
    for n in nodes:
        if "Button" not in n["type"] or not visible(n):
            continue
        name = " / ".join(x for x in n["name"].splitlines() if x.strip())
        for rx, sub in _MASKS:
            name = rx.sub(sub, name)
        out.append(name[:width])
        if len(out) >= limit:
            break
    return " | ".join(out) if out else "(none)"


def visible_names(nodes, limit=40, width=40):
    """-> 'Type:name | ...' of every visible node with a name (any type), masked
    like button_names: the evidence a menu-item miss carries (a menu item is
    not always a Button node, and its name may carry the tooltip)."""
    out = []
    for n in nodes:
        if not visible(n) or not n["name"].strip():
            continue
        name = " / ".join(x for x in n["name"].splitlines() if x.strip())
        for rx, sub in _MASKS:
            name = rx.sub(sub, name)
        out.append(n["type"].replace("ControlType.", "") + ":" + name[:width])
        if len(out) >= limit:
            break
    return " | ".join(out) if out else "(none)"


MIN_TARGET_SIDE = 16   # px: no control is thinner (Material taps are 48 dp)


def smallest_by_name(nodes, names, label, control=False, **kw):
    """-> (node, None) of the smallest matching node (a container around the
    text is bigger than the text itself), else (None, "<label>:0 hits").
    control=True: the node is to be CLICKED, not read. Flutter names one
    control on several nodes (the Semantics button, its tooltip, wrappers) and
    the smallest box can be a sliver whose centre lies outside the control, so
    the order is: Button nodes before other types, nodes with both sides >=
    MIN_TARGET_SIDE before slivers, then the smallest."""
    hit = nodes_by_name(nodes, names, **kw)
    if not hit:
        return None, (f"{label}:0 hits; wanted /{'|'.join(names)}/; named "
                      f"nodes seen: [{visible_names(nodes)}]")
    if control:
        hit = [n for n in hit if "Button" in n["type"]] or hit
        hit = [n for n in hit if min(n["box"][2] - n["box"][0],
                                     n["box"][3] - n["box"][1])
               >= MIN_TARGET_SIDE] or hit
    return min(hit, key=area), None


def focus_of(nodes, automation_id):
    """-> (focused bool, None) from HasKeyboardFocus of the one node with the
    id, else (None, why)."""
    n, why = node_by_id(nodes, automation_id)
    if n is None:
        return None, why
    return n["focus"], None


def value_of(nodes, automation_id):
    """-> (text, None): the ValuePattern value of the one Edit node with the
    id; (None, why) when the node is missing or has no value."""
    n, why = node_by_id(nodes, automation_id)
    if n is None:
        return None, why
    if n["value"] is None:
        return None, (f"{automation_id}: no UIA contract: the node has no "
                      "readable value")
    return n["value"], None


# lib/barechat/ui/utils.dart:990 hideValueFromSemantics wraps the login
# password with excludeSemantics: the node is real and focusable but its
# ValuePattern value is empty whatever was typed, so an empty value cannot
# be told from a hidden one.
NO_PASSWORD_CONTRACT = ("login.password: no UIA contract for the password "
                        "length: lib/barechat/ui/utils.dart:990 "
                        "hideValueFromSemantics (used at "
                        "lib/barechat/ui/login.dart:1915) hides the value, "
                        "an empty field reads the same")


def password_length(nodes):
    """-> (n, None) with n > 0 characters in the password field, else
    (None, why). The text itself is never read."""
    n, why = node_by_id(nodes, semantics_id("login", "password"))
    if n is None:
        return None, why
    if not n["secret_len"]:
        return None, NO_PASSWORD_CONTRACT
    return n["secret_len"], None


GROUP_FIELD_KEYS = {"name": "roomSettingsRoomName",
                    "invite": "newGroupInvitesLabel"}


def group_field(nodes, which):
    """-> (node, None) of a New Group dialog field: the Edit node named by the
    field's labelText (lib/barechat/ui/widgets/dialogs.dart:208 name,
    :218 invites; en and ru l10n)."""
    return smallest_by_name(nodes, arb_names(GROUP_FIELD_KEYS[which]),
                            f"group {which} field", mode="prefix", edit=True)


def group_create(nodes):
    """-> (node, None) of the dialog's Create button (dialogs.dart:252
    `Text(l10n.create)`, en and ru), named exactly "Create"/"Создать"."""
    n, why = smallest_by_name(nodes, arb_names("create"),
                              "group create button")
    return (n["box"], None) if n is not None else (None, why)


def group_dialog_open(nodes):
    """The New Group dialog is up while its name field is."""
    return group_field(nodes, "name")[0] is not None


def chat_open(nodes):
    """A chat is open while its composer is (the proof that an empty answer
    is not just an unreadable tree)."""
    return node_by_id(nodes, composer_id())[0] is not None


def reaction_chips(nodes):
    """Visible reaction chips (lib/barechat/ui/widgets/message_bubble.dart:
    4034 identifier chat.reaction-chip). With no AutomationId (MSAA) a chip is
    a visible node whose name holds the l10n hint chatViewTapReactionToToggleHint
    (message_bubble.dart:4028-4032 label "<emoji> - N reaction(s) - <hint> .
    <long-press copy>")."""
    cid = semantics_id("chat", "reaction-chip")
    by_id = [n for n in nodes if n["id"] == cid and visible(n)]
    if by_id:
        return by_id
    hints = arb_names("chatViewTapReactionToToggleHint")
    return [n for n in nodes if visible(n)
            and any(h in n["name"].lower() for h in hints)]


def reaction_chip(nodes):
    """-> (box, None) of the one reaction chip, else (None, why): none or
    several is never guessed."""
    hit = reaction_chips(nodes)
    if len(hit) == 1:
        return hit[0]["box"], None
    global LAST_MISS_DETAIL
    LAST_MISS_DETAIL = "; ".join(
        f"type={n['type']} box={tuple(n['box'])} "
        f"name={n['name'][:60]!r}" for n in hit)
    return None, f"chat.reaction-chip:{len(hit)} hits"


def _above(n, y):
    """A hover-bar node sits above the right-clicked point (any place when
    y is None)."""
    if y is None:
        return True
    return n["box"][3] <= y + 4 and n["box"][1] >= y - 200


def hover_emojis(nodes, y):
    """Hover-bar emoji buttons above y, left to right, one per place. Named
    "React with <emoji>" (chat_view.dart:9482 chatViewReactWithLabel, en and
    ru); the same label with id chat.quick-reaction belongs to the full
    message menu (message_bubble.dart:4963) and is not the bar."""
    quick = semantics_id("chat", "quick-reaction")
    hit = [n for n in nodes_by_name(nodes, arb_names("chatViewReactWithLabel"),
                                    mode="prefix", skip_ids=(quick,))
           if _above(n, y)]
    out = []
    for n in sorted(hit, key=lambda n: (centre(n["box"])[0], area(n))):
        c = centre(n["box"])
        if out and abs(centre(out[-1]["box"])[0] - c[0]) <= 6:
            continue
        out.append(n)
    return out


def overlapping(nodes, box):
    """[(name, type, box)] of visible named nodes whose box intersects `box`.
    A node that fully contains `box` and is more than 20 times its area
    (window, containers) is skipped: it is the background, not an overlay."""
    def size(b):
        return max(0, b[2] - b[0]) * max(0, b[3] - b[1])
    out = []
    for n in nodes:
        if not n.get("name") or not visible(n):
            continue
        b = n["box"]
        if b[0] >= box[2] or b[2] <= box[0] or b[1] >= box[3] \
                or b[3] <= box[1]:
            continue
        contains = (b[0] <= box[0] and b[1] <= box[1]
                    and b[2] >= box[2] and b[3] >= box[3])
        if contains and size(b) > 20 * size(box):
            continue
        out.append((n["name"], n.get("type"), tuple(b)))
    return out


def hover_emoji(nodes, y, pick=1):
    """-> (box, None) of the pick-th (from 0) emoji button of the bar above y."""
    row = hover_emojis(nodes, y)
    if pick >= len(row):
        return None, f"hover emoji {pick}:{len(row)} in the bar"
    return row[pick]["box"], None


def hover_reply(nodes, y):
    """-> (box, None) of the Reply arrow of the bar above y (chat_view.dart:
    9507 Semantics label l10n.reply, en and ru)."""
    hit = [n for n in nodes_by_name(nodes, arb_names("reply"))
           if _above(n, y)]
    if not hit:
        return None, "hover reply:0 hits"
    return min(hit, key=area)["box"], None


def message_menu_open(nodes):
    """The full message menu is open while its Permalink item is
    (message_bubble.dart:5143 and :6279 chatViewPermalinkAction, en and ru)."""
    return bool(nodes_by_name(nodes, arb_names("chatViewPermalinkAction")))


MENU_ITEMS = {   # kind -> ("id", group, key) | ("name", l10n key)
    "new_group": ("id", "chatlist", "menu-new-group"),   # chat_list.dart:2652
    "logout": ("id", "chatlist", "menu-logout"),          # chat_list.dart:2725
    "settings": ("name", "settings"),   # chat_list.dart:2709, no id: l10n name
    # chat_view.dart: the room options menu entry (id chat.menu-room-settings);
    # its label is roomSettingsTitle, the tooltip is a separate field
    "room_settings": ("id", "chat", "menu-room-settings"),
}


def menu_item(nodes, kind):
    """-> (box, None) of an overflow-menu item."""
    spec = MENU_ITEMS[kind]
    if spec[0] == "id":
        n, why = node_by_id(nodes, semantics_id(spec[1], spec[2]))
    else:
        n, why = smallest_by_name(nodes, arb_names(spec[1]),
                                  f"menu item {kind}")
    return (n["box"], None) if n is not None else (None, why)


def room_settings_header(nodes):
    """-> (node, None) of the open chat's header (the tap target of the room
    settings): the node with id chat.chat-header-room-name when ids are read,
    else, under MSAA, the node named «Настройки комнаты: <name>» / «Room
    settings: <name>» (NAME_SPECS, prefix with the colon). A miss is
    (None, why) listing every named node seen."""
    aid = semantics_id("chat", "chat-header-room-name")
    n, why = node_by_id(nodes, aid)
    if n is not None:
        return n, None
    names = spec_names(NAME_SPECS[("chat", "chat-header-room-name")])
    return None, (f"chat header: id {aid}: 0 hits; name "
                  f"/^({'|'.join(names)})/: 0 hits; named nodes seen: "
                  f"[{visible_names(nodes)}]")


def room_row(nodes, room):
    """-> (node, None) of the chat-list row of the room: id chatlist.room-row
    (chat_list_item.dart:212), accessible name the room's name (:219), plus
    ", <disambiguator>" when two rooms share it. With no AutomationId (MSAA)
    the row is the visible node of that name that is not plain Text or an
    Edit (an open chat's header title is Text; the row carries a tap action):
    the control type is the part not verified on a real tree."""
    rid = semantics_id("chatlist", "room-row")
    want = room.strip().lower()

    def named(n):
        low = n["name"].strip().lower()
        return low == want or low.startswith(want + ",")
    hit = [n for n in nodes if n["id"] == rid and visible(n) and named(n)]
    if len(hit) == 1:
        return hit[0], None
    by_name = [n for n in nodes if visible(n) and named(n)
               and "Text" not in n["type"] and "Edit" not in n["type"]]
    if len(by_name) == 1 and not hit:
        return by_name[0], None
    return None, (f"room row id {rid}: {len(hit)} hits; name /{want}/ "
                  f"(not Text/Edit): {len(by_name)} hits")


def _mask_name(name, width=80):
    """One accessible name on one line, cut to width, logins/tokens/room ids
    masked (<L> <T> <R>)."""
    name = " / ".join(x for x in name.splitlines() if x.strip())
    for rx, sub in _MASKS:
        name = rx.sub(sub, name)
    return name[:width]


def list_evidence(nodes):
    """-> text of one line per visible node of a read, `type | name (first 80
    chars, masked) | automation id | x y w h`; "" for an empty read."""
    lines = []
    for n in nodes:
        if not visible(n):
            continue
        x0, y0, x1, y1 = n["box"]
        lines.append(f"{n['type'].replace('ControlType.', '')} | "
                     f"{_mask_name(n['name'])} | {n['id']} | "
                     f"{x0} {y0} {x1 - x0} {y1 - y0}")
    return "\n".join(lines) + ("\n" if lines else "")


def list_summary(nodes, room):
    """-> one line over the tree only: the room rows (nodes with the row id;
    with no AutomationId, the named Group nodes, the closest MSAA stand-in),
    the first five names masked, whether an invites section is shown (a
    visible name with the invites-filter or waiting-for-reply label), and the
    expected name."""
    rid = semantics_id("chatlist", "room-row")
    vis = [n for n in nodes if visible(n)]
    rows = [n for n in vis if n["id"] == rid]
    kind = "room rows"
    if not rows:
        rows = [n for n in vis if "Group" in n["type"] and n["name"].strip()]
        kind = "named Group nodes (no row ids)"
    invite_labels = (arb_names("chatListFilterInvitesTotal")
                     + arb_names("chatListInvitesWaitingTooltip"))
    invite = any(lbl in n["name"].lower() for n in vis for lbl in invite_labels)
    first = [_mask_name(n["name"], 40) for n in rows[:5]]
    return (f"list shows {len(rows)} {kind}: {' | '.join(first) or '(none)'}; "
            f"invite section present: {'yes' if invite else 'no'}; "
            f"expected name: {_mask_name(room)}")


def room_header(nodes, room, box):
    """-> (names in the header area, hit): hit when a visible node other than
    a chat-list row, inside box (the header area), is named with the room."""
    rid = semantics_id("chatlist", "room-row")
    want = room.strip().lower()
    names = [n["name"] for n in nodes if n["id"] != rid and visible(n)
             and n["name"].strip() and inside(n["box"], box)]
    return names, any(want in nm.lower() for nm in names)


def inside(box, outer):
    """The box's centre lies in the outer box."""
    cx, cy = centre(box)
    return outer[0] <= cx <= outer[2] and outer[1] <= cy <= outer[3]


def row_unread(nodes, row_box):
    """-> (box, None) of the unread marker inside a row: a node whose name has
    "unread" (chat_list_item.dart:812 "N unread" text, :905 _UnreadBadge
    tooltip "N unread messages"; hard-coded English in both locales)."""
    hit = [n for n in nodes if visible(n) and "unread" in n["name"].lower()
           and inside(n["box"], row_box)]
    if not hit:
        return None, "unread marker in the room row:0 hits"
    return min(hit, key=area)["box"], None


def row_preview(nodes, row_box):
    """-> (text, None) of the preview line of a row: id chatlist.room-preview
    (chat_list_item.dart:801) inside the row box. A read with no AutomationId
    at all (the MSAA path: with_id=0) cannot name the preview node, and the
    preview is user text with no label to match; then the text is the names
    of the row's own visible nodes, the row node itself left out, top to
    bottom and left to right, joined by " / " (row_unread reads the same
    nodes by name)."""
    pid = semantics_id("chatlist", "room-preview")
    hit = [n for n in nodes if n["id"] == pid and visible(n)
           and inside(n["box"], row_box)]
    if len(hit) == 1:
        return hit[0]["name"], None
    if hit or any(n["id"] for n in nodes):
        return None, f"chatlist.room-preview in the row:{len(hit)} hits"
    parts = sorted((n for n in nodes if visible(n) and n["name"].strip()
                    and tuple(n["box"]) != tuple(row_box)
                    and inside(n["box"], row_box)),
                   key=lambda n: (n["box"][1], n["box"][0]))
    if not parts:
        return None, ("chatlist.room-preview in the row:0 hits; no AutomationId "
                      "in the read and no named node inside the row")
    return " / ".join(" ".join(n["name"].split()) for n in parts), None


def read_stats(nodes, wins, msaa=None):
    """One-line summary of a read; counts only, never names or ids (names can
    carry user text)."""
    types = {}
    for n in nodes:
        types[n["type"]] = types.get(n["type"], 0) + 1
    top = sorted(types.items(), key=lambda kv: (-kv[1], kv[0]))[:3]
    return (f"UIA read: windows={wins} nodes={len(nodes)} "
            f"with_id={sum(1 for n in nodes if n['id'])} "
            f"with_name={sum(1 for n in nodes if n['name'].strip())} "
            f"types={','.join(f'{t}:{c}' for t, c in top) or '-'}"
            + (f" msaa={msaa}" if msaa is not None else ""))


def stray_lines(text):
    """First 200 chars of the output lines that are neither UIA1 nor UIAW
    (PowerShell errors, banners), '' when there are none."""
    bad = [ln.rstrip("\r") for ln in text.splitlines()
           if ln.strip() and ln.split("\t")[0] not in (MARK, "UIAW", "UIAV", "UIAM")
           and not ln.startswith("MSAADIAG ")]
    return " | ".join(bad)[:200]


# Waits (seconds) before re-reads 2..5 of a read that came back empty: at most
# 5 reads, ~9 s of sleeping. Flutter Windows turns semantics on at the first
# WM_GETOBJECT of the FLUTTERVIEW child window (MSAA or UIA query), keeps them on
# for the life of the process, and the accessibility bridge fills only with the
# next frame(s). So the wake (one more ~13 s guest task) runs once, only after
# an empty first read (fresh launch: the top Pane alone), never before a read.
RETRY_WAITS = (1, 2, 2, 4)

# The app's accessibility bridge can die mid-run while the UI stays drawn:
# the walk then serves a 1-8 node stub (the window plus a few groups), and
# neither a re-read nor the wake revives it (measured twice on the composer
# attach lookup; the framework's own relaunch does bring the tree back).
# The smallest healthy tree measured read was 11 nodes.
COLLAPSED_TREE_NODES = 8


def tree_collapsed(nodes):
    """True for the stub a dead accessibility bridge serves under a live
    window; False for a healthy tree and for an empty read (no window at
    all is a different failure: the app itself is gone)."""
    return 1 <= len(nodes) <= COLLAPSED_TREE_NODES


LAST_STATS = ""   # the counts line of the latest read, for "UIA missed" reasons
LAST_MISS_DETAIL = ""   # the hits a picker refused to choose between, for the log


def read_tree(ps, log=None):
    """Run the reader through ps(script) -> (rc, text); ps must run in session
    1. Reads first: a read with an id or two named nodes (or no window) is
    returned at once with one ps() call. Flutter builds its semantics tree only
    after the first accessibility query, so a read that has the window but no
    AutomationId and < 2 named nodes runs the wake query once and is repeated
    after 1, 2, 2 and 4 s (5 reads in all), stopping at the first non-empty read.
    Every step is reported through log(line) when given: the counts line, the
    rc, any stray output, and the wake line (only when a wake ran)."""
    def say(line):
        if log is not None:
            log(line)

    def once():
        t0 = time.monotonic()
        rc, text = ps(script())
        ms = int((time.monotonic() - t0) * 1000)   # the guest round trip of this read
        stray = stray_lines(text)
        if rc != 0:
            say(f"UIA read: rc={rc} output={stray!r}")
            raise RuntimeError(f"UIA read failed rc={rc}")
        nodes, wins = parse_tree(text), window_count(text)
        global LAST_STATS
        LAST_STATS = read_stats(nodes, wins, msaa_count(text))
        for ln in text.splitlines():      # where the MSAA walk stops (no names)
            if ln.startswith("MSAADIAG "):
                say(ln.rstrip("\r")[:200])
        say(LAST_STATS + f" rc={rc} ms={ms}"
            + (f" output={stray!r}" if stray else ""))
        return nodes, wins

    def empty(nodes, wins):
        # the top-level Pane carries the window title as its name, so a name
        # alone is not a tree: a tree has an AutomationId or two named nodes
        if wins == 0:
            return False
        named = sum(1 for n in nodes if n["name"].strip())
        return not any(n["id"] for n in nodes) and named < 2
    def wake():
        # the MSAA query that makes Flutter turn semantics on; a failure of
        # it is logged and the reads go on (the window may be gone or not
        # the Flutter one: the read itself then reports what it sees)
        try:
            rc, text = ps(wake_script())
        except Exception as e:  # noqa: BLE001
            say(f"UIA wake failed: {type(e).__name__}")
            return
        via = [ln.rstrip("\r").split("\t", 1)[1] for ln in text.splitlines()
               if ln.startswith("UIAV\t")]
        say(f"UIA wake: rc={rc} " + (via[0] if via else "no UIAV line"))
    nodes, wins = once()
    if not empty(nodes, wins):
        return nodes
    wake()
    for wait in RETRY_WAITS:
        time.sleep(wait)
        nodes, wins = once()
        if not empty(nodes, wins):
            break
    return nodes


def text_of(nodes):
    """Lower-case text of every visible node (name, and the value of a node
    that has a readable one; a password has none), one per line. This is the
    UIA replacement of a frame's OCR text."""
    out = []
    for n in nodes:
        if not visible(n):
            continue
        for part in (n["name"], n["value"] or ""):
            part = part.strip().lower()
            if part and part not in out:
                out.append(part)
    return "\n".join(out)


def login_form_open(nodes):
    """True while the sign-in form's homeserver field (login.server, generated
    id) is in the tree; an EMPTY tree is not 'form gone' (the caller decides)."""
    return node_by_id(nodes, login_ids()["server"])[0] is not None


def menu_button(nodes, which):
    """-> (node, None) of the top-right menu button. which "list": the chat
    list overflow, id chatlist.popup-room-options (chat_list.dart:2585);
    which "room": the chat view's room options, Semantics label
    chatViewRoomOptionsTooltip (chat_view.dart:5385-5388, no id; en and ru)."""
    if which == "list":
        return node_by_id(nodes, semantics_id("chatlist", "popup-room-options"))
    return smallest_by_name(nodes, arb_names("chatViewRoomOptionsTooltip"),
                            "room options button")


def enable_encryption_button(nodes):
    """Room settings 'Enable encryption' button, id room-settings.
    enable-encryption (room_settings.dart:1834-1837)."""
    return node_by_id(nodes, semantics_id("room-settings", "enable-encryption"))


def confirm_button(nodes):
    """Confirm button of the app's confirm dialog, id dialog.confirm
    (utils.dart:1533): logout (chat_list.dart:1963) and enable encryption
    (room_settings.dart:669-679)."""
    return node_by_id(nodes, semantics_id("dialog", "confirm"))


BACK_IDS = (("room-settings", "back"),   # room_settings.dart:929-938
            ("app-settings", "back"))    # app_settings_page.dart:67-77


def back_button(nodes):
    """-> (node, None) of the visible Back control: a settings page's id
    first (room-settings.back, app-settings.back), else the chat view's
    'Back to rooms' label (chat_view.dart:6960-6976, no id), else the app
    settings page's Close control (BCUserSettings app bar leading,
    user_settings.dart:1158-1172: Semantics button, label and tooltip
    l10n.close, an X icon, no back arrow; MSAA names it "Закрыть. Закрыть").
    Close is taken ONLY from a node of Flutter's tree (node["msaa"], the
    MSAA walk of FLUTTERVIEW): the window's own title-bar Close button has
    the same name «Закрыть» / "Close" but comes from the managed UIA walk,
    and clicking it kills the app. (None, why) when none shows (the list
    itself has no back control)."""
    for group, key in BACK_IDS:
        n, _ = node_by_id(nodes, semantics_id(group, key))
        if n is not None:
            return n, None
    n, why = smallest_by_name(nodes, arb_names("chatViewShortcutBackToRooms"),
                              "back control", control=True)
    if n is not None:
        return n, None
    flutter = [x for x in nodes if x.get("msaa")]
    close = nodes_by_name(flutter, arb_names("close"))
    if close:
        return min(close, key=area), None
    return None, why + "; no Flutter-tree Close either"


def encryption_state(nodes):
    """Room settings state from the tree: {"on", "off_button", "dialog"}.
    on: 'This room is encrypted.' (or the 'Encryption enabled' snackbar)
    shows, the not-encrypted line and the Enable button do not
    (room_settings.dart:1790 / :1834). off_button: the Enable button or the
    not-encrypted line shows (only then may Enable be pressed again).
    dialog: the confirm dialog is up (the request is in flight)."""
    btn = enable_encryption_button(nodes)[0] is not None
    off = bool(nodes_by_name(
        nodes, arb_names("roomSettingsNotEncryptedAnyoneCanRead"),
        mode="prefix"))
    on = bool(nodes_by_name(
        nodes, arb_names("roomSettingsThisRoomIsEncrypted")
        + arb_names("roomSettingsEncryptionEnabled"), mode="prefix"))
    return {"on": on and not off and not btn, "off_button": btn or off,
            "dialog": confirm_button(nodes)[0] is not None}


SPLIT_X = 640   # own bubbles sit in the right half of the 1280 px window
_META_IDS = ("chat.bc-timestamp-text", "chat.x-tick-deleted",
             "chat.x-tick-delivered", "chat.x-tick-read", "chat.x-tick-sent")


def _meta_name(name):
    """The timestamp and the delivery ticks by what they read when their ids
    are empty (MSAA): the tick labels (message_bubble.dart:9469-9512,
    chatViewTick*Label, chatViewDeletedBySenderLabel) and a clock time
    (message_bubble.dart:2385 Text(timeStr))."""
    import re
    low = name.strip().lower()
    labels = []
    for k in ("chatViewTickSentLabel", "chatViewTickDeliveredLabel",
              "chatViewTickReadLabel", "chatViewDeletedBySenderLabel"):
        labels += arb_names(k)
    return low in labels or re.match(r"^\d{1,2}:\d{2}(\s?[ap]m)?$", low) is not None


# Own bubbles WITHOUT ids (MSAA). The bubble container has no label
# (message_bubble.dart:2936), but its footer does, and the footer follows the
# content (message_bubble.dart:2262-2300): a Semantics button labelled
# chatViewSentTimestampDetailsLabel "Sent <full timestamp>" (:2300-2325; the
# visible clock Text is under ExcludeSemantics, :2343) for an outgoing
# message, "Received <ts>" (chatViewReceivedTimestampDetailsLabel) for an
# incoming one, and, for an own message, the delivery tick whose icon has the
# semanticLabel chatViewTick*Label / chatViewDeletedBySenderLabel
# (message_bubble.dart:9469-9512, shown at :2652-2663 beside the time).
# Each footer ROW (time and tick of one message sit on one line) marks one
# bubble; an own row (Sent label or tick) marks an own one. The text of the
# bubble is a named node between the previous footer row and this one.
# UNVERIFIED on a real tree: that the proxy names the nodes this way and
# lists the content above its footer.
FOOTER_ROW_GAP = 30     # px: nodes of one footer row are within this of it


def _footer_kind(name):
    """"own" (Sent label, tick label), "other" (Received label) or None."""
    import re
    low = name.strip().lower()
    for key, kind in (("chatViewSentTimestampDetailsLabel", "own"),
                      ("chatViewReceivedTimestampDetailsLabel", "other")):
        for p in arb_names(key):
            if re.match(re.escape(p) + r"\s+.*\d", low):
                return kind
    ticks = []
    for k in ("chatViewTickSentLabel", "chatViewTickDeliveredLabel",
              "chatViewTickReadLabel", "chatViewDeletedBySenderLabel"):
        ticks += arb_names(k)
    return "own" if low in ticks else None


def _footer_rows(nodes):
    """[(centre y, own)] of the footer rows, top to bottom."""
    marks = sorted((centre(n["box"])[1], _footer_kind(n["name"]))
                   for n in nodes if visible(n) and _footer_kind(n["name"]))
    rows = []
    for cy, kind in marks:
        if rows and cy - rows[-1][-1][0] <= FOOTER_ROW_GAP:
            rows[-1].append((cy, kind))
        else:
            rows.append([(cy, kind)])
    return [(sum(c for c, _ in r) / len(r), any(k == "own" for _, k in r))
            for r in rows]


def _is_footer_text(n):
    low = n["name"].strip().lower()
    return (_footer_kind(n["name"]) is not None or _meta_name(n["name"])
            or low in arb_names("chatViewTimestampDetailsHint"))


def own_bubbles_seen(nodes, split_x=SPLIT_X):
    """Own bubbles in the tree: by id chat.message-bubble in the right half,
    else (ids empty, MSAA) the own footer rows. 0 means none is visible."""
    bid = semantics_id("chat", "message-bubble")
    by_id = [n for n in nodes if n["id"] == bid and visible(n)
             and centre(n["box"])[0] >= split_x]
    if by_id:
        return len(by_id)
    return sum(1 for _, own in _footer_rows(nodes) if own)


def _empty_by_footers(nodes):
    rows = _footer_rows(nodes)
    empty, prev = 0, float("-inf")
    for cy, own in rows:
        if own:
            texts = [n for n in nodes if visible(n) and n["name"].strip()
                     and "Edit" not in n["type"]
                     and not _is_footer_text(n)
                     and prev < centre(n["box"])[1] < cy]
            if not texts:
                empty += 1
        prev = cy
    return empty


def empty_own_bubbles(nodes, split_x=SPLIT_X):
    """Number of own message bubbles (id chat.message-bubble, message_bubble.
    dart:2936, centre in the right half) that hold no text: no visible node
    with a non-empty name lies inside the bubble's box except the timestamp
    and the delivery ticks (a bubble with only those is empty). UIA contract
    NOT verified on a real tree: the bubble is a Semantics container, so its
    text is read from the nodes inside its box, not from its own name. The
    bubble has NO label (message_bubble.dart:2936 Semantics identifier +
    container only), so under MSAA (ids empty) it cannot be found by name:
    the footer rows are used instead (see _footer_rows: a row of the Sent
    label or tick with no named node between it and the previous footer row
    is an empty bubble); own_bubbles_seen == 0 means nothing was seen."""
    bid = semantics_id("chat", "message-bubble")
    bubbles = [n for n in nodes if n["id"] == bid and visible(n)
               and centre(n["box"])[0] >= split_x]
    if not bubbles:
        return _empty_by_footers(nodes)
    empty = 0
    for b in bubbles:
        texts = [n for n in nodes if n is not b and visible(n)
                 and n["name"].strip() and n["id"] not in _META_IDS
                 and not _meta_name(n["name"])
                 and inside(n["box"], b["box"])]
        if not texts and not b["name"].strip():
            empty += 1
    return empty
