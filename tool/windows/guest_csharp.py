#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_GUEST_CSHARP_MODULE
# MODULE: guest_csharp.py
# purpose: The ONE builder of the PowerShell preamble that makes inline C#
#   available in a guest script. The C# is compiled once into a DLL named by
#   the hash of its source and loaded by path ever after (an inline
#   Add-Type -TypeDefinition costs about 1 s on every call).
# intent: every guest script that carries C# goes through preamble(); a script
#   with its own `Add-Type -TypeDefinition` / `Add-Type @'` is a defect
#   (test_guest_csharp.py checks the generated scripts).
# input: source - C# text; type_name - a public type the source defines (the
#   "already loaded in this process" test); refs - ReferencedAssemblies names
# output: PowerShell text; throws "BCCS <type>: <reason>" when the compile or
#   the load fails, never falls back to an inline compile
# sideEffects (in the guest): creates CACHE_DIR (E:, never C:), a DLL in it,
#   and short-lived .build.dll / .stage.dll files that are removed
# usedBy: [guest_input.py, uia_reader.py, guest_launch.py, reaction_wire.py,
#   preview_exit.py, stand_media.py]
# END_GUEST_CSHARP_MODULE
"""PowerShell preamble: compile inline C# once, load it by path."""
import hashlib

# E:\bc-guest\usertemp is wiped by guest_retention; this directory is not
# listed there, so the DLLs stay. Builtin Users may write it (the user session
# compiles too), set when the directory is first made.
CACHE_DIR = "E:\\bc-guest\\cscache"

# Bump when the PowerShell below changes in a way a cached DLL could not
# survive; it is part of the hash.
FORMAT = "1"


# CONTRACT: (source, type_name, refs) -> 16 hex chars; a changed source,
#   type name, reference list or FORMAT gives another name
def source_hash(source, type_name, refs=()):
    h = hashlib.sha256()
    for part in (FORMAT, type_name, ",".join(refs), source):
        h.update(part.encode("utf-8"))
        h.update(b"\0")
    return h.hexdigest()[:16]


# CONTRACT: (source, type_name, refs) -> guest path of the cached DLL
def dll_path(source, type_name, refs=(), cache_dir=None):
    d = (CACHE_DIR if cache_dir is None else cache_dir).rstrip("\\/")
    sep = "\\" if "\\" in d or ":" in d else "/"
    return f"{d}{sep}bccs-{type_name}-{source_hash(source, type_name, refs)}.dll"


def _q(s):
    return "'" + s.replace("'", "''") + "'"


# CONTRACT: strip(script) -> the script without its preambles (the guard
#   tests what is left: no inline Add-Type may remain)
def strip(script):
    import re
    return re.sub(r"^# BCCS (\S+) [0-9a-f]{16}\n.*?^# END BCCS \1\n", "", script,
                  flags=re.S | re.M)


# CONTRACT: (source, type_name, refs, cache_dir) -> PowerShell text, the whole
#   preamble. Steps, in the guest:
#   1. the type already loaded in this process: nothing to do
#   2. the DLL missing: compile to <dll>.<guid>.build.dll, copy that to
#      <dll>.<guid>.stage.dll (the compile may leave the build file locked),
#      Move-Item stage -> dll (one atomic rename: another process never sees a
#      half-written dll; when two first calls race, the loser sees the dll
#      there and keeps the winner's), delete the temp files
#   3. Add-Type -Path <dll> unless step 2's compile already loaded the type
#   Any failure throws "BCCS <type>: <message>".
def preamble(source, type_name, refs=(), cache_dir=None):
    if "\n'@" in source or source.startswith("'@"):
        raise ValueError("C# source would end the PowerShell here-string")
    dll = dll_path(source, type_name, refs, cache_dir)
    d = (CACHE_DIR if cache_dir is None else cache_dir).rstrip("\\/")
    ref = (" -ReferencedAssemblies " + ",".join(_q(r) for r in refs)) if refs else ""
    return (
        f"# BCCS {type_name} {source_hash(source, type_name, refs)}\n"
        "& {\n"
        "  $ErrorActionPreference = 'Stop'\n"
        f"  $dll = {_q(dll)}\n"
        f"  if ({_q(type_name)} -as [type]) {{ return }}\n"
        "  try {\n"
        "    if (-not (Test-Path -LiteralPath $dll)) {\n"
        f"      $dir = {_q(d)}\n"
        "      if (-not (Test-Path -LiteralPath $dir)) {\n"
        "        New-Item -ItemType Directory -Force -Path $dir | Out-Null\n"
        "        if (Get-Command icacls -ErrorAction SilentlyContinue) "
        "{ $null = icacls $dir /grant '*S-1-5-32-545:(OI)(CI)M' }\n"
        "      }\n"
        "      $src = @'\n" + source.rstrip("\n") + "\n'@\n"
        "      $id = [guid]::NewGuid().ToString('N')\n"
        "      $build = $dll + '.' + $id + '.build.dll'\n"
        "      $stage = $dll + '.' + $id + '.stage.dll'\n"
        f"      Add-Type -TypeDefinition $src{ref} -OutputAssembly $build\n"
        "      Copy-Item -LiteralPath $build -Destination $stage\n"
        "      try { Move-Item -LiteralPath $stage -Destination $dll -ErrorAction Stop }\n"
        "      catch { if (-not (Test-Path -LiteralPath $dll)) { throw } }\n"
        "      Remove-Item -LiteralPath $stage, $build -Force "
        "-ErrorAction SilentlyContinue\n"
        "    }\n"
        f"    if (-not ({_q(type_name)} -as [type])) {{ Add-Type -Path $dll }}\n"
        "  } catch {\n"
        f"    throw ('BCCS {type_name}: ' + "
        "(([string]$_.Exception.Message) -replace '\\s+', ' '))\n"
        "  }\n"
        "}\n"
        f"# END BCCS {type_name}\n")
