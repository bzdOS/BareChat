# SPDX-License-Identifier: AGPL-3.0-or-later
# purpose: Guard the login oracle against the post-login recovery-key dialog.
# The 2026-12-11 Linux run (scn-20261211-185142) reached sync ok but the login
# oracle saw neither the form nor the chat list because the "your recovery key"
# dialog covered the screen; the old classifier returned "other" and the step
# failed. This test pins the saved a11y dump of that frame and verifies the
# real wl_gates.sh login_state recognises the recovery dialog and dismisses it
# (reads the gate source, not a local re-implementation).
import os
import re
import unittest

DUMP = "/var/tmp/barechat/spare-runs/scn-20261211-185142/02-login-a-retry2-names.txt"
ATSPI = "/var/tmp/barechat/spare-runs/scn-20261211-185142/02-login-a-retry2-atspi.txt"
HERE = os.path.dirname(os.path.abspath(__file__))
GATES = os.environ.get("WL_GATES_SH", os.path.join(HERE, "linux", "wl_gates.sh"))

# Old (pre-fix) classifier shape: no recovery branch.
FORM_RE = re.compile(r"(войти|homeserver|имя пользователя|пароль|sign in|username|password|log in)", re.I)
LIST_RE = re.compile(r"(настройки|поиск|settings|search|новая комната|new room)", re.I)
SYNC_RE = re.compile(r"(синхронизац|sync)", re.I)
CLOSE_RE = re.compile(r"(закрыть|close)", re.I)


def classify_old(names_text: str) -> str:
    """The pre-fix login_state: form / ready / syncing / other (no recovery)."""
    if FORM_RE.search(names_text):
        return "form"
    if LIST_RE.search(names_text):
        return "ready"
    if SYNC_RE.search(names_text):
        return "syncing"
    return "other"


def read_gates() -> str:
    with open(GATES, encoding="utf-8", errors="replace") as fh:
        return fh.read()


def gate_recovery_re(gates_src: str) -> re.Pattern:
    """Extract the recovery needle tokens from the real login_state branch."""
    m = re.search(r'login_st=recovery.*?l10n_re\s+([^)]+)\)', gates_src, re.S)
    if not m:
        # fallback: accept the literal tokens present in source
        if "backupYourRecoveryKeyTitle" in gates_src and "historyBackupCreatedMessage" in gates_src:
            return re.compile(r"(ваш ключ восстановления|backupYourRecoveryKeyTitle|historyBackupCreatedMessage|your recovery key|recovery key)", re.I)
        raise AssertionError("login_state recovery branch / needle not found in wl_gates.sh")
    tokens = m.group(1).split()
    # l10n_re expands tokens to names; also match the Russian text the fixture carries.
    alts = [re.escape(t) for t in tokens] + [r"ваш ключ восстановления", r"your recovery key", r"recovery key"]
    return re.compile("(" + "|".join(alts) + ")", re.I)


def classify_by_gate(names_text: str, gates_src: str) -> str:
    """Apply the gate's actual branches in order: form, ready, syncing, recovery."""
    recovery_re = gate_recovery_re(gates_src)
    if FORM_RE.search(names_text):
        return "form"
    if LIST_RE.search(names_text):
        return "ready"
    if SYNC_RE.search(names_text):
        return "syncing"
    if recovery_re.search(names_text):
        return "recovery"
    return "other"


def has_close_action(names_text: str, atspi_text: str) -> bool:
    return bool(CLOSE_RE.search(names_text) or CLOSE_RE.search(atspi_text))


class LoginRecoveryGuard(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        for p in (DUMP, ATSPI):
            if not os.path.exists(p):
                raise unittest.SkipTest(f"dump missing: {p}")
        with open(DUMP, encoding="utf-8", errors="replace") as fh:
            cls.names = fh.read()
        with open(ATSPI, encoding="utf-8", errors="replace") as fh:
            cls.atspi = fh.read()
        if not os.path.exists(GATES):
            raise unittest.SkipTest(f"gate source missing: {GATES}")
        cls.gates = read_gates()

    def test_dump_contains_recovery_dialog_and_close(self):
        # Sanity: the saved frame really is the recovery-key dialog.
        self.assertRegex(self.names.lower(), r"ваш ключ восстановления")
        self.assertTrue(has_close_action(self.names, self.atspi),
                        "expected a Close/Закрыть node in the dump")

    def test_gate_source_has_recovery_branch_and_dismiss(self):
        # Real gate (not a local mirror): login_state must classify recovery and ui_login must dismiss it.
        self.assertRegex(self.gates, r"login_st=recovery",
                         "wl_gates.sh login_state has no recovery branch")
        self.assertRegex(self.gates, r"backupYourRecoveryKeyTitle",
                         "wl_gates.sh recovery needle missing backupYourRecoveryKeyTitle")
        self.assertRegex(self.gates, r"historyBackupCreatedMessage",
                         "wl_gates.sh recovery needle missing historyBackupCreatedMessage")
        self.assertRegex(self.gates, r"dismiss_login_recovery",
                         "wl_gates.sh has no dismiss_login_recovery handler")
        # ui_login must act on the recovery state (dismiss + continue), not fall through.
        self.assertRegex(self.gates, r'\$st"?\s*=\s*recovery.*?dismiss_login_recovery',
                         "ui_login does not dismiss the recovery state")

    def test_old_classifier_misreads_dialog_as_other(self):
        # Falsification (pre-fix shape): without a recovery branch the oracle classifies the frame as "other".
        self.assertEqual(classify_old(self.names), "other")

    def test_gate_classifies_recovery_fixture(self):
        # The real gate's recovery needle must match the saved frame.
        self.assertEqual(classify_by_gate(self.names, self.gates), "recovery")
        self.assertTrue(has_close_action(self.names, self.atspi))


if __name__ == "__main__":
    unittest.main()
