#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Install/launch/remove acceptance matrix for the native Linux packages.

Usage: pkg_install_matrix.py <pkg-dir> <work-dir> [--only id,...]
                             [--launch-seconds N] [--matrix FILE]
                             [--packages FILE]

For each target of linux/packaging/install_matrix.yaml, in a fresh
`docker run --rm` container with <pkg-dir> mounted read-only: install the
local package with the distro package manager, verify the install (ldd on every
ELF under /usr/lib/barechat, every `need: required` dlopen soname of packages.yaml in
`ldconfig -p`, /usr/bin/barechat, the .desktop file), launch the
app under xvfb-run and require it to stay alive, remove the package and check
the files are gone. An rpm target installs the rpm of its `package_flavor`
(el or suse). The ldd allow-list is packages.yaml `filter.sonames`. Writes <work-dir>/matrix.tsv and <work-dir>/<id>.log;
exit 0 only if every selected target passed.
"""
import argparse
import glob
import os
import shlex
import subprocess
import sys
import time

import yaml

KNOWN_FORMATS = ("deb", "rpm", "arch")
TARGET_FIELDS = ("id", "image", "format", "prepare", "install", "remove", "xvfb_pkg")
PKG_GLOBS = {
    "deb": "*_amd64.deb",
    "rpm": "*%s.x86_64.rpm",  # %s: the flavor's dist suffix, packages.yaml rpm_flavors
    "arch": "*-x86_64.pkg.tar.*",
}
XVFB_INSTALL = {
    "deb": "DEBIAN_FRONTEND=noninteractive apt-get install -y {p}",
    "rpm": None,  # chosen per target from the install command's manager
    "arch": "pacman -S --noconfirm {p}",
}
COLUMNS = ("id", "install", "ldd", "launch", "remove", "seconds", "note")
HERE = os.path.dirname(os.path.abspath(__file__))
DEFAULT_MATRIX = os.path.join(HERE, "..", "..", "linux", "packaging", "install_matrix.yaml")
DEFAULT_PACKAGES = os.path.join(HERE, "..", "..", "linux", "packaging", "packages.yaml")


def load_matrix(path):
    with open(path) as f:
        data = yaml.safe_load(f)
    problems = []
    for t in data.get("targets", []):
        for k in TARGET_FIELDS:
            if not t.get(k):
                problems.append("target %s: missing %s" % (t.get("id", "?"), k))
        if t.get("format") == "rpm" and not t.get("package_flavor"):
            problems.append("target %s: missing package_flavor" % t.get("id", "?"))
        if t.get("format") not in KNOWN_FORMATS:
            problems.append("target %s: unknown format %r" % (t.get("id"), t.get("format")))
    if problems:
        raise ValueError("; ".join(problems))
    return data


def pkg_glob(target, dists):
    """File glob of the package a target installs: by format, arch (x86_64
    only) and, for rpm, the flavor's dist suffix."""
    g = PKG_GLOBS[target["format"]]
    return g % dists[target["package_flavor"]] if target["format"] == "rpm" else g


def pick_package(pkg_dir, pattern):
    found = sorted(glob.glob(os.path.join(pkg_dir, pattern)))
    return os.path.basename(found[-1]) if found else None


def xvfb_install_cmd(target):
    pk = target["xvfb_pkg"]
    if target["format"] != "rpm":
        return XVFB_INSTALL[target["format"]].format(p=pk)
    mgr = target["install"].split()[0]
    return "zypper --non-interactive install --no-confirm " + pk if mgr == "zypper" else "dnf install -y " + pk


# Scripts are POSIX sh. Paths are parameters so the tests can run them locally.
def ldd_script(install_dir, ignore, dlopen_required=()):
    ign = "|".join(i.replace(".", r"\.") for i in ignore) or "^$"
    return (
        'bad=0; n=0\n'
        'for f in $(find %(d)s -type f); do\n'
        '  [ "$(head -c4 "$f" | od -An -c | tr -d " ")" = "177ELF" ] || continue\n'
        '  n=$((n+1))\n'
        '  ldd "$f" 2>&1 | grep "not found" | grep -Ev "%(ign)s" | sed "s|^|$f: |" > /tmp/ldd.out\n'
        '  if [ -s /tmp/ldd.out ]; then bad=1; cat /tmp/ldd.out; fi\n'
        'done\n'
        'echo "ldd checked $n ELF files"\n'
        + dlopen_lines(dlopen_required) +
        '[ "$n" -gt 0 ] || { echo "no ELF files under %(d)s"; exit 1; }\n'
        'exit $bad\n'
    ) % {"d": shlex.quote(install_dir), "ign": ign}


