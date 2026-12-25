#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_GUEST_ANSWER_MODULE
# MODULE: guest_answer.py
# purpose: Ask the Windows guest a question and tell "no answer" from "the answer has no such thing".
# rationale: 25.12 one empty or foreign reply to `sc qfailure QEMU-GA` was read as "the service has
#   no restart action" and the Windows line failed; the exit code had been dropped and the reply was
#   not logged. An answer counts only when the script ran to its end (exit 0, end mark as the last
#   line) and carries what was asked about; anything else is asked again.
# preconditions:
#   - the script only reads: it may run more than once
# usedBy: [guest_agent_restart.py, guest_pub_seed.py]
# END_GUEST_ANSWER_MODULE
import time

MARK = "END|"


class NoAnswer(Exception):
    pass


# CONTRACT: PowerShell script -> the script with the end mark after it; a failed cmdlet ends it
#   before the mark, a failed native command keeps its exit code
def marked(script):
    return ("$ErrorActionPreference = 'Stop'\n%s\n$c = $LASTEXITCODE\n'%s'\n"
            "if ($c) { exit $c }\n" % (script, MARK))


# START_ASK
# CONTRACT: (script, run(marked script) -> (rc, text), what is asked) -> the text before the end
#   mark, once the answer is complete and good(text) holds; NoAnswer after `tries` tries. Every
#   miss is logged with its exit code and the text itself.
def ask(script, run, what, good=lambda text: True, tries=3, pause=5, sleep=time.sleep, log=None):
    log = log or (lambda line: print(line, flush=True))   # a killed helper keeps what it learnt
    last = ""
    for n in range(1, tries + 1):
        try:
            rc, out = run(marked(script))
            lines = (out or "").rstrip().splitlines()
            body = "\n".join(lines[:-1])
            if rc == 0 and lines and lines[-1].strip() == MARK and good(body):
                return body
            last = "rc=%s text=%r" % (rc, (out or "")[:1500])
        except Exception as exc:
            last = "error: %s" % exc
        log("ANSWER guest: %s try %d/%d: %s" % (what, n, tries, last))
        if n < tries:
            sleep(pause)
    raise NoAnswer("no answer from the guest: %s, %d tries (%s)" % (what, tries, last[:80]))
# END_ASK
