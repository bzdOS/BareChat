# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""guest_csharp: the preamble that compiles inline C# once and loads it by
path, and the guard that every guest script with C# goes through it.

The guard reads GENERATED script data (what the host would send), not the
source files. Real PowerShell (pwsh) runs the preamble where it is installed.
"""
import glob
import importlib
import os
import re
import shutil
import subprocess
import sys

import pytest

import guest_csharp as C

HERE = os.path.dirname(os.path.abspath(__file__))
CS = "public class Qa { public static int F() { return 3; } }"
CS2 = "public class Qa { public static int F() { return 4; } }"


# ---- the generated preamble -------------------------------------------------
def test_hash_names_the_dll_and_follows_every_input():
    p = C.dll_path(CS, "Qa")
    assert p == f"E:\\bc-guest\\cscache\\bccs-Qa-{C.source_hash(CS, 'Qa')}.dll"
    assert re.fullmatch(r"[0-9a-f]{16}", C.source_hash(CS, "Qa"))
    assert C.source_hash(CS, "Qa") == C.source_hash(CS, "Qa")
    assert len({C.source_hash(CS, "Qa"), C.source_hash(CS2, "Qa"),
                C.source_hash(CS, "Qb"), C.source_hash(CS, "Qa", ("Accessibility",))}) == 4


def test_cache_dir_is_on_e_never_c():
    assert C.CACHE_DIR.upper().startswith("E:\\")
    assert "C:" not in C.preamble(CS, "Qa").upper().replace("ICACLS", "")


def test_preamble_shape_temp_then_rename_and_load_by_path():
    t = C.preamble(CS, "Qa")
    dll = C.dll_path(CS, "Qa")
    assert f"$dll = '{dll}'" in t
    # compile goes to a unique temp name, never to the final name
    assert "-OutputAssembly $build" in t and "-OutputAssembly $dll" not in t
    assert ".build.dll'" in t and ".stage.dll'" in t and "NewGuid" in t
    # then ONE rename onto the final name, after the copy
    assert t.index("-OutputAssembly $build") < t.index("Copy-Item") \
        < t.index("Move-Item -LiteralPath $stage -Destination $dll")
    # present dll: compile is skipped, loaded by path
    assert t.index("Test-Path -LiteralPath $dll") < t.index("-OutputAssembly")
    assert "Add-Type -Path $dll" in t
    # loud failure carrying the reason, no second inline compile
    assert "throw ('BCCS Qa: '" in t
    assert t.count("-TypeDefinition") == 1
    assert t.startswith(f"# BCCS Qa {C.source_hash(CS, 'Qa')}\n")
    assert t.rstrip().endswith("# END BCCS Qa")


def test_references_are_compile_time_only():
    t = C.preamble(CS, "Qa", ("Accessibility",))
    assert "-ReferencedAssemblies 'Accessibility'" in t
    assert "-ReferencedAssemblies" not in C.preamble(CS, "Qa")


def test_source_ending_the_here_string_is_refused():
    with pytest.raises(ValueError):
        C.preamble("class A {}\n'@\nevil", "A")


def test_strip_removes_only_the_preambles():
    t = C.preamble(CS, "Qa")
    assert C.strip("a\n" + t + "b\n" + C.preamble(CS2, "Qa")) == "a\nb\n"
    assert "Add-Type" not in C.strip(t)


# ---- real PowerShell ----------------------------------------------------------
pwsh = shutil.which("pwsh")
needs_pwsh = pytest.mark.skipif(not pwsh, reason="no pwsh on this host")


def _run(tmp_path, source, type_name, call, name="s.ps1", refs=()):
    cache = str(tmp_path / "cache")
    ps = tmp_path / name
    ps.write_text(C.preamble(source, type_name, refs, cache_dir=cache) + call + "\n")
    return subprocess.run([pwsh, "-NoProfile", "-NonInteractive", "-File", str(ps)],
                          capture_output=True, text=True, timeout=240), cache


@needs_pwsh
def test_first_call_compiles_next_call_loads_by_path(tmp_path):
    r, cache = _run(tmp_path, CS, "Qa", "[Qa]::F()")
    assert r.stdout.strip() == "3", r.stdout + r.stderr
    dlls = sorted(os.listdir(cache))
    assert dlls == [os.path.basename(C.dll_path(CS, "Qa", cache_dir=cache))], dlls
    stamp = os.stat(os.path.join(cache, dlls[0])).st_mtime_ns
    # a NEW process: the dll is there, it is loaded, not rebuilt
    r, _ = _run(tmp_path, CS, "Qa", "[Qa]::F()")
    assert r.stdout.strip() == "3", r.stdout + r.stderr
    assert os.listdir(cache) == dlls
    assert os.stat(os.path.join(cache, dlls[0])).st_mtime_ns == stamp


@needs_pwsh
def test_changed_source_makes_a_new_dll_and_never_loads_the_stale_one(tmp_path):
    r, cache = _run(tmp_path, CS, "Qa", "[Qa]::F()")
    assert r.stdout.strip() == "3"
    r, _ = _run(tmp_path, CS2, "Qa", "[Qa]::F()")
    assert r.stdout.strip() == "4", r.stdout + r.stderr
    assert len(os.listdir(cache)) == 2


@needs_pwsh
def test_loaded_from_the_dll_not_compiled_in_process(tmp_path):
    # a dll made by one process, the file then handed to another: the second
    # process has no compiler step to run (Test-Path is true) and finds the type
    _run(tmp_path, CS, "Qa", "[Qa]::F()")
    r, cache = _run(tmp_path, CS, "Qa",
                    "[Qa].Assembly.Location -like '*bccs-Qa-*.dll'")
    assert r.stdout.strip() == "True", r.stdout + r.stderr


@needs_pwsh
def test_broken_source_fails_loudly_with_the_reason_and_leaves_no_dll(tmp_path):
    r, cache = _run(tmp_path, "public clas Qa { }", "Qa", "'NOT-REACHED'")
    assert "NOT-REACHED" not in r.stdout
    assert r.returncode != 0
    assert "BCCS Qa:" in r.stderr + r.stdout
    leftovers = [f for f in os.listdir(cache) if not f.endswith(".build.dll")]
    assert leftovers == []


@needs_pwsh
def test_unloadable_dll_fails_loudly_no_inline_fallback(tmp_path):
    _, cache = _run(tmp_path, CS, "Qa", "''")
    dll = C.dll_path(CS, "Qa", cache_dir=cache)
    with open(dll, "wb") as f:
        f.write(b"not an assembly")
    r, _ = _run(tmp_path, CS, "Qa", "'NOT-REACHED'")
    assert "NOT-REACHED" not in r.stdout
    assert r.returncode != 0 and "BCCS Qa:" in r.stderr + r.stdout
    assert open(dll, "rb").read() == b"not an assembly"   # nothing rebuilt behind our back


@needs_pwsh
def test_concurrent_first_calls_load_a_whole_dll(tmp_path):
    cache = str(tmp_path / "cache")
    ps = tmp_path / "c.ps1"
    ps.write_text(C.preamble(CS, "Qa", cache_dir=cache) + "[Qa]::F()\n")
    procs = [subprocess.Popen([pwsh, "-NoProfile", "-NonInteractive", "-File", str(ps)],
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
             for _ in range(4)]
    outs = [p.communicate(timeout=240) for p in procs]
    assert [o[0].strip() for o in outs] == ["3"] * 4, outs
    # one final dll, no temp leftovers
    assert os.listdir(cache) == [os.path.basename(C.dll_path(CS, "Qa", cache_dir=cache))]


# ---- the guard: every generated script with C# goes through the helper --------
INLINE = re.compile(r"Add-Type\s+(?!-AssemblyName\b|-Path\b)\S", re.I)
CSHARP_MARKERS = ("DllImport", "TypeDefinition", "public static class", "public class")


def inline_compile_left(script):
    """Lines of the script, preambles removed, that still compile C# or hold it."""
    rest = C.strip(script)
    bad = [m.group(0) for m in INLINE.finditer(rest)]
    bad += [m for m in CSHARP_MARKERS if m in rest]
    return bad


