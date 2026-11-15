#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_GUEST_DEPS_MODULE
# MODULE: guest_deps.py
# purpose: Check that a Windows build directory runs without anything installed
#   on the machine: every static dependency is a Windows system DLL or ships in
#   the directory, and (with --pid) every loaded module comes from there too.
# intent: Catch a build that works only where the VC++ redistributable happens
#   to be installed. The system list is explicit, not "exists in System32", so
#   a redistributable copied there cannot make a broken build pass.
# input:
#   --dir: guest build directory; --pid: optional live process id
#   BC_GUEST_DOMAIN: env, required
# output:
#   offending dependencies/modules on stdout; last line `OK guest_deps: ...` or
#   `FAIL guest_deps: <names>`; exit 0/1
# sideEffects: none beyond guest scratch files (runs dumpbin read-only)
# usedBy: [operators, build runners]
# END_GUEST_DEPS_MODULE
"""Check that a Windows build runs without anything installed on the machine.

  guest_deps.py --dir C:\\...\\Release [--pid N]

Static part: `dumpbin /dependents` on every .exe and .dll directly in --dir
(dumpbin comes from the guest's Visual Studio Build Tools, located with vswhere,
no version hardcoded; import and delay-load dependencies both count). A
dependency passes if it is a Windows system DLL (SYSTEM_DLLS below, plus the
api-ms-win-* / ext-ms-win-* API-set names, which are contracts resolved by the
OS) or the file sits in --dir. Anything else is a FAIL, and it is named: this is
the check that catches a build which works only on machines where the VC++
redistributable happens to be installed (vcruntime140.dll is NOT in the system
list on purpose, it has to ship in --dir).

Runtime part, with --pid: every module the live process has loaded must be under
--dir or under the Windows directory; a module outside both fails. Under the
Windows directory (or Defender's directory) the runtime modules that are
really redistributables (REDIST_RE) still fail unless they load from --dir, because System32 may
hold a copy only on this machine.

Last line: `OK guest_deps: ...` or `FAIL guest_deps: ...`; exit 0/1.
Needs BC_GUEST_DOMAIN.
"""
import argparse
import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import guest_agent as G  # noqa: E402

NAME = "guest_deps"

# DLLs that ship with Windows itself (client SKUs, Windows 10/11), by file name,
# lowercase. Deliberately explicit: "exists in System32 on this guest" would let
# the VC++ runtime and anything a driver or installer dropped there pass. Add a
# name only when it is part of Windows, never because a build needs it.
SYSTEM_DLLS = {
    # core
    "ntdll.dll", "kernel32.dll", "kernelbase.dll", "user32.dll", "gdi32.dll",
    "gdi32full.dll", "win32u.dll", "advapi32.dll", "sechost.dll", "rpcrt4.dll",
    "msvcrt.dll", "ucrtbase.dll", "combase.dll", "shell32.dll", "shlwapi.dll",
    "shcore.dll", "ole32.dll", "oleaut32.dll", "comdlg32.dll", "comctl32.dll",
    "imm32.dll", "version.dll", "uxtheme.dll", "dwmapi.dll", "setupapi.dll",
    "cfgmgr32.dll", "powrprof.dll", "userenv.dll", "wtsapi32.dll",
    "psapi.dll", "dbghelp.dll", "dbgcore.dll", "bcrypt.dll", "bcryptprimitives.dll",
    "ncrypt.dll", "crypt32.dll", "secur32.dll", "sspicli.dll", "wintrust.dll",
    "cryptbase.dll", "cryptsp.dll", "normaliz.dll", "propsys.dll",
    "windows.storage.dll", "wldp.dll", "profapi.dll", "msctf.dll",
    "oleacc.dll", "uiautomationcore.dll", "wevtapi.dll", "authz.dll",
    # network
    "ws2_32.dll", "wsock32.dll", "mswsock.dll", "iphlpapi.dll", "dnsapi.dll",
    "winhttp.dll", "wininet.dll", "netapi32.dll", "urlmon.dll", "wldap32.dll",
    "rasapi32.dll", "dhcpcsvc.dll", "nsi.dll", "winnsi.dll", "fwpuclnt.dll",
    "httpapi.dll", "mpr.dll", "ntmarta.dll", "webservices.dll",
    # graphics / text / imaging
    "d3d9.dll", "d3d11.dll", "d3d12.dll", "dxgi.dll", "d2d1.dll", "dwrite.dll",
    "dcomp.dll", "d3dcompiler_47.dll", "opengl32.dll", "glu32.dll",
    "windowscodecs.dll", "gdiplus.dll", "usp10.dll", "msimg32.dll",
    "dxva2.dll", "winspool.drv", "textinputframework.dll", "coremessaging.dll",
    "dxcore.dll", "d3d10warp.dll",
    # audio / video / media foundation / camera
    "winmm.dll", "avrt.dll", "mmdevapi.dll", "audioses.dll", "mf.dll",
    "mfplat.dll", "mfreadwrite.dll", "mfuuid.dll", "mfcore.dll",
    "evr.dll", "ksuser.dll", "ksproxy.ax", "dsound.dll", "msacm32.dll",
    "avifil32.dll", "msvfw32.dll", "wmcodecdspuuid.lib", "propsys.dll",
    "dmoguids.dll", "msdmo.dll", "strmiids.dll", "quartz.dll", "devobj.dll",
    "mfsensorgroup.dll", "mfsrcsnk.dll", "mmdevapi.dll",
    # input / sensors / location / misc user features
    "hid.dll", "xinput1_4.dll", "xinput9_1_0.dll", "winusb.dll",
    "sensorsapi.dll", "locationapi.dll", "winmmbase.dll", "credui.dll",
    "bthprops.cpl", "wlanapi.dll", "winbio.dll", "wincorlib.dll",
    "runtimeobject.dll", "ntshrui.dll", "cabinet.dll", "clbcatq.dll",
    "windowsperformancerecordercontrol.dll", "twinapi.appcore.dll",
    "tdh.dll", "pdh.dll", "rstrtmgr.dll", "ntdsapi.dll", "samcli.dll",
    "dwrite.dll", "wer.dll", "faultrep.dll", "kernel.appcore.dll",
    "shell32.dll", "taskschd.dll", "virtdisk.dll", "mscms.dll",
    "bluetoothapis.dll", "esent.dll", "cldapi.dll", "ndfapi.dll",
}
API_SET_PREFIXES = ("api-ms-win-", "ext-ms-win-")