def dlopen_lines(sonames):
    """Every `need: required` dlopen soname must resolve in the container: it
    is in no ELF NEEDED entry, so ldd cannot see a missing one (libEGL.so.1)."""
    return "".join(
        'ldconfig -p | grep -qF -- %s || { echo "dlopen soname %s does not resolve (ldconfig -p)"; bad=1; }\n'
        % (shlex.quote(so), so) for so in sonames)


def verify_script(bin_path, desktop):
    return (
        '[ -x %(b)s ] || { echo "%(b)s missing or not executable"; exit 1; }\n'
        '[ -e %(d)s ] || { echo ".desktop file %(d)s missing"; exit 1; }\n'
    ) % {"b": shlex.quote(bin_path), "d": shlex.quote(desktop)}


def launch_script(bin_path, seconds, xvfb_install):
    return (
        'set -u\n'
        '%(xi)s || { echo "xvfb install failed"; exit 125; }\n'
        'export HOME="$(mktemp -d)"\n'
        'xvfb-run -a timeout %(t)d %(b)s > "$HOME/out.log" 2> "$HOME/err.log" &\n'
        'pid=$!\n'
        'i=0\n'
        'while [ "$i" -lt %(n)d ]; do\n'
        '  if ! kill -0 "$pid" 2>/dev/null; then\n'
        '    wait "$pid"; rc=$?\n'
        '    echo "exited after ${i}s (< %(n)d s) with exit code $rc"\n'
        '    echo "--- last 30 lines of stderr"; tail -n 30 "$HOME/err.log"\n'
        '    exit 1\n'
        '  fi\n'
        '  sleep 1; i=$((i+1))\n'
        'done\n'
        'kill -0 "$pid" 2>/dev/null || { wait "$pid"; echo "exited at the deadline, code $?"; tail -n 30 "$HOME/err.log"; exit 1; }\n'
        'echo "still alive after %(n)d s"\n'
        'kill "$pid" 2>/dev/null; exit 0\n'
    ) % {"xi": xvfb_install, "t": seconds + 5, "b": shlex.quote(bin_path), "n": seconds}


def gone_script(install_dir, bin_path):
    return (
        'r=0\n'
        'for p in %(d)s %(b)s; do\n'
        '  if [ -e "$p" ] || [ -L "$p" ]; then echo "$p still exists"; r=1; fi\n'
        'done\n'
        'exit $r\n'
    ) % {"d": shlex.quote(install_dir), "b": shlex.quote(bin_path)}


class DockerContainer:
    """One fresh `docker run --rm` container per target; exec per step."""

    def __init__(self, image, pkg_dir):
        self.image, self.pkg_dir, self.cid = image, pkg_dir, None

    def start(self):
        cmd = ["nice", "-n19", "ionice", "-c3", "docker", "run", "-d", "--rm", "--memory", "6g",
               "--cpus", "4", "-v", "%s:/pkg:ro" % os.path.abspath(self.pkg_dir),
               self.image, "sleep", "infinity"]
        p = subprocess.run(cmd, capture_output=True, text=True)
        if p.returncode:
            return False, p.stdout + p.stderr
        self.cid = p.stdout.strip()
        return True, ""

    def run(self, script, timeout):
        try:
            p = subprocess.run(["docker", "exec", self.cid, "sh", "-c", script],
                               capture_output=True, text=True, timeout=timeout)
            return p.returncode, p.stdout + p.stderr
        except subprocess.TimeoutExpired as e:
            return 124, "timeout after %ds\n%s" % (timeout, (e.stdout or b"").decode(errors="replace") if isinstance(e.stdout, bytes) else (e.stdout or ""))

    def stop(self):
        if self.cid:
            subprocess.run(["docker", "kill", self.cid], capture_output=True)


def packaging(packages_yaml):
    """(layout, ldd_ignore, {flavor: dist}, required dlopen sonames) from the schema."""
    with open(packages_yaml) as f:
        s = yaml.safe_load(f)
    lay = s["layout"]
    return ((lay["install_dir"], lay["bin_symlink"], lay["desktop"]["dest"]),
            list(s["filter"]["sonames"]),
            {k: v["dist"] for k, v in s["rpm_flavors"].items()},
            [r["soname"] for r in s["dlopen"] if r["need"] == "required"])


