# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
# purpose: tests of scripts/check_ui_logic.py + tool/ui_logic_lint.dart on tiny Dart fixture trees (--root).
# intent: per finding class one positive (finding) and one negative (same construct outside the trigger: none);
#   baseline new / vanished -> rc 1, equal -> rc 0. The real Dart lint runs (dart run), nothing is mocked.
import json
import os
import sys

import pytest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import check_ui_logic as cul  # noqa: E402

BACKEND = """
abstract class MatrixBackend {
  Future<String?> sendFoo(String a);
  Future<String?> uploadBar(String a);
  Future<void> doOther();
}
"""

FILES = {
    "lib/barechat/domain/matrix_backend.dart": BACKEND,
    # matrix-error
    "lib/barechat/ui/me_pos.dart": "String f(String c) { if (c == 'M_FORBIDDEN') return 'x'; return ''; }\n",
    "lib/barechat/ui/me_neg.dart": "String g() { return 'M_forbidden' + 'XM_FORBIDDEN' + 'M_FORBIDDEN extra' + 'M_'; }\n",
    # retry-timer
    "lib/barechat/ui/rt_loop_pos.dart":
        "Future<void> loopy() async { for (var i = 0; i < 3; i++) { await Future.delayed(Duration(seconds: i)); } }\n",
    "lib/barechat/ui/rt_catch_pos.dart":
        "import 'dart:async';\nvoid c() { try { x(); } catch (e) { Timer(Duration(seconds: 1), () {}); } }\nvoid x() {}\n",
    "lib/barechat/ui/rt_periodic_pos.dart":
        "import 'dart:async';\nclass K { void reconnectNow() { Timer.periodic(Duration(seconds: 1), (t) {}); } }\n",
    "lib/barechat/ui/rt_neg.dart":
        "import 'dart:async';\nFuture<void> plain() async { await Future.delayed(Duration(seconds: 1));"
        " Timer(Duration(seconds: 1), () {}); }\nvoid x() {}\n",
    # list-order: only in the room-list/timeline files
    "lib/barechat/ui/chat_list.dart": "List<int> o(List<int> l) { l.sort(); return l; }\n",
    "lib/barechat/ui/other_view.dart": "List<int> o(List<int> l) { l.sort(); return l; }\n",
    "lib/barechat/domain/room_store.dart": "List<int> o(List<int> l) => l.sorted((a, b) => a - b);\n",
    # resend
    "lib/barechat/ui/rs_catch_pos.dart":
        "class S { dynamic b; Future<void> go() async { try { await b.doOther(); } catch (e) { await b.sendFoo('x'); } } }\n",
    "lib/barechat/ui/rs_fn_pos.dart":
        "class S { dynamic b; Future<void> resendIt() async { await b.uploadBar('x'); } }\n",
    "lib/barechat/ui/rs_neg.dart":
        "class S { dynamic b; Future<void> go() async { try { await b.sendFoo('x'); } catch (e) { await b.doOther(); } } }\n",
    # excluded: generated and ffi glue
    "lib/barechat/generated/gen.dart": "const a = 'M_FORBIDDEN';\n",
    "lib/barechat/ui/x.g.dart": "const a = 'M_FORBIDDEN';\n",
    "lib/barechat/backend/rust_sdk_backend.dart": "const a = 'M_FORBIDDEN';\n",
}


def write_tree(root, files):
    for rel, text in files.items():
        p = os.path.join(root, rel)
        os.makedirs(os.path.dirname(p), exist_ok=True)
        with open(p, "w") as fh:
            fh.write(text)


@pytest.fixture(scope="module")
def findings(tmp_path_factory):
    root = tmp_path_factory.mktemp("tree")
    write_tree(str(root), FILES)
    return str(root), cul.run_lint(str(root))


def by_file(fs, name):
    return [(f["class"], f["function"], f["needle"]) for f in fs if f["file"].endswith("/" + name)]


def test_matrix_error_positive(findings):
    assert by_file(findings[1], "me_pos.dart") == [("matrix-error", "f", "M_FORBIDDEN")]


def test_matrix_error_negative(findings):
    assert by_file(findings[1], "me_neg.dart") == []


def test_retry_timer_positive(findings):
    fs = findings[1]
    assert by_file(fs, "rt_loop_pos.dart") == [("retry-timer", "loopy", "Future.delayed")]
    assert by_file(fs, "rt_catch_pos.dart") == [("retry-timer", "c", "Timer")]
    assert by_file(fs, "rt_periodic_pos.dart") == [("retry-timer", "K.reconnectNow", "Timer.periodic")]


