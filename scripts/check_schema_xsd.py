#!/usr/bin/env python3

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_CHECK_SCHEMA_XSD
# purpose: Validate the project markup data file against its XSD schema.
# intent: One command, one summary line, so a broken identifier, a dangling
#   reference or a bad stand prefix stops a build instead of surfacing later.
# context: usage is check_schema_xsd.py [xml] [xsd]; defaults are
#   schema/barechat.xml and schema/barechat.xsd next to this script's parent.
#   Exit 0 with "schema: OK <file>", exit 1 with "schema: FAIL <reason>".
# END_CHECK_SCHEMA_XSD

import os
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


# START_VALIDATE
# purpose: Run xmllint against the schema and reduce the result to one line.
# input: xml: str — data file; xsd: str — schema file.
# output: tuple[int, str] — exit code and the summary line.
# sideEffects: runs xmllint.
# END_VALIDATE
def validate(xml, xsd):
    for path in (xml, xsd):
        if not os.path.isfile(path):
            return 1, "schema: FAIL missing file " + os.path.basename(path)
    try:
        proc = subprocess.run(
            ["xmllint", "--noout", "--schema", xsd, xml],
            capture_output=True, text=True,
        )
    except OSError as exc:
        return 1, "schema: FAIL cannot run xmllint: " + str(exc)
    if proc.returncode == 0:
        return 0, "schema: OK " + os.path.basename(xml)
    lines = [ln.strip() for ln in proc.stderr.splitlines() if ln.strip()]
    reason = next((ln for ln in lines if "error" in ln.lower()), None)
    if reason is None:
        reason = lines[0] if lines else "xmllint exit %d" % proc.returncode
    return 1, "schema: FAIL " + " ".join(reason.split())


# START_MAIN
# purpose: Command-line entry.
# input: argv: list[str] — optional xml and xsd paths.
# output: int — process exit code.
# sideEffects: prints one line.
# END_MAIN
def main(argv):
    xml = argv[1] if len(argv) > 1 else os.path.join(ROOT, "schema", "barechat.xml")
    xsd = argv[2] if len(argv) > 2 else os.path.join(ROOT, "schema", "barechat.xsd")
    code, line = validate(xml, xsd)
    print(line)
    return code


if __name__ == "__main__":
    sys.exit(main(sys.argv))