def run_target(t, pkg_dir, launch_seconds, ldd_ignore, lay, make_container, log, dists=None, dlopen_required=()):
    """Returns (row dict). Steps: install, ldd, launch, remove."""
    install_dir, bin_path, desktop = lay
    row = {"id": t["id"], "install": "SKIP", "ldd": "SKIP", "launch": "SKIP", "remove": "SKIP", "note": ""}
    t0 = time.time()
    notes = []
    pattern = pkg_glob(t, dists or {})
    fname = pick_package(pkg_dir, pattern)
    if not fname:
        row["install"] = "FAIL"
        row["note"] = "no %s package (%s) in pkg-dir" % (t["format"], pattern)
        row["seconds"] = 0
        return row
    c = make_container(t["image"], pkg_dir)
    ok, out = c.start()
    log.write("== start %s\n%s\n" % (t["image"], out))
    if not ok:
        row["install"] = "FAIL"
        row["note"] = "container start failed"
        row["seconds"] = int(time.time() - t0)
        return row

    def step(col, name, script, timeout):
        rc, o = c.run(script, timeout)
        log.write("== %s (%s) rc=%s\n%s\n" % (col, name, rc, o))
        log.flush()
        row[col] = "PASS" if rc == 0 else "FAIL"
        if rc != 0:
            tail = " | ".join([l for l in o.strip().splitlines() if l][-6:])
            notes.append("%s rc=%s: %s" % (col, rc, tail))
        return rc == 0, o

    try:
        pkg = "/pkg/" + fname
        inst = "%s && %s" % (t["prepare"], t["install"].format(pkg=pkg, name="barechat"))
        installed, _ = step("install", "prepare+install", inst, 1800)
        if installed:
            step("ldd", "verify+ldd+dlopen", verify_script(bin_path, desktop) + ldd_script(install_dir, ldd_ignore, dlopen_required), 600)
            step("launch", "launch", launch_script(bin_path, launch_seconds, xvfb_install_cmd(t)), launch_seconds + 1200)
            step("remove", "remove", "set -e\n%s\n%s" % (t["remove"].format(pkg=pkg, name="barechat"), gone_script(install_dir, bin_path)), 900)
    finally:
        c.stop()
    row["seconds"] = int(time.time() - t0)
    row["note"] = " ;; ".join(notes)
    return row


def main(argv=None, make_container=DockerContainer):
    ap = argparse.ArgumentParser()
    ap.add_argument("pkg_dir")
    ap.add_argument("work_dir")
    ap.add_argument("--only", default="")
    ap.add_argument("--launch-seconds", type=int, default=20)
    ap.add_argument("--matrix", default=DEFAULT_MATRIX)
    ap.add_argument("--packages", default=DEFAULT_PACKAGES)
    a = ap.parse_args(argv)
    data = load_matrix(a.matrix)
    lay, ignore, dists, dlopen_required = packaging(a.packages)
    targets = data["targets"]
    if a.only:
        want = [x for x in a.only.split(",") if x]
        known = {t["id"] for t in targets}
        unknown = [w for w in want if w not in known]
        if unknown:
            print("unknown target id(s): %s" % ",".join(unknown), file=sys.stderr)
            return 64
        targets = [t for t in targets if t["id"] in want]
    os.makedirs(a.work_dir, exist_ok=True)
    tsv = os.path.join(a.work_dir, "matrix.tsv")
    allok = True
    with open(tsv, "w") as out:
        out.write("\t".join(COLUMNS) + "\n")
        for t in targets:
            with open(os.path.join(a.work_dir, t["id"] + ".log"), "w") as log:
                row = run_target(t, a.pkg_dir, a.launch_seconds, ignore, lay, make_container, log, dists, dlopen_required)
            row.setdefault("seconds", 0)
            line = [str(row[c]).replace("\t", " ").replace("\n", " ") for c in COLUMNS]
            out.write("\t".join(line) + "\n")
            out.flush()
            print("\t".join(line))
            if any(row[c] != "PASS" for c in ("install", "ldd", "launch", "remove")):
                allok = False
    return 0 if allok else 1


if __name__ == "__main__":
    sys.exit(main())
