#!/usr/bin/env python3

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_GEN_SCHEMA
# purpose: Generate the Dart constants for widget keys and semantics
#   identifiers from the project markup data file.
# intent: Tests, the UI and the stand drivers name a widget by one constant
#   instead of a string repeated by hand; the data file is the only source.
# context: usage is gen_schema.py [--xml PATH] [--xsd PATH] [--out PATH]
#   [--finders-out PATH] [--steps-dir DIR]. One run writes the keys file, the test finders
#   file and the scenario step tables (tool/scenario/generated, see generate_steps). The data file is validated first; an invalid file writes nothing.
#   Output order follows the data file, so the result is deterministic.
# END_GEN_SCHEMA

import argparse
import os
import sys
import xml.etree.ElementTree as ET

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)

import check_schema_xsd  # noqa: E402

DEFAULT_XML = os.path.join(ROOT, "schema", "barechat.xml")
DEFAULT_XSD = os.path.join(ROOT, "schema", "barechat.xsd")
DEFAULT_OUT = os.path.join(ROOT, "lib", "barechat", "ui", "generated", "keys.g.dart")

HEADER = (
    "// GENERATED — do not edit, run python3 scripts/gen_schema.py\n"
    "//\n"
    "// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat\n"
    "//\n"
    "// SPDX-License-Identifier: AGPL-3.0-or-later\n"
    "\n"
    "import 'package:flutter/foundation.dart' show ValueKey;\n"
)

FINDERS_HEADER = (
    "// GENERATED — do not edit, run python3 scripts/gen_schema.py\n"
    "//\n"
    "// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat\n"
    "//\n"
    "// SPDX-License-Identifier: AGPL-3.0-or-later\n"
    "\n"
    "import 'package:barechat/barechat/ui/generated/keys.g.dart';\n"
    "import 'package:flutter_test/flutter_test.dart';\n"
)

DEFAULT_FINDERS = os.path.join(ROOT, "test", "barechat", "support", "finders.g.dart")

DART_RESERVED = {
    "abstract", "as", "assert", "async", "await", "break", "case", "catch",
    "class", "const", "continue", "default", "do", "else", "enum", "extends",
    "false", "final", "finally", "for", "if", "in", "is", "new", "null",
    "rethrow", "return", "super", "switch", "this", "throw", "true", "try",
    "var", "void", "while", "with",
}


# START_CAMEL
# purpose: Turn a hyphenated identifier into lowerCamelCase or UpperCamelCase.
# input: ident: str — e.g. stay-signed-in; upper: bool.
# output: str — e.g. staySignedIn or StaySignedIn.
# END_CAMEL
def camel(ident, upper=False):
    parts = [p for p in ident.replace("_", "-").split("-") if p]
    out = "".join(p[:1].upper() + p[1:] for p in parts)
    if not upper:
        out = out[:1].lower() + out[1:]
        if out in DART_RESERVED:
            out += "_"
    elif out[:1].isdigit():
        out = "S" + out
    return out


def quote(value):
    return "'" + value.replace("\\", "\\\\").replace("'", "\\'").replace("$", "\\$") + "'"


# START_FIELD
# purpose: Format one static const field the way dart format would.
# input: name: str; expr: str — the initializer.
# output: str — one or two lines, no trailing newline.
# END_FIELD
def field(name, expr):
    line = "  static const %s = %s;" % (name, expr)
    if len(line) <= 80:
        return line
    return "  static const %s =\n      %s;" % (name, expr)


# START_GENERATE
# purpose: Build the Dart source text from the data file.
# input: xml: str — path of the validated data file.
# output: str — the Dart source.
# END_GENERATE
def generate(xml):
    root = ET.parse(xml).getroot()
    chunks = []
    for screen in root.findall("screen"):
        cls = camel(screen.get("id"), upper=True)
        widgets = screen.findall("widget")
        ids = [field(camel(w.get("id")), quote(w.get("semantics-id"))) for w in widgets]
        keys = [
            field(camel(w.get("id")), "ValueKey<String>(%s)" % quote(w.get("key")))
            for w in widgets
            if w.get("key")
        ]
        chunks.append(
            "abstract final class %sIds {\n%s\n}\n" % (cls, "\n".join(ids))
        )
        if keys:
            chunks.append(
                "abstract final class %sKeys {\n%s\n}\n" % (cls, "\n".join(keys))
            )
    return HEADER + "\n" + "\n".join(chunks)


# START_GETTER
# purpose: Format one static Finder getter the way dart format would.
# input: name: str; expr: str — the finder expression.
# output: str — one or two lines, no trailing newline.
# END_GETTER
def getter(name, expr):
    line = "  static Finder get %s => %s;" % (name, expr)
    if len(line) <= 80:
        return line
    return "  static Finder get %s =>\n      %s;" % (name, expr)