def _generated_scripts():
    import guest_input as I
    import guest_launch as L
    import preview_exit as PE
    import reaction_wire as RW
    import stand_media as M
    import uia_reader as U
    out = {
        "uia_reader.wake_script": U.wake_script(),
        "uia_reader.MSAA_SCRIPT": U.MSAA_SCRIPT,
        "guest_launch.LAUNCH": L.with_csharp(L.LAUNCH),
        "preview_exit.WRITER": PE.WRITER,
        "preview_exit.READER": PE.READER,
        "reaction_wire.GUEST_SCRIPT": RW.GUEST_SCRIPT,
        "stand_media.guest_gen_script": M.guest_gen_script("E:\\x\\f.bin", 10, 4),
    }
    for kind, kw in (("click", dict(x=1, y=2)), ("key", dict(keys=[(65, False)])),
                     ("type", dict(text="hi")), ("scroll", dict(x=1, y=2)),
                     ("close-foreign", {})):
        try:
            out["guest_input." + kind] = I.build_script(kind, **kw)
        except Exception as e:   # a kind whose arguments differ: say which
            pytest.fail(f"cannot build {kind}: {e}")
    return out


def test_every_generated_script_with_csharp_uses_the_helper():
    scripts = _generated_scripts()
    for name, s in scripts.items():
        assert "# BCCS " in s, f"{name}: carries no helper preamble"
        assert "@CSHARP@" not in s, f"{name}: placeholder not filled"
        assert inline_compile_left(s) == [], f"{name}: inline C# left: {inline_compile_left(s)}"