def test_retry_timer_negative(findings):
    assert by_file(findings[1], "rt_neg.dart") == []


def test_list_order_positive(findings):
    fs = findings[1]
    assert by_file(fs, "chat_list.dart") == [("list-order", "o", "sort")]
    assert by_file(fs, "room_store.dart") == [("list-order", "o", "sorted")]


def test_list_order_negative(findings):
    assert by_file(findings[1], "other_view.dart") == []


def test_resend_positive(findings):
    fs = findings[1]
    assert by_file(fs, "rs_catch_pos.dart") == [("resend", "S.go", "sendFoo")]
    assert by_file(fs, "rs_fn_pos.dart") == [("resend", "S.resendIt", "uploadBar")]


def test_resend_negative(findings):
    assert by_file(findings[1], "rs_neg.dart") == []


def test_excluded_files_not_scanned(findings):
    for n in ("gen.dart", "x.g.dart", "rust_sdk_backend.dart"):
        assert by_file(findings[1], n) == []


def test_send_names_derived_from_backend_ast(tmp_path):
    # a NEW send method added to the backend interface is covered without touching the lint
    files = dict(FILES)
    files["lib/barechat/domain/matrix_backend.dart"] = BACKEND.replace(
        "Future<void> doOther();", "Future<void> doOther(); Future<void> sendBrandNew();")
    files["lib/barechat/ui/rs_new.dart"] = \
        "class S { dynamic b; Future<void> go() async { try { x(); } catch (e) { await b.sendBrandNew(); } } void x() {} }\n"
    write_tree(str(tmp_path), files)
    fs = cul.run_lint(str(tmp_path))
    assert by_file(fs, "rs_new.dart") == [("resend", "S.go", "sendBrandNew")]


def run_cli(root, baseline, capsys, *extra):
    rc = cul.main(["--root", root, "--baseline", baseline, *extra])
    return rc, capsys.readouterr().out


def test_baseline_equal_new_vanished(tmp_path, capsys):
    root = tmp_path / "t"
    write_tree(str(root), {"lib/barechat/ui/a.dart": "String f() => 'M_FORBIDDEN';\n"})
    bl = str(tmp_path / "bl.json")
    rc, out = run_cli(str(root), bl, capsys, "--write-baseline")
    assert rc == 0
    # equal -> 0, last line is the one-line summary
    rc, out = run_cli(str(root), bl, capsys)
    assert rc == 0 and out.strip().splitlines()[-1].startswith("ui logic: OK")
    # a NEW finding (a second, different needle) -> 1
    write_tree(str(root), {"lib/barechat/ui/a.dart": "String f() => 'M_FORBIDDEN' + 'M_UNKNOWN';\n"})
    rc, out = run_cli(str(root), bl, capsys)
    assert rc == 1 and "new matrix-error" in out and "M_UNKNOWN" in out
    # a repeated identical finding is counted -> new
    write_tree(str(root), {"lib/barechat/ui/a.dart": "String f() => 'M_FORBIDDEN' + 'M_FORBIDDEN';\n"})
    rc, out = run_cli(str(root), bl, capsys)
    assert rc == 1 and "new matrix-error" in out
    # VANISHED baseline entry -> 1
    write_tree(str(root), {"lib/barechat/ui/a.dart": "String f() => 'ok';\n"})
    rc, out = run_cli(str(root), bl, capsys)
    assert rc == 1 and "no longer exists" in out and out.strip().splitlines()[-1].startswith("ui logic: RED")
    # line moves do not churn the baseline
    write_tree(str(root), {"lib/barechat/ui/a.dart": "\n\n\nString f() => 'M_FORBIDDEN';\n"})
    rc, out = run_cli(str(root), bl, capsys)
    assert rc == 0


def test_stats_output(tmp_path, capsys):
    write_tree(str(tmp_path / "t"), {"lib/barechat/ui/a.dart": "String f() => 'M_FORBIDDEN';\n"})
    rc, out = run_cli(str(tmp_path / "t"), str(tmp_path / "b.json"), capsys, "--write-baseline", "--stats")
    assert rc == 0 and "matrix-error" in out and "lib/barechat/ui/a.dart" in out


def test_lint_crash_is_not_a_pass(tmp_path, capsys):
    # no lib/barechat at all: the lint exits non-zero, the check must NOT report OK
    (tmp_path / "t").mkdir()
    rc, out = run_cli(str(tmp_path / "t"), str(tmp_path / "b.json"), capsys)
    assert rc == 2 and "OK" not in out
