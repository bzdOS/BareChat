# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_TEST_GUEST_RESET_APP_MODULE
# MODULE: test_guest_reset_app.py
# purpose: Test guest_reset_app.py without a guest: the generated PowerShell
#   deletes only the named app paths and the one credential, the verdict
#   logic, and the host flow around the session-1 task.
# input: none (pytest)
# output: pass/fail
# sideEffects: none
# usedBy: [pytest]
# END_TEST_GUEST_RESET_APP_MODULE
import os
import re
import sys

import pytest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import guest_reset_app as R  # noqa: E402


# CONTRACT: PowerShell text -> list of what makes a delete broad
def broad_patterns(script):
    """Everything in a reset script that could delete more than the named
    app state; [] for a script that deletes only named paths."""
    bad = []
    if "*" in script:
        bad.append("wildcard")
    removes = re.findall(r"Remove-Item[^\n]*", script)
    for r in removes:
        if not re.match(r"Remove-Item -LiteralPath \$t -Recurse -Force", r):
            bad.append("delete of something but a listed target: " + r.strip())
    if re.search(r"\b(rd|rmdir|del|erase|rm)\b\s", script):
        bad.append("shell delete")
    # a Rep line only reports the resolved folders; it deletes nothing
    nonrep = "\n".join(ln for ln in script.splitlines()
                       if not ln.strip().startswith("Rep ("))
    if re.search(r"%APPDATA%|\$env:APPDATA|\$env:LOCALAPPDATA|\$env:USERPROFILE",
                 nonrep):
        bad.append("whole profile folder")
    if re.search(r"Remove-Item[^\n]*\$(docs|roam|support)\b", script):
        bad.append("delete of a whole base folder")
    return bad


def test_script_names_exactly_the_app_state():
    s = R.build_script()
    assert not re.findall(r"@[A-Z]+@", s.replace("@OUT@", ""))
    assert "@('barechat.db')" in s
    assert "@('shared_preferences.json', 'failed_sends', " in s
    assert "'flutter_secure_storage.dat')" in s
    assert "'Contributors to BareChat'" in s and "'BareChat'" in s
    assert "'barechat_VGhpcyBpcyB0aGUgcHJlZml4IGZv_'" in s
    assert "'.secure'" in s
    assert "cmdkey /delete:$t" in s
    assert "$cred = 'key_barechat_VGhpcyBpcyB0aGUgcHJlZml4IGZv_'" in s


def test_script_refuses_to_delete_while_the_app_runs():
    s = R.build_script()
    run = s.index("Get-Process -Name barechat")
    first_delete = s.index("Remove-Item")
    assert run < first_delete
    assert "nothing deleted" in s
    # the delete sits in the else branch of the running check
    assert s.index("} else {", run) < first_delete


def test_script_resolves_the_folders_of_the_user_it_runs_as():
    s = R.build_script()
    assert "[Environment]::GetFolderPath('MyDocuments')" in s
    assert "[Environment]::GetFolderPath('ApplicationData')" in s


def test_script_deletes_nothing_broad():
    assert broad_patterns(R.build_script()) == []


def test_the_broadness_check_catches_each_broad_variant():
    """The check must fail on a defect that is really there."""
    good = R.build_script()
    variants = {
        "wildcard item": good.replace("'failed_sends'", "'*'"),
        "whole docs": good.replace("Remove-Item -LiteralPath $t",
                                   "Remove-Item -LiteralPath $docs"),
        "whole roaming": good.replace("Remove-Item -LiteralPath $t -Recurse",
                                      "Remove-Item -Path $env:APPDATA -Recurse"),
        "second delete": good + "\nRemove-Item -LiteralPath $support -Recurse -Force\n",
        "shell delete": good + "\nrd /s /q C:\\x\n",
    }
    for name, script in variants.items():
        assert broad_patterns(script), name


def test_credentials_are_parsed_from_the_listing_and_each_deleted_by_listed_target():
    s = R.build_script()
    # every listed target is collected, not one fixed name
    assert "cmdkey /list 2>&1" in s
    assert "foreach ($ln in" in s
    assert "StartsWith($cred" in s
    # delete by the exact listed target, output kept for the failure text
    assert "cmdkey /delete:$t" in s
    assert "cmdkey /delete:$cred" not in s
    assert "cmdkey /list:$cred" not in s
    # re-list and name what remains, with the delete output
    assert "credential still there after delete: ' + ($left.Count)" in s
    assert "$names" in s
    assert "$delOut" in s