# Runtime libraries Microsoft ships as a separate redistributable. A copy in
# System32 exists only if something installed it on that machine. Matched by
# exact family name: msvcp_win.dll and vcruntime140_clr0400.dll belong to
# Windows and .NET and must not match.
REDIST_RE = re.compile(
    r"^(vcruntime140(_1|_threads)?|msvcp140(_\d|_atomic_wait|_codecvt_ids)?|"
    r"concrt140|vcomp140|vccorlib140|mfc140\w*|atl140|vcamp140)\.dll$",
    re.IGNORECASE)

# Directories outside the Windows directory that still hold Windows components
# (Defender's AMSI/real-time-scan DLLs are loaded into many processes).
SYSTEM_EXTRA_DIRS = ("C:\\ProgramData\\Microsoft\\Windows Defender",)

SCRIPT = r"""
[Console]::OutputEncoding = [Text.Encoding]::UTF8
$dir = @DIR@
$procId = @PID@
$vw = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
if (-not (Test-Path $vw)) { Write-Output 'ERR vswhere not found in the guest'; exit 3 }
$db = & $vw -latest -products * -find 'VC\Tools\MSVC\**\bin\Hostx64\x64\dumpbin.exe' | Select-Object -First 1
if (-not $db) { Write-Output 'ERR dumpbin not found by vswhere'; exit 3 }
if (-not (Test-Path -LiteralPath $dir -PathType Container)) { Write-Output ('ERR directory missing: ' + $dir); exit 3 }
$files = @(Get-ChildItem -LiteralPath $dir -File | Where-Object { $_.Extension -in '.exe','.dll' })
Write-Output ('FILES' + "`t" + $files.Count)
foreach ($f in $files) {
  $mode = ''
  foreach ($line in ((& $db /dependents $f.FullName 2>&1 | Out-String) -split "`r?`n")) {
    $t = $line.Trim()
    if ($t -match 'Image has the following dependencies') { $mode = 'imp'; continue }
    if ($t -match 'Image has the following delay load dependencies') { $mode = 'delay'; continue }
    if ($t -match '^Summary') { $mode = ''; continue }
    if ($mode -and $t -match '^\S+\.\w+$') {
      $present = Test-Path -LiteralPath (Join-Path $dir $t) -PathType Leaf
      Write-Output ('DEP' + "`t" + $f.Name + "`t" + $t + "`t" + $mode + "`t" + [int]$present)
    }
  }
}
if ($procId -gt 0) {
  $p = Get-Process -Id $procId -ErrorAction SilentlyContinue
  if (-not $p) { Write-Output ('ERR no process with pid ' + $procId); exit 3 }
  Write-Output ('WINDIR' + "`t" + $env:SystemRoot)
  foreach ($m in $p.Modules) { Write-Output ('MOD' + "`t" + $m.ModuleName + "`t" + $m.FileName) }
}
"""


