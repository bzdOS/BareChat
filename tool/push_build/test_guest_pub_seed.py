#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_TEST_GUEST_PUB_SEED
# purpose: Check guest_pub_seed with a fake guest and a temporary host cache: no guest is touched.
# intent: Covers: only hosted pub.dev packages of the lock count (sdk, path, git
#   and other hosts do not); nothing missing sends nothing; a missing package is
#   sent with its hosted-hashes file under cache-relative paths and nothing the
#   guest already has is sent; a package absent from the host cache is FAIL and
#   nothing is written; a package still absent after unpacking is FAIL; a guest
#   that cannot be listed is FAIL.
# context: Usage: python3 tool/push_build/test_guest_pub_seed.py; one summary line.
# END_TEST_GUEST_PUB_SEED
import io
import os
import sys
import tempfile
import zipfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
os.environ.setdefault("BC_GUEST_DOMAIN", "test-domain-never-used")
import guest_pub_seed as M  # noqa: E402

LOCK = """packages:
  args:
    dependency: transitive
    description:
      name: args
      sha256: "aa"
      url: "https://pub.dev"
    source: hosted
    version: "2.7.0"
  rfw:
    dependency: "direct main"
    description:
      name: rfw
      sha256: "bb"
      url: "https://pub.dev"
    source: hosted
    version: "2.0.0"
  flutter:
    dependency: "direct main"
    description: flutter
    source: sdk
    version: "0.0.0"
  barechat_core:
    dependency: "direct main"
    description:
      path: native
      relative: true
    source: path
    version: "0.1.0"
  other_host:
    dependency: transitive
    description:
      name: other_host
      sha256: "cc"
      url: "https://pub.example.org"
    source: hosted
    version: "1.0.0"
sdks:
  dart: ">=3.0.0 <4.0.0"
"""

passed = failed = 0


def chk(name, got, want):
    global passed, failed
    if got == want:
        passed += 1
    else:
        failed += 1
        print("FAIL %s: got %r want %r" % (name, got, want))


class Guest:
    """Fake run_encoded_ps / guest_write: a set of package dirs, unpacks written zips."""

    def __init__(self, have, list_rc=0, unpack=True, empty=0):
        self.empty = empty
        self.have = set(have)
        self.list_rc = list_rc
        self.unpack = unpack
        self.files = {}
        self.written = []

    def run(self, script, powershell, timeout, **kw):
        if script == M.A.marked(M.LIST_PS):
            if self.empty:
                self.empty -= 1
                return 0, ""
            return self.list_rc, "\r\n".join(sorted(self.have)) + "\r\nEND|\r\n"
        if self.unpack:
            for path, blob in self.files.items():
                with zipfile.ZipFile(io.BytesIO(blob)) as z:
                    for n in z.namelist():
                        if n.startswith(M.HOSTED + "/"):
                            self.have.add(n.split("/")[2])
            self.files.clear()
        return 0, ""

    def write(self, path, blob):
        self.written.append((path, zipfile.ZipFile(io.BytesIO(blob)).namelist()))
        self.files[path] = blob


def host_cache(pkgs):
    d = tempfile.mkdtemp(prefix="pubseed-")
    for p in pkgs:
        os.makedirs(os.path.join(d, M.HOSTED, p, "lib"))
        with open(os.path.join(d, M.HOSTED, p, "lib", "x.dart"), "w") as f:
            f.write("// %s\n" % p)
        os.makedirs(os.path.join(d, M.HASHES), exist_ok=True)
        with open(os.path.join(d, M.HASHES, p + ".sha256"), "w") as f:
            f.write("bb")
    return d


chk("lock: only hosted pub.dev packages", M.lock_hosted(LOCK), ["args-2.7.0", "rfw-2.0.0"])

g = Guest({"args-2.7.0", "rfw-2.0.0"})
ok, text = M.seed(LOCK, host_cache([]), run=g.run, write=g.write, tmp="C:\\t")
chk("nothing missing: OK", ok, True)
chk("nothing missing: nothing written", g.written, [])

g = Guest({"args-2.7.0"})
ok, text = M.seed(LOCK, host_cache(["args-2.7.0", "rfw-2.0.0"]), run=g.run, write=g.write, tmp="C:\\t")
chk("missing rfw: OK", ok, True)
chk("missing rfw: named", text, "seeded 1: rfw-2.0.0")
chk("missing rfw: one zip into the guest tmp", [p.startswith("C:\\t\\bc-pub-seed-") for p, _ in g.written], [True])
chk("missing rfw: package and its hash, cache-relative, nothing else",
    sorted(g.written[0][1]), ["hosted-hashes/pub.dev/rfw-2.0.0.sha256", "hosted/pub.dev/rfw-2.0.0/lib/x.dart"])

g = Guest({"args-2.7.0"})
ok, text = M.seed(LOCK, host_cache(["args-2.7.0"]), run=g.run, write=g.write, tmp="C:\\t")
chk("absent on the host: FAIL", (ok, text), (False, "not in the host pub cache: rfw-2.0.0"))
chk("absent on the host: nothing written", g.written, [])

g = Guest({"args-2.7.0"}, unpack=False)
ok, text = M.seed(LOCK, host_cache(["rfw-2.0.0"]), run=g.run, write=g.write, tmp="C:\\t")
chk("still absent after unpacking: FAIL", (ok, text.startswith("unpacking in the guest failed")), (False, True))

g = Guest({"args-2.7.0", "rfw-2.0.0"}, empty=1)
ok, text = M.seed(LOCK, host_cache([]), run=g.run, write=g.write, tmp="C:\\t", sleep=lambda s: None)
chk("empty listing, then the full one: nothing sent", (ok, g.written), (True, []))

g = Guest({"args-2.7.0"}, empty=3)
ok, text = M.seed(LOCK, host_cache(["rfw-2.0.0"]), run=g.run, write=g.write, tmp="C:\\t", sleep=lambda s: None)
chk("three empty listings: no answer, nothing sent", (ok, "no answer from the guest" in text, g.written), (False, True, []))

g = Guest(set(), list_rc=1)
ok, text = M.seed(LOCK, host_cache(["rfw-2.0.0"]), run=g.run, write=g.write, tmp="C:\\t", sleep=lambda s: None)
chk("guest cannot be listed: FAIL, nothing written", (ok, g.written), (False, []))

print("%d pass, %d fail" % (passed, failed))
sys.exit(1 if failed else 0)
