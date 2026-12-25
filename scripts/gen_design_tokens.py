#!/usr/bin/env python3

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_GEN_DESIGN_TOKENS
# purpose: Generate the Dart design tokens (colours for light and dark, font
#   families, type styles, radii and the BCPalette theme extension) from the
#   design-token data file.
# intent: The theme and the widgets take every colour, font, size and radius
#   from one data file, so the look is changed in one place and a stray hand-
#   written value shows up as a difference from the file.
# context: usage is gen_design_tokens.py [--xml PATH] [--xsd PATH] [--out PATH]
#   [--check]. The data file is validated against its XSD first; an invalid
#   file writes nothing. --check writes nothing either: it exits 1 when the
#   committed output differs from what would be generated, 0 when equal.
#   Output order follows the data file, so the result is deterministic.
# END_GEN_DESIGN_TOKENS

import argparse
import os
import re
import sys
import xml.etree.ElementTree as ET

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)

import check_schema_xsd  # noqa: E402

DEFAULT_XML = os.path.join(ROOT, "schema", "design_tokens.xml")
DEFAULT_XSD = os.path.join(ROOT, "schema", "design_tokens.xsd")
DEFAULT_OUT = os.path.join(
    ROOT, "lib", "barechat", "generated", "design_tokens.g.dart"
)

# REUSE-IgnoreStart
# Text the generator writes into its output, not this file's own licence line.
HEADER = (
    "// GENERATED — do not edit, run python3 scripts/gen_design_tokens.py\n"
    "//\n"
    "// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat\n"
    "//\n"
    "// SPDX-License-Identifier: AGPL-3.0-or-later\n"
    "\n"
    "import 'package:flutter/material.dart';\n"
)
# REUSE-IgnoreEnd


def cap(name):
    return name[0].upper() + name[1:]


# START_DART_COLOR
# purpose: Turn a #RRGGBB or rgba(r,g,b,a) value into a const Dart Color.
# input: value: str — a value already accepted by the XSD.
# output: str — Dart expression.
# END_DART_COLOR
def dart_color(value):
    if value.startswith("#"):
        return "Color(0xFF%s)" % value[1:].upper()
    m = re.fullmatch(r"rgba\((\d+),(\d+),(\d+),([0-9.]+)\)", value)
    r, g, b, a = m.groups()
    alpha = float(a)
    return "Color.fromRGBO(%s, %s, %s, %s)" % (r, g, b, repr(alpha))


def num(text):
    value = float(text)
    return repr(int(value)) + ".0" if value == int(value) else repr(value)