def test_judge_ok_with_removed_items():
    ok, text = R.judge("session=1\nremoved=C:\\u\\Documents\\barechat.db\n"
                       "removed=credential key_x\nEND\n")
    assert ok and "removed 2 item(s)" in text and "barechat.db" in text


def test_judge_clean_state_is_ok():
    ok, text = R.judge("session=1\nEND\n")
    assert ok and "nothing to remove" in text


def test_judge_failed_delete_fails_with_the_reason():
    ok, text = R.judge("session=1\nremoved=a\nfailed=could not delete b: busy\nEND\n")
    assert not ok and "could not delete b: busy" in text


def test_judge_running_app_fails():
    ok, text = R.judge("session=1\nfailed=barechat is still running (1 "
                       "process(es)), nothing deleted\nEND\n")
    assert not ok and "still running" in text


def test_judge_unfinished_exception_and_wrong_session_fail():
    assert not R.judge("session=1\nremoved=a\n")[0]
    assert "raised" in R.judge("session=1\nEXCEPTION: boom\nEND\n")[1]
    assert not R.judge("session=0\nEND\n")[0]


def _run_main(monkeypatch, capsys, report):
    sent = {}

    def session_report(start_ps, out, script, blob=None):
        sent.update(start=start_ps, out=out, script=script, blob=blob)
        if isinstance(report, Exception):
            raise report
        return report

    monkeypatch.setattr(R.G, "guest_tmp", lambda: "C:\\scratch")
    monkeypatch.setattr(R.G, "guest_mkdirs", lambda *a: None)
    monkeypatch.setattr(R.I, "session_report", session_report)
    monkeypatch.setattr(sys, "argv", ["guest_reset_app.py"])
    with pytest.raises(SystemExit) as exc:
        R.main()
    return exc.value.code, capsys.readouterr().out.strip(), sent


def test_main_runs_the_script_in_session_one_and_reports_ok(monkeypatch, capsys):
    code, out, sent = _run_main(monkeypatch, capsys,
                                "session=1\nremoved=C:\\u\\x\nEND\n")
    assert code == 0 and out.startswith("OK guest_reset_app: removed 1 item(s)")
    assert "$ru" in sent["start"] and "/IT" in sent["start"]
    body = sent["blob"].decode("utf-8-sig")
    assert "barechat.db" in body and broad_patterns(body) == []
    assert "@OUT@" not in body


def test_main_failed_reset_is_a_fail_line(monkeypatch, capsys):
    code, out, _ = _run_main(monkeypatch, capsys,
                             "session=1\nfailed=could not delete x\nEND\n")
    assert code == 1 and out == "FAIL guest_reset_app: could not delete x"


def test_main_guest_error_is_a_fail_line(monkeypatch, capsys):
    code, out, _ = _run_main(monkeypatch, capsys,
                             R.G.GuestError(R.G.NO_SESSION1_USER))
    assert code == 1 and out.startswith("FAIL guest_reset_app: no interactive")


REPORT_PATHS = ("paths=userprofile=C:\\ProfileDisk\\u docs=C:\\ProfileDisk\\u\\Documents "
                "roam=C:\\ProfileDisk\\u\\AppData\\Roaming\\")


def test_script_reports_the_resolved_paths():
    s = R.build_script()
    assert ("Rep ('paths=userprofile=' + $env:USERPROFILE + ' docs=' + $docs "
            "+ ' roam=' + $roam)") in s
    assert broad_patterns(s) == []


def test_judge_clean_state_names_the_resolved_paths():
    ok, text = R.judge("session=1\n" + REPORT_PATHS + "\nEND\n")
    assert ok and "nothing to remove" in text
    assert ("docs=C:\\ProfileDisk\\u\\Documents roam=C:\\ProfileDisk\\u\\AppData"
            "\\Roaming\\ profile=C:\\ProfileDisk\\u") in text


def test_judge_removed_items_also_name_the_paths():
    ok, text = R.judge("session=1\n" + REPORT_PATHS + "\nremoved=a\nEND\n")
    assert ok and "removed 1 item(s): a" in text and "profile=C:" in text
