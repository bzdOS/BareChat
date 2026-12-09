# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Tests for pkg_install_matrix.py. No docker: the container is injected.

The shell scripts the matrix sends into containers (ldd check, launch check,
removal check) are also run for real against a temporary directory with fake
`ldd` / `xvfb-run` commands, so the pass/fail logic is exercised, not read."""
import os
import stat
import subprocess
import sys

import pytest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import pkg_install_matrix as m  # noqa: E402


def test_matrix_file_is_complete():
    data = m.load_matrix(m.DEFAULT_MATRIX)
    ids = [t["id"] for t in data["targets"]]
    assert len(ids) == len(set(ids))
    images = {t["image"] for t in data["targets"]}
    assert images == {"debian:12", "debian:13", "ubuntu:22.04", "ubuntu:24.04", "fedora:41",
                      "fedora:42", "almalinux:9", "rockylinux:9", "opensuse/tumbleweed",
                      "opensuse/leap:15.6", "archlinux:latest"}
    for t in data["targets"]:
        for k in m.TARGET_FIELDS:
            assert t[k], (t["id"], k)
        assert t["format"] in m.KNOWN_FORMATS
        assert "{pkg}" in t["install"] and "{name}" in t["remove"]


def test_matrix_loader_rejects_incomplete_target(tmp_path):
    f = tmp_path / "bad.yaml"
    f.write_text("targets:\n  - {id: x, image: i, format: tar, install: a, remove: b, prepare: c}\n")
    with pytest.raises(ValueError) as e:
        m.load_matrix(str(f))
    assert "xvfb_pkg" in str(e.value) and "unknown format" in str(e.value)


class FakeContainer:
    """Scripted container: results keyed by the step's column order."""
    log = []
    plan = {}  # image -> {step_index: (rc, output)}

    def __init__(self, image, pkg_dir):
        self.image, self.n, self.stopped = image, 0, False
        self.scripts = []

    def start(self):
        FakeContainer.log.append((self.image, "start"))
        return True, ""

    def run(self, script, timeout):
        i = self.n
        self.n += 1
        FakeContainer.log.append((self.image, "step%d" % i))
        self.scripts.append(script)
        return FakeContainer.plan.get(self.image, {}).get(i, (0, "ok"))

    def stop(self):
        FakeContainer.log.append((self.image, "stop"))


def _pkgs(tmp_path):
    d = tmp_path / "pkgs"
    d.mkdir()
    for n in ("barechat_1_amd64.deb", "barechat_1_arm64.deb", "barechat-1-1.el9.x86_64.rpm",
              "barechat-1-1.suse.x86_64.rpm", "barechat-1-1.el9.aarch64.rpm", "barechat-1-1-x86_64.pkg.tar.zst"):
        (d / n).write_text("x")
    return str(d)


def _run(tmp_path, only, plan, extra=()):
    FakeContainer.log, FakeContainer.plan = [], plan
    work = tmp_path / "work"
    rc = m.main([_pkgs(tmp_path), str(work), "--only", only, *extra], make_container=FakeContainer)
    rows = [l.split("\t") for l in (work / "matrix.tsv").read_text().splitlines()]
    return rc, rows, work


def test_all_pass_step_order_and_tsv(tmp_path):
    rc, rows, work = _run(tmp_path, "debian-12,archlinux", {})
    assert rc == 0
    assert rows[0] == list(m.COLUMNS)
    assert [r[0] for r in rows[1:]] == ["debian-12", "archlinux"]
    for r in rows[1:]:
        assert r[1:5] == ["PASS"] * 4
    assert FakeContainer.log[:6] == [("debian:12", "start"), ("debian:12", "step0"), ("debian:12", "step1"),
                                     ("debian:12", "step2"), ("debian:12", "step3"), ("debian:12", "stop")]
    assert (work / "debian-12.log").exists() and (work / "archlinux.log").exists()


@pytest.mark.parametrize("step,col", [(0, 1), (1, 2), (2, 3), (3, 4)])
def test_one_failing_step_marks_only_its_column(tmp_path, step, col):
    rc, rows, _ = _run(tmp_path, "debian-12", {"debian:12": {step: (1, "boom line")}})
    assert rc != 0
    r = rows[1]
    if step == 0:  # failed install: everything after is skipped
        assert r[1:5] == ["FAIL", "SKIP", "SKIP", "SKIP"]
    else:
        for c in range(1, 5):
            assert r[c] == ("FAIL" if c == col else "PASS"), r
    assert "boom line" in r[6]