# START_GENERATE
# purpose: Validate the data file and build the Dart source.
# input: xml: str — data file; xsd: str — schema file.
# output: str — full text of the generated Dart file.
# sideEffects: runs xmllint; raises ValueError when the file is invalid.
# END_GENERATE
def generate(xml, xsd):
    code, line = check_schema_xsd.validate(xml, xsd)
    if code != 0:
        raise ValueError(line)
    root = ET.parse(xml).getroot()
    colors = [
        (c.get("id"), c.get("role"), c.get("light"), c.get("dark"))
        for c in root.find("colors")
    ]
    fonts = [
        (f.get("id"), f.get("family"), [(int(x.get("weight")), x.get("asset")) for x in f])
        for f in root.find("fonts")
    ]
    font_family = {fid: fam for fid, fam, _ in fonts}
    styles = list(root.find("typography"))
    radii = [(r.get("id"), r.get("value")) for r in root.find("radii")]

    out = [HEADER, "\n"]
    out.append("/// Design tokens, design system %s, from schema/design_tokens.xml.\n" % root.get("version"))
    out.append("abstract final class BCTokens {\n")
    out.append("  static const String version = '%s';\n\n" % root.get("version"))
    for name, light_dark in (("light", 2), ("dark", 3)):
        out.append("  /// Colours of the %s theme.\n" % name)
        out.append("  static const BCPalette %s = BCPalette(\n" % name)
        for c in colors:
            out.append("    %s: %s,\n" % (c[0], dart_color(c[light_dark])))
        out.append("  );\n\n")
    for fid, fam, _ in fonts:
        out.append("  static const String font%s = '%s';\n" % (cap(fid), fam))
    out.append("\n")
    for s in styles:
        sid = s.get("id")
        args = [
            "fontFamily: '%s'" % font_family[s.get("font")],
            "fontSize: %s" % num(s.get("size")),
            "fontWeight: FontWeight.w%s" % s.get("weight"),
        ]
        if s.get("letterSpacing") is not None:
            args.append("letterSpacing: %s" % num(s.get("letterSpacing")))
        if s.get("tabularFigures") == "true":
            args.append("fontFeatures: [FontFeature.tabularFigures()]")
        out.append("  static const TextStyle %s = TextStyle(%s);\n" % (sid, ", ".join(args)))
        out.append("  static const double size%s = %s;\n" % (cap(sid), num(s.get("size"))))
        if s.get("uppercase") == "true":
            out.append("  static const bool %sUppercase = true;\n" % sid)
    out.append("\n")
    for rid, value in radii:
        out.append("  static const double radius%s = %s;\n" % (cap(rid), num(value)))
    out.append("\n")
    for space in root.findall("spacing/space"):
        out.append("  static const double space%s = %s;\n" % (space.get("id"), num(space.get("value"))))
    hues = root.find("hues")
    for name, tint, ink in (("Light", "light", "lightInk"), ("Dark", "dark", "darkInk")):
        if hues is None:
            break
        out.append("\n  /// Avatar tints of people and the letter on each.\n")
        out.append("  static const List<(Color, Color)> hues%s = [\n" % name)
        for h in hues:
            out.append("    (%s, %s),\n" % (dart_color(h.get(tint)), dart_color(h.get(ink))))
        out.append("  ];\n")
    out.append("}\n\n")

    names = [c[0] for c in colors]
    out.append("/// Every colour of the design system for the current brightness.\n")
    out.append("@immutable\nclass BCPalette extends ThemeExtension<BCPalette> {\n")
    out.append("  const BCPalette({\n")
    for n in names:
        out.append("    required this.%s,\n" % n)
    out.append("  });\n\n")
    for n, role, _, _ in colors:
        out.append("  /// %s\n  final Color %s;\n\n" % (role, n))
    out.append("  /// The palette of the nearest [Theme]; the light tokens when it has none.\n")
    out.append("  static BCPalette of(BuildContext context) =>\n")
    out.append("      Theme.of(context).extension<BCPalette>() ?? BCTokens.light;\n\n")
    out.append("  @override\n  BCPalette copyWith({\n")
    for n in names:
        out.append("    Color? %s,\n" % n)
    out.append("  }) => BCPalette(\n")
    for n in names:
        out.append("    %s: %s ?? this.%s,\n" % (n, n, n))
    out.append("  );\n\n")
    out.append("  @override\n  bool operator ==(Object other) =>\n      identical(this, other) ||\n      (other is BCPalette")
    for n in names:
        out.append(" &&\n          other.%s == %s" % (n, n))
    out.append(");\n\n  @override\n  int get hashCode => Object.hashAll([\n")
    for n in names:
        out.append("    %s,\n" % n)
    out.append("  ]);\n\n")
    out.append("  @override\n  BCPalette lerp(ThemeExtension<BCPalette>? other, double t) {\n")
    out.append("    if (other is! BCPalette) return this;\n    return BCPalette(\n")
    for n in names:
        out.append("      %s: Color.lerp(%s, other.%s, t)!,\n" % (n, n, n))
    out.append("    );\n  }\n}\n")
    return "".join(out)


def main(argv):
    ap = argparse.ArgumentParser()
    ap.add_argument("--xml", default=DEFAULT_XML)
    ap.add_argument("--xsd", default=DEFAULT_XSD)
    ap.add_argument("--out", default=DEFAULT_OUT)
    ap.add_argument("--check", action="store_true")
    args = ap.parse_args(argv[1:])
    try:
        text = generate(args.xml, args.xsd)
    except ValueError as exc:
        print("gen_design_tokens: " + str(exc), file=sys.stderr)
        return 1
    if args.check:
        try:
            with open(args.out, encoding="utf-8") as fh:
                current = fh.read()
        except OSError:
            current = None
        if current != text:
            print("gen_design_tokens: %s differs from the data file, run "
                  "python3 scripts/gen_design_tokens.py" % os.path.basename(args.out))
            return 1
        print("gen_design_tokens: OK " + os.path.basename(args.out))
        return 0
    os.makedirs(os.path.dirname(args.out), exist_ok=True)
    with open(args.out, "w", encoding="utf-8") as fh:
        fh.write(text)
    print("gen_design_tokens: wrote " + args.out)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
