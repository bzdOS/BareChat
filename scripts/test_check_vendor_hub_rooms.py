#!/usr/bin/env python3

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_TEST_CHECK_VENDOR_HUB_ROOMS
# purpose: Fixture tests for check_vendor_hub_rooms.py: the gate must pass on a
#   copy that equals the pin and fail on every way it can stop equalling it.
# intent: A gate that only ever runs green proves nothing. Each test builds a
#   temporary repository with a pin and a vendor tree and changes exactly one
#   thing, so a pass here means the checker discriminates.
# context: Run: python3 scripts/test_check_vendor_hub_rooms.py
# END_TEST_CHECK_VENDOR_HUB_ROOMS

import contextlib
import hashlib
import io
import os
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import check_vendor_hub_rooms as chk  # noqa: E402

CRATE = "hub-rooms-0.1.0"


# purpose: Build a temporary repository with a pin and a vendor tree.
# input: files: dict path -> bytes, placed in the vendor dir and pinned;
#   extra_vendor: dict of files present in the vendor dir only;
#   extra_upstream: dict of files present in the upstream checkout only.
# output: (root, upstream, pinned_files) -- absolute paths and the pinned map.
# sideEffects: writes into a TemporaryDirectory kept alive by the caller.
def make_tree(d, files=None, extra_vendor=None, extra_upstream=None):
    files = files if files is not None else {"Cargo.toml": b"name = \"hub-rooms\"\n",
                                            "src/lib.rs": b"pub fn a() {}\n"}
    vendor = os.path.join(d, "native", "vendor", CRATE)
    upstream = os.path.join(d, "upstream")
    pinned = {}
    for rel, data in files.items():
        for base in (vendor, os.path.join(upstream, "crates", "hub-rooms")):
            full = os.path.join(base, rel)
            os.makedirs(os.path.dirname(full), exist_ok=True)
            with open(full, "wb") as fh:
                fh.write(data)
        pinned[rel] = hashlib.sha256(data).hexdigest()
    for rel, data in (extra_vendor or {}).items():
        full = os.path.join(vendor, rel)
        os.makedirs(os.path.dirname(full), exist_ok=True)
        with open(full, "wb") as fh:
            fh.write(data)
    for rel, data in (extra_upstream or {}).items():
        full = os.path.join(upstream, "crates", "hub-rooms", rel)
        os.makedirs(os.path.dirname(full), exist_ok=True)
        with open(full, "wb") as fh:
            fh.write(data)
    lines = ["# test pin", "crate hub-rooms 0.1.0", "source crates/hub-rooms",
             "tree " + "0" * 40]
    for rel in sorted(pinned):
        lines.append(f"file {pinned[rel]}  {rel}")
    pin = os.path.join(d, "native", "vendor", CRATE + ".sha256")
    with open(pin, "w", encoding="utf-8") as fh:
        fh.write("\n".join(lines) + "\n")
    return d, upstream, pinned


# purpose: Run the checker's main() and capture its output.
# input: argv: list of arguments after the program name.
# output: (exit code, printed text).
# sideEffects: prints nothing itself; the checker reads files only.
def run(argv):
    buf = io.StringIO()
    with contextlib.redirect_stdout(buf):
        rc = chk.main(["check_vendor_hub_rooms.py"] + argv)
    return rc, buf.getvalue()


class VendorHubRooms(unittest.TestCase):
    def test_matching_copy_passes(self):
        with tempfile.TemporaryDirectory() as d:
            make_tree(d)
            rc, out = run(["--root", d])
        self.assertEqual(rc, 0, out)
        self.assertIn("OK", out)

    def test_changed_byte_fails(self):
        with tempfile.TemporaryDirectory() as d:
            make_tree(d)
            path = os.path.join(d, "native", "vendor", CRATE, "src", "lib.rs")
            with open(path, "wb") as fh:
                fh.write(b"pub fn a() { }")  # one space
            rc, out = run(["--root", d])
        self.assertEqual(rc, 1)
        self.assertIn("src/lib.rs differs", out)

    def test_extra_vendor_file_fails(self):
        with tempfile.TemporaryDirectory() as d:
            make_tree(d, extra_vendor={"src/stray.rs": b"x"})
            rc, out = run(["--root", d])
        self.assertEqual(rc, 1)
        self.assertIn("unexpected src/stray.rs", out)

    def test_missing_vendor_file_fails(self):
        with tempfile.TemporaryDirectory() as d:
            make_tree(d)
            os.remove(os.path.join(d, "native", "vendor", CRATE, "src", "lib.rs"))
            rc, out = run(["--root", d])
        self.assertEqual(rc, 1)
        self.assertIn("missing src/lib.rs", out)

    def test_upstream_match_passes(self):
        with tempfile.TemporaryDirectory() as d:
            _, upstream, _ = make_tree(d)
            rc, out = run(["--root", d, "--upstream", upstream])
        self.assertEqual(rc, 0, out)
        self.assertIn("upstream verified", out)

    def test_upstream_drift_fails_even_when_vendor_matches(self):
        with tempfile.TemporaryDirectory() as d:
            _, upstream, _ = make_tree(d, extra_upstream={"src/new.rs": b"y"})
            rc, out = run(["--root", d, "--upstream", upstream])
        self.assertEqual(rc, 1)
        self.assertIn("upstream: unexpected src/new.rs", out)

    def test_upstream_required_but_absent_fails(self):
        with tempfile.TemporaryDirectory() as d:
            make_tree(d)
            os.environ["HUB_ROOMS_UPSTREAM_REQUIRED"] = "1"
            try:
                rc, out = run(["--root", d])
            finally:
                del os.environ["HUB_ROOMS_UPSTREAM_REQUIRED"]
        self.assertEqual(rc, 1)
        self.assertIn("required by HUB_ROOMS_UPSTREAM_REQUIRED", out)

    def test_malformed_pin_is_a_usage_error(self):
        with tempfile.TemporaryDirectory() as d:
            make_tree(d)
            pin = os.path.join(d, "native", "vendor", CRATE + ".sha256")
            with open(pin, "a", encoding="utf-8") as fh:
                fh.write("nonsense line\n")
            rc, out = run(["--root", d])
        self.assertEqual(rc, 2)
        self.assertIn("unrecognised line", out)


if __name__ == "__main__":
    unittest.main()