def test_ldd_not_found_lines_are_reported(tmp_path):
    out = "/usr/lib/barechat/lib/libx.so: \tlibfoo.so.1 => not found"
    rc, rows, work = _run(tmp_path, "fedora41", {"fedora:41": {1: (1, out)}})
    assert rc == 1 and rows[1][2] == "FAIL"
    assert "libfoo.so.1 => not found" in rows[1][6]
    assert "libfoo.so.1 => not found" in (work / "fedora41.log").read_text()


def test_package_picked_by_format_and_arch(tmp_path):
    seen = {}
    class C(FakeContainer):
        def run(self, script, timeout):
            seen.setdefault(self.image, script)
            return super().run(script, timeout)
    FakeContainer.log, FakeContainer.plan = [], {}
    m.main([_pkgs(tmp_path), str(tmp_path / "w"), "--only", "debian-12,almalinux-9,archlinux"], make_container=C)
    assert "/pkg/barechat_1_amd64.deb" in seen["debian:12"]
    assert "/pkg/barechat-1-1.el9.x86_64.rpm" in seen["almalinux:9"]
    assert "epel-release" in seen["almalinux:9"]
    assert "/pkg/barechat-1-1-x86_64.pkg.tar.zst" in seen["archlinux:latest"]


def test_rpm_flavor_chooses_the_package(tmp_path):
    data = m.load_matrix(m.DEFAULT_MATRIX)
    flavors = {t["id"]: t["package_flavor"] for t in data["targets"] if t["format"] == "rpm"}
    assert flavors["opensuse-tumbleweed"] == flavors["opensuse-leap-15.6"] == "suse"
    assert {flavors[i] for i in ("fedora41", "fedora42", "almalinux-9", "rockylinux-9")} == {"el"}
    seen = {}
    class C(FakeContainer):
        def run(self, script, timeout):
            seen.setdefault(self.image, script)
            return super().run(script, timeout)
    FakeContainer.log, FakeContainer.plan = [], {}
    m.main([_pkgs(tmp_path), str(tmp_path / "w"), "--only",
            "opensuse-tumbleweed,opensuse-leap-15.6,fedora41,rockylinux-9"], make_container=C)
    for img in ("opensuse/tumbleweed", "opensuse/leap:15.6"):
        assert "/pkg/barechat-1-1.suse.x86_64.rpm" in seen[img], seen[img]
    for img in ("fedora:41", "rockylinux:9"):
        assert "/pkg/barechat-1-1.el9.x86_64.rpm" in seen[img], seen[img]


def test_flavor_without_its_package_fails_even_if_other_flavor_exists(tmp_path):
    d = tmp_path / "only_el"
    d.mkdir()
    (d / "barechat-1-1.el9.x86_64.rpm").write_text("x")
    FakeContainer.log, FakeContainer.plan = [], {}
    rc = m.main([str(d), str(tmp_path / "w"), "--only", "opensuse-leap-15.6"], make_container=FakeContainer)
    assert rc == 1 and FakeContainer.log == []
    assert ".suse.x86_64.rpm" in (tmp_path / "w" / "matrix.tsv").read_text()


def test_rpm_target_needs_a_flavor(tmp_path):
    f = tmp_path / "bad.yaml"
    f.write_text("targets:\n  - {id: x, image: i, format: rpm, install: a, remove: b, prepare: c, xvfb_pkg: p}\n")
    with pytest.raises(ValueError) as e:
        m.load_matrix(str(f))
    assert "package_flavor" in str(e.value)


def test_matrix_yaml_has_no_ldd_ignore_of_its_own():
    assert "ldd_ignore" not in m.load_matrix(m.DEFAULT_MATRIX)


def test_ldd_ignore_comes_from_packages_yaml(tmp_path):
    pk = tmp_path / "packages.yaml"
    import yaml
    s = yaml.safe_load(open(m.DEFAULT_PACKAGES))
    s["filter"]["sonames"] = ["libsentinel.so", "libother.so"]
    pk.write_text(yaml.safe_dump(s))
    assert m.packaging(str(pk))[1] == ["libsentinel.so", "libother.so"]
    scripts = []
    class C(FakeContainer):
        def run(self, script, timeout):
            scripts.append(script)
            return 0, ""
    m.main([_pkgs(tmp_path), str(tmp_path / "w"), "--only", "debian-12", "--packages", str(pk)], make_container=C)
    assert "libsentinel\\.so|libother\\.so" in scripts[1]
    assert "libjvm" not in scripts[1]
    # and with the real schema the allow-list is its filter.sonames
    (tmp_path / "second").mkdir()
    scripts.clear()
    real = yaml.safe_load(open(m.DEFAULT_PACKAGES))["filter"]["sonames"]
    m.main([_pkgs(tmp_path / "second"), str(tmp_path / "w2"), "--only", "debian-12"], make_container=C)
    assert "|".join(x.replace(".", "\\.") for x in real) in scripts[1]