# CONTRACT: dll name -> True if Windows system DLL or API-set name
def is_system(dll):
    d = dll.lower()
    return d in SYSTEM_DLLS or d.startswith(API_SET_PREFIXES)


# CONTRACT: (path, root) -> case-insensitive "path is below root"
def under(path, root):
    r = root.rstrip("\\").lower() + "\\"
    return path.lower().startswith(r)


# CONTRACT: argv -> guest dumpbin/module scan -> classify -> verdict line
def main():
    # START_GUEST_DEPS_ARGS
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--dir", required=True)
    ap.add_argument("--pid", type=int, default=0)
    args = ap.parse_args()
    # END_GUEST_DEPS_ARGS

    def go():
        # START_GUEST_DEPS_SCAN
        script = (SCRIPT.replace("@DIR@", G.ps_quote(args.dir))
                  .replace("@PID@", str(args.pid)))
        rc, text = G.guest_ps(script, timeout=900)
        lines = text.lstrip("\ufeff").splitlines()
        errs = [l[4:] for l in lines if l.startswith("ERR ")]
        if errs or rc != 0:
            raise G.GuestError(errs[0] if errs else
                               f"guest script failed ({rc}): {text[-300:]}")
        # END_GUEST_DEPS_SCAN
        # START_GUEST_DEPS_PARSE
        nfiles, deps, mods, windir = 0, [], [], ""
        for l in lines:
            f = l.split("\t")
            if f[0] == "FILES":
                nfiles = int(f[1])
            elif f[0] == "DEP" and len(f) == 5:
                deps.append((f[1], f[2], f[3], f[4] == "1"))
            elif f[0] == "MOD" and len(f) == 3:
                mods.append((f[1], f[2]))
            elif f[0] == "WINDIR":
                windir = f[1]
        if nfiles == 0:
            raise G.GuestError(f"no .exe/.dll files in {args.dir}")
        if not deps:
            raise G.GuestError("dumpbin reported no dependencies at all "
                               "(parsing broken?)")
        # END_GUEST_DEPS_PARSE
        # START_GUEST_DEPS_STATIC
        need = {}
        for who, dep, mode, present in deps:
            if present or is_system(dep):
                continue
            key = dep + (" (delay-load)" if mode == "delay" else "")
            need.setdefault(key, []).append(who)
        bad = [f"{dep} is not a Windows system DLL and not in the directory; "
               f"needed by {len(w)} file(s): {', '.join(sorted(w)[:4])}"
               f"{', ...' if len(w) > 4 else ''}" for dep, w in need.items()]
        # END_GUEST_DEPS_STATIC
        # START_GUEST_DEPS_RUNTIME
        distinct = len({d[1].lower() for d in deps})
        mbad = []
        if args.pid:
            for name, path in mods:
                if under(path, args.dir):
                    continue
                redist = bool(REDIST_RE.match(name))
                if not redist and (under(path, windir) or any(
                        under(path, d) for d in SYSTEM_EXTRA_DIRS)):
                    continue
                mbad.append(f"loaded {name} from {path}"
                            + (" (redistributable not taken from the "
                               "directory)" if redist else
                               " (outside the directory and Windows)"))
        # END_GUEST_DEPS_RUNTIME
        # START_GUEST_DEPS_VERDICT
        for b in bad + mbad:
            print("  " + b)
        extra = (f", pid {args.pid}: {len(mods)} modules checked"
                 if args.pid else "")
        if bad or mbad:
            names = sorted(set(need) | {m.split()[1] for m in mbad})
            return False, (f"{len(bad)} bad dependencies, {len(mbad)} bad "
                           f"loaded modules: {', '.join(names)}")
        return True, (f"{nfiles} files, {distinct} distinct dependencies, all "
                      f"system or in the directory{extra}")
        # END_GUEST_DEPS_VERDICT

    G.run(NAME, go)


if __name__ == "__main__":
    main()
