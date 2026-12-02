#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_UIA_READER_MODULE
# MODULE: uia_reader.py
# purpose: Read the UI Automation tree of the BareChat window in the Windows
#   guest and locate the sign-in fields by their AutomationId (Flutter
#   `Semantics.identifier`), the ids coming from the generated
#   tool/scenario/generated/ids_g.py (source schema/barechat.xml). Replaces
#   pixel/OCR location of the fields; the caller keeps OCR as a logged
#   fallback when an id is missing.
# input: a `ps` callable (script text -> (rc, text)), the guest exec path.
# output: nodes = list of dicts {id, type, name, box=(x0,y0,x1,y1), offscreen};
#   login_boxes(nodes) -> ({server,user,password: box}, missing ids list).
# sideEffects: one read-only PowerShell run in the guest (no input, no state).
# usedBy: [stand_scenario.py]
# END_UIA_READER_MODULE
"""UIA reader for the Windows stand scenario; see the module header."""
import importlib.util
import os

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
#   UIA1 <id> <controltype> <x> <y> <w> <h> <offscreen 0/1> <name>
#   (tabs and newlines in the name are replaced by a space).
UIA_SCRIPT = r"""
Add-Type -AssemblyName UIAutomationClient
Add-Type -AssemblyName UIAutomationTypes
$ids = @(Get-Process -Name @NAME@ -ErrorAction SilentlyContinue | ForEach-Object { $_.Id })
$root = [System.Windows.Automation.AutomationElement]::RootElement
$tops = $root.FindAll([System.Windows.Automation.TreeScope]::Children,
    [System.Windows.Automation.Condition]::TrueCondition)
foreach ($w in $tops) {
  if ($ids -notcontains $w.Current.ProcessId) { continue }
  $all = $w.FindAll([System.Windows.Automation.TreeScope]::Descendants,
      [System.Windows.Automation.Condition]::TrueCondition)
  foreach ($e in $all) {
    $c = $e.Current
    $r = $c.BoundingRectangle
    if ([double]::IsInfinity($r.X) -or [double]::IsInfinity($r.Width)) { $x=0;$y=0;$ww=0;$hh=0 }
    else { $x=[int]$r.X; $y=[int]$r.Y; $ww=[int]$r.Width; $hh=[int]$r.Height }
    $n = ($c.Name -replace "[\t\r\n]", " ")
    $off = if ($c.IsOffscreen) { 1 } else { 0 }
    Write-Output ("UIA1`t{0}`t{1}`t{2}`t{3}`t{4}`t{5}`t{6}`t{7}" -f $c.AutomationId, $c.ControlType.ProgrammaticName, $x, $y, $ww, $hh, $off, $n)
  }
}
"""


def script():
    return UIA_SCRIPT.replace("@NAME@", "'%s'" % PROCESS_NAME)


def parse_tree(text):
    """Node dicts from the guest output; lines not starting with the mark
    (banners, errors) are ignored, malformed node lines are skipped."""
    nodes = []
    for line in text.splitlines():
        p = line.rstrip("\r").split("\t")
        if len(p) < 8 or p[0] != MARK:
            continue
        try:
            x, y, w, h, off = (int(v) for v in p[3:8])
        except ValueError:
            continue
        nodes.append({"id": p[1], "type": p[2], "name": "\t".join(p[8:]),
                      "box": (x, y, x + w, y + h), "offscreen": bool(off)})
    return nodes


def login_boxes(nodes, names=("server", "user", "password")):
    """-> ({name: box}, missing). A field counts only when exactly one on-screen
    node with a non-empty box carries its AutomationId; a duplicate or an
    off-screen/empty one is reported missing, never guessed."""
    ids = login_ids()
    found, missing = {}, []
    for name in names:
        hit = [n for n in nodes if n["id"] == ids[name]
               and not n["offscreen"]
               and n["box"][2] > n["box"][0] and n["box"][3] > n["box"][1]]
        if len(hit) == 1:
            found[name] = hit[0]["box"]
        else:
            missing.append(f"{name}({ids[name]}:{len(hit)} hits)")
    return found, missing


def read_tree(ps):
    """Run the reader in the guest through ps(script) -> (rc, text)."""
    rc, text = ps(script())
    if rc != 0:
        raise RuntimeError(f"UIA read failed rc={rc}")
    return parse_tree(text)