def test_no_module_constant_compiles_inline_outside_the_known_scripts():
    # any module-level script text of tool/windows that calls Add-Type for
    # more than an assembly name must be a script _generated_scripts() covers
    # (or hold a helper preamble itself)
    sys.path.insert(0, HERE)
    found = []
    for path in sorted(glob.glob(os.path.join(HERE, "*.py"))):
        mod = os.path.basename(path)[:-3]
        if mod.startswith("test_") or mod == "guest_csharp":
            continue
        try:
            m = importlib.import_module(mod)
        except Exception:
            continue    # not importable on this host: no constants to read
        for k, v in vars(m).items():
            if isinstance(v, str) and k.isupper() and "Add-Type" in v:
                if inline_compile_left(v):
                    found.append(f"{mod}.{k}")
    # LAUNCH holds the @CSHARP@ placeholder until with_csharp(), checked above
    found = [f for f in found if f not in ("guest_launch.LAUNCH",)]
    assert found == [], f"inline Add-Type in generated script constants: {found}"


# falsification of the guard, both directions
def test_guard_catches_an_inline_compile():
    inline = "$x = 1\nAdd-Type -TypeDefinition @'\npublic class Z {}\n'@\n"
    assert inline_compile_left(inline)
    assert inline_compile_left("Add-Type @'\npublic class Z {}\n'@\n")
    assert inline_compile_left("Add-Type $src\n")
    assert inline_compile_left("[DllImport(\"user32.dll\")] x")


def test_guard_passes_assembly_loads_and_preambles():
    assert inline_compile_left("Add-Type -AssemblyName System.Drawing\n") == []
    assert inline_compile_left("a\n" + C.preamble(CS, "Qa") + "[Qa]::F()\n") == []


def test_a_script_routed_around_the_helper_is_caught_in_a_generated_script():
    import uia_reader as U
    s = U.wake_script()
    assert inline_compile_left(s) == []
    # the pre-change shape: the C# inline again
    inlined = s.replace(C.preamble(U.WAKE_CS, "BcWake"),
                        "Add-Type @'\n" + U.WAKE_CS + "'@\n")
    assert inlined != s and inline_compile_left(inlined)
