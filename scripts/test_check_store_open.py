# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
import pathlib
import sys

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import check_store_open  # noqa: E402

ROOT = pathlib.Path(__file__).resolve().parent.parent


def test_the_tree_opens_stores_one_way():
    assert check_store_open.check(ROOT) == []


def test_another_way_is_found(tmp_path):
    lib = tmp_path / "lib"
    lib.mkdir()
    (lib / "a.dart").write_text(
        "// RustSdkBackend() in prose\n"
        "final a = RustSdkBackend();\n"
        "final b = (make ?? RustSdkBackend.new)();\n"
        "final c = x is RustSdkBackend;\n"
    )
    assert [f.split(":")[1] for f in check_store_open.check(tmp_path)] == ["2", "3"]


if __name__ == "__main__":
    import tempfile

    test_the_tree_opens_stores_one_way()
    with tempfile.TemporaryDirectory() as d:
        test_another_way_is_found(pathlib.Path(d))
    print("ok")