# START_GENERATE_FINDERS
# purpose: Build the Dart test finders source from the data file.
# input: xml: str — path of the validated data file.
# output: str — the Dart source; one Finders class per screen.
# END_GENERATE_FINDERS
def generate_finders(xml):
    root = ET.parse(xml).getroot()
    chunks = []
    for screen in root.findall("screen"):
        cls = camel(screen.get("id"), upper=True)
        lines = []
        for w in screen.findall("widget"):
            name = camel(w.get("id"))
            lines.append(
                getter(name, "find.bySemanticsIdentifier(%sIds.%s)" % (cls, name))
            )
            if w.get("key"):
                lines.append(
                    getter(
                        camel(w.get("id") + "-by-key"),
                        "find.byKey(%sKeys.%s)" % (cls, name),
                    )
                )
        chunks.append(
            "abstract final class %sFinders {\n%s\n}\n" % (cls, "\n".join(lines))
        )
    return FINDERS_HEADER + "\n" + "\n".join(chunks)


DEFAULT_STEPS_DIR = os.path.join(ROOT, "tool", "scenario", "generated")
STEP_COLUMNS = ("step", "action", "semantics-id", "assert", "l10n-key",
                "within-semantics-id", "wired")


# START_GENERATE_STEPS
# purpose: Build the scenario step tables, one TSV per scenario and platform.
# input: xml: str — path of the validated data file.
# output: dict file name -> text. Name is <scenario>.<platform>.g.tsv; the first line is
#   a GENERATED notice, the second the column names, then one line per step in file order.
#   wired is yes when a screen widget carries the step's semantics id (and its
#   within-semantics-id when it has one), else no: the runner must report such a
#   step as unwired, not guess it from a frame. Empty when the file has no scenario.
# END_GENERATE_STEPS
def generate_steps(xml):
    root = ET.parse(xml).getroot()
    wired_ids = {w.get("semantics-id") for s in root.findall("screen") for w in s.findall("widget")}
    out = {}
    for scn in root.findall("scenario"):
        by_platform = {}
        for st in scn.findall("step"):
            ids = [i for i in (st.get("semantics-id"), st.get("within-semantics-id")) if i]
            wired = "yes" if all(i in wired_ids for i in ids) else "no"
            row = [st.get("id"), st.get("action"), st.get("semantics-id") or "-",
                   st.get("assert") or "-", st.get("l10n-key") or "-",
                   st.get("within-semantics-id") or "-", wired]
            for p in st.get("platforms").split():
                by_platform.setdefault(p, []).append("\t".join(row))
        for p, rows in by_platform.items():
            out["%s.%s.g.tsv" % (scn.get("id"), p)] = (
                "# GENERATED — do not edit, run python3 scripts/gen_schema.py\n"
                + "\t".join(STEP_COLUMNS) + "\n" + "\n".join(rows) + "\n")
    return out


# START_MAIN
# purpose: Command-line entry.
# input: argv: list[str] — optional --xml, --xsd, --out.
# output: int — exit code.
# sideEffects: writes the output file.
# END_MAIN
def main(argv):
    ap = argparse.ArgumentParser()
    ap.add_argument("--xml", default=DEFAULT_XML)
    ap.add_argument("--xsd", default=DEFAULT_XSD)
    ap.add_argument("--out", default=DEFAULT_OUT)
    ap.add_argument("--finders-out", default=DEFAULT_FINDERS)
    ap.add_argument("--steps-dir", default=None,
                    help="directory for the scenario step tables (default tool/scenario/generated "
                         "when --xml and --out are the defaults; otherwise none are written)")
    args = ap.parse_args(argv[1:])
    steps_dir = args.steps_dir or (DEFAULT_STEPS_DIR if args.xml == DEFAULT_XML and args.out == DEFAULT_OUT else None)
    code, line = check_schema_xsd.validate(args.xml, args.xsd)
    if code != 0:
        print(line, file=sys.stderr)
        return 1
    for path, text in (
        (args.out, generate(args.xml)),
        (args.finders_out, generate_finders(args.xml)),
    ):
        os.makedirs(os.path.dirname(os.path.abspath(path)), exist_ok=True)
        with open(path, "w", encoding="utf-8") as fh:
            fh.write(text)
    if steps_dir:
        os.makedirs(steps_dir, exist_ok=True)
        for name, text in generate_steps(args.xml).items():
            with open(os.path.join(steps_dir, name), "w", encoding="utf-8") as fh:
                fh.write(text)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