def test_missing_package_fails_install(tmp_path):
    d = tmp_path / "empty"
    d.mkdir()
    FakeContainer.log, FakeContainer.plan = [], {}
    rc = m.main([str(d), str(tmp_path / "w"), "--only", "debian-12"], make_container=FakeContainer)
    assert rc == 1 and FakeContainer.log == []


def test_unknown_only_id(tmp_path):
    assert m.main([_pkgs(tmp_path), str(tmp_path / "w"), "--only", "nope"], make_container=FakeContainer) == 64


def test_launch_seconds_reaches_the_launch_script(tmp_path):
    scripts = []
    class C(FakeContainer):
        def run(self, script, timeout):
            scripts.append(script)
            return 0, ""
    m.main([_pkgs(tmp_path), str(tmp_path / "w"), "--only", "debian-12", "--launch-seconds", "7"], make_container=C)
    assert "-lt 7 " in scripts[2] and "timeout 12 " in scripts[2]


# ---- the scripts themselves, run for real against fakes -----------------------

def _sh(script, cwd, path_dir):
    env = dict(os.environ, PATH=str(path_dir) + ":" + os.environ["PATH"])
    return subprocess.run(["sh", "-c", script], capture_output=True, text=True, cwd=cwd, env=env, timeout=60)


def _exe(p, text):
    p.write_text(text)
    p.chmod(p.stat().st_mode | stat.S_IXUSR)


def _tree(tmp_path, ldd_out):
    inst = tmp_path / "inst"
    (inst / "lib").mkdir(parents=True)
    (inst / "barechat").write_bytes(b"\x7fELF" + b"\0" * 20)
    (inst / "lib" / "libx.so").write_bytes(b"\x7fELF" + b"\0" * 20)
    (inst / "data.txt").write_text("not elf")
    fake = tmp_path / "fakebin"
    fake.mkdir()
    _exe(fake / "ldd", "#!/bin/sh\ncat <<'EOF'\n%s\nEOF\n" % ldd_out)
    return inst, fake


def test_ldd_script_detects_not_found(tmp_path):
    inst, fake = _tree(tmp_path, "\tlibc.so.6 => /lib/libc.so.6\n\tlibmissing.so.2 => not found")
    p = _sh(m.ldd_script(str(inst), ["libjvm.so"]), tmp_path, fake)
    assert p.returncode == 1
    assert "libmissing.so.2 => not found" in p.stdout and "libx.so" in p.stdout
    assert "checked 2 ELF" in p.stdout  # the text file is not counted


def test_ldd_script_passes_when_resolved_and_ignores_allowlisted(tmp_path):
    inst, fake = _tree(tmp_path, "\tlibc.so.6 => /lib/libc.so.6")
    assert _sh(m.ldd_script(str(inst), ["libjvm.so"]), tmp_path, fake).returncode == 0
    inst, fake = _tree(tmp_path / "b", "\tlibjvm.so => not found")
    assert _sh(m.ldd_script(str(inst), ["libjvm.so"]), tmp_path, fake).returncode == 0
    assert _sh(m.ldd_script(str(inst), []), tmp_path, fake).returncode == 1


def _xvfb(tmp_path, body):
    fake = tmp_path / "fakebin"
    fake.mkdir(exist_ok=True)
    # fake xvfb-run: drop "-a" and "timeout N", run the program
    _exe(fake / "xvfb-run", "#!/bin/sh\nshift 3\n%s\n" % body)
    return fake


def test_launch_alive_passes(tmp_path):
    app = tmp_path / "app"
    _exe(app, "#!/bin/sh\nsleep 30\n")
    p = _sh(m.launch_script(str(app), 2, "true"), tmp_path, _xvfb(tmp_path, 'exec "$@"'))
    assert p.returncode == 0, p.stdout + p.stderr
    assert "still alive" in p.stdout


def test_launch_early_exit_fails_with_code_and_stderr(tmp_path):
    app = tmp_path / "app"
    _exe(app, "#!/bin/sh\nfor i in $(seq 1 40); do echo \"err line $i\" >&2; done\nexit 3\n")
    p = _sh(m.launch_script(str(app), 4, "true"), tmp_path, _xvfb(tmp_path, 'exec "$@"'))
    assert p.returncode == 1
    assert "exit code 3" in p.stdout
    assert "err line 40" in p.stdout and "err line 11" in p.stdout and "err line 10" not in p.stdout


def test_launch_xvfb_install_failure_is_reported(tmp_path):
    app = tmp_path / "app"
    _exe(app, "#!/bin/sh\nsleep 30\n")
    p = _sh(m.launch_script(str(app), 2, "false"), tmp_path, _xvfb(tmp_path, 'exec "$@"'))
    assert p.returncode == 125 and "xvfb install failed" in p.stdout


def test_gone_script(tmp_path):
    d = tmp_path / "d"
    d.mkdir()
    b = tmp_path / "b"
    assert _sh(m.gone_script(str(d), str(b)), tmp_path, tmp_path).returncode == 1
    d.rmdir()
    assert _sh(m.gone_script(str(d), str(b)), tmp_path, tmp_path).returncode == 0
    b.symlink_to("/nonexistent")  # a dangling symlink is still a leftover
    assert _sh(m.gone_script(str(d), str(b)), tmp_path, tmp_path).returncode == 1


def test_verify_script(tmp_path):
    b, d = tmp_path / "bin", tmp_path / "x.desktop"
    assert _sh(m.verify_script(str(b), str(d)), tmp_path, tmp_path).returncode == 1
    _exe(b, "#!/bin/sh\n")
    assert _sh(m.verify_script(str(b), str(d)), tmp_path, tmp_path).returncode == 1
    d.write_text("x")
    assert _sh(m.verify_script(str(b), str(d)), tmp_path, tmp_path).returncode == 0
    b.chmod(0o644)
    assert _sh(m.verify_script(str(b), str(d)), tmp_path, tmp_path).returncode == 1


# ---- required dlopen sonames (in no ELF NEEDED entry, so ldd cannot see them) --

def test_required_dlopen_sonames_come_from_packages_yaml():
    import yaml
    rows = yaml.safe_load(open(m.DEFAULT_PACKAGES))["dlopen"]
    want = [r["soname"] for r in rows if r["need"] == "required"]
    assert "libEGL.so.1" in want and "libasound.so.2" not in want
    assert m.packaging(m.DEFAULT_PACKAGES)[3] == want


def test_ldd_step_script_carries_the_required_sonames(tmp_path):
    scripts = []
    class C(FakeContainer):
        def run(self, script, timeout):
            scripts.append(script)
            return 0, ""
    m.main([_pkgs(tmp_path), str(tmp_path / "w"), "--only", "debian-13"], make_container=C)
    assert "ldconfig -p | grep -qF -- libEGL.so.1" in scripts[1]
    assert "libasound.so.2" not in scripts[1]  # optional: not checked


def test_unresolved_dlopen_soname_fails_ldd_column_and_names_it(tmp_path):
    out = "dlopen soname libEGL.so.1 does not resolve (ldconfig -p)"
    rc, rows, _ = _run(tmp_path, "debian-13", {"debian:13": {1: (1, out)}})
    assert rc == 1 and rows[1][2] == "FAIL" and rows[1][1] == "PASS"
    assert "libEGL.so.1" in rows[1][6]


def _ldconfig(tmp_path, listing):
    fake = tmp_path / "fakebin"
    fake.mkdir(exist_ok=True)
    _exe(fake / "ldconfig", "#!/bin/sh\ncat <<'EOF'\n%s\nEOF\n" % listing)
    return fake


def test_dlopen_script_really_fails_when_ldconfig_lacks_the_soname(tmp_path):
    inst, fake = _tree(tmp_path, "\tlibc.so.6 => /lib/libc.so.6")
    _ldconfig(tmp_path, "\tlibEGL.so.1 (libc6,x86-64) => /usr/lib/x86_64-linux-gnu/libEGL.so.1")
    script = m.ldd_script(str(inst), [], ["libEGL.so.1"])
    assert _sh(script, tmp_path, fake).returncode == 0
    _ldconfig(tmp_path, "\tlibGL.so.1 (libc6,x86-64) => /usr/lib/libGL.so.1")
    p = _sh(script, tmp_path, fake)
    assert p.returncode == 1 and "dlopen soname libEGL.so.1 does not resolve" in p.stdout
