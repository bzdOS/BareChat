#!/usr/bin/env python3

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_GEN_DESIGN_ICONS
# purpose: Generate the Dart paths of the design's icons from
#   schema/design_icons.xml.
# intent: The application draws the design's own icons without an SVG library:
#   every shape is turned into Path calls at build time.
# context: usage is gen_design_icons.py [--xml PATH] [--out PATH] [--check].
#   --check writes nothing: exit 1 when the committed output differs from what
#   would be generated, 0 when equal. An element, attribute or path command
#   the generator does not know is an error, nothing is skipped.
# END_GEN_DESIGN_ICONS

import argparse
import os
import re
import sys
import xml.etree.ElementTree as ET

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DEFAULT_XML = os.path.join(ROOT, "schema", "design_icons.xml")
DEFAULT_OUT = os.path.join(ROOT, "lib", "barechat", "generated", "design_icons.g.dart")

NUMBER = re.compile(r"[\s,]*([-+]?(?:\d*\.\d+|\d+\.?)(?:[eE][-+]?\d+)?)")
FLAG = re.compile(r"[\s,]*([01])")
COMMAND = re.compile(r"[\s,]*([A-Za-z])")


def num(value):
    text = ("%.3f" % float(value)).rstrip("0").rstrip(".")
    return "0" if text in ("-0", "") else text


# START_PATH_CALLS
# purpose: The Path calls of one SVG path data string, in absolute coordinates.
# input: d: str — the value of a d attribute.
# output: list[str] — cascade sections such as "..moveTo(1, 2)".
# sideEffects: raises ValueError on a command or a number it cannot read.
def path_calls(d):
    out = []
    pos = 0
    x = y = startx = starty = 0.0
    last_cubic = None
    command = None

    def take(pattern=NUMBER):
        nonlocal pos
        m = pattern.match(d, pos)
        if not m:
            raise ValueError("unreadable path data at %d in %r" % (pos, d))
        pos = m.end()
        return float(m.group(1))

    while d[pos:].strip(" ,"):
        m = COMMAND.match(d, pos)
        if m:
            command = m.group(1)
            pos = m.end()
        elif command is None or command in "Zz":
            raise ValueError("path data without a command: %r" % d)
        rel = command.islower()
        c = command.upper()
        ox, oy = (x, y) if rel else (0.0, 0.0)
        cubic = None
        if c == "M":
            x, y = ox + take(), oy + take()
            startx, starty = x, y
            out.append("..moveTo(%s, %s)" % (num(x), num(y)))
            # further pairs after a moveto are linetos
            command = "l" if rel else "L"
        elif c in "LHV":
            if c == "L":
                x, y = ox + take(), oy + take()
            elif c == "H":
                x = ox + take()
            else:
                y = oy + take()
            out.append("..lineTo(%s, %s)" % (num(x), num(y)))
        elif c in "CS":
            if c == "C":
                x1, y1 = ox + take(), oy + take()
            elif last_cubic:
                x1, y1 = 2 * x - last_cubic[0], 2 * y - last_cubic[1]
            else:
                x1, y1 = x, y
            x2, y2 = ox + take(), oy + take()
            x, y = ox + take(), oy + take()
            cubic = (x2, y2)
            out.append("..cubicTo(%s)" % ", ".join(map(num, (x1, y1, x2, y2, x, y))))
        elif c == "A":
            rx, ry, turn = take(), take(), take()
            large, sweep = take(FLAG), take(FLAG)
            x, y = ox + take(), oy + take()
            out.append(
                "..arcToPoint(const Offset(%s, %s), radius: const Radius.elliptical(%s, %s), "
                "rotation: %s, largeArc: %s, clockwise: %s)"
                % (num(x), num(y), num(rx), num(ry), num(turn),
                   "true" if large else "false", "true" if sweep else "false"))
        elif c == "Z":
            x, y = startx, starty
            out.append("..close()")
        else:
            raise ValueError("unknown path command %r in %r" % (command, d))
        last_cubic = cubic
    return out
# END_PATH_CALLS


ATTRS = {
    "path": ({"d"}, set()),
    "rect": ({"x", "y", "width", "height"}, {"rx"}),
    "circle": ({"cx", "cy", "r"}, set()),
    "ellipse": ({"cx", "cy", "rx", "ry"}, set()),
}
PAINT = {"fill", "stroke"}


def shape_calls(el):
    if el.tag not in ATTRS:
        raise ValueError("unknown element %r" % el.tag)
    need, may = ATTRS[el.tag]
    have = set(el.attrib) - PAINT
    if not need <= have or not have <= need | may:
        raise ValueError("%s: unexpected attributes %s" % (el.tag, sorted(el.attrib)))
    a = el.attrib
    if el.tag == "path":
        return path_calls(a["d"])
    if el.tag == "rect":
        box = "Rect.fromLTWH(%s)" % ", ".join(num(a[k]) for k in ("x", "y", "width", "height"))
        if "rx" in a:
            return ["..addRRect(RRect.fromRectAndRadius(const %s, const Radius.circular(%s)))"
                    % (box, num(a["rx"]))]
        return ["..addRect(const %s)" % box]
    rx = float(a["r"] if el.tag == "circle" else a["rx"])
    ry = float(a["r"] if el.tag == "circle" else a["ry"])
    box = (float(a["cx"]) - rx, float(a["cy"]) - ry, 2 * rx, 2 * ry)
    return ["..addOval(const Rect.fromLTWH(%s))" % ", ".join(map(num, box))]


def filled(el):
    paint = {k: el.attrib[k] for k in PAINT & set(el.attrib)}
    if not paint:
        return False
    if paint != {"fill": "currentColor", "stroke": "none"}:
        raise ValueError("unknown paint %s" % paint)
    return True


def generate(xml):
    root = ET.parse(xml).getroot()
    out = [
        "// GENERATED — do not edit, run python3 scripts/gen_design_icons.py\n"
        "// Source: schema/design_icons.xml\n\n"
        "import 'dart:ui';\n\n"
        "/// One icon of the design on its grid: outlines and solid parts.\n"
        "class BCGlyph {\n"
        "  final String name;\n"
        "  final Path Function() stroke;\n"
        "  final Path Function()? fill;\n"
        "\n"
        "  /// Turned over under right-to-left: the icon points along the text.\n"
        "  final bool mirrored;\n"
        "  const BCGlyph(this.name, this.stroke, [this.fill, this.mirrored = false]);\n"
        "}\n\n"
    ]
    names, functions, mirrored = [], [], set()
    for icon in root.findall("icon"):
        name = icon.get("name", "")
        if not re.fullmatch(r"[a-z][A-Za-z0-9]*", name) or name in names:
            raise ValueError("bad or repeated icon name %r" % name)
        names.append(name)
        if icon.get("mirror") == "true":
            mirrored.add(name)
        parts = {False: [], True: []}
        for el in icon:
            parts[filled(el)] += shape_calls(el)
        for is_fill, suffix in ((False, "Stroke"), (True, "Fill")):
            if parts[is_fill] or not is_fill:
                functions.append("Path _%s%s() => Path()%s;\n\n" % (
                    name, suffix, "".join("\n  " + c for c in parts[is_fill])))
    out.append("abstract final class BCIcons {\n")
    out.append("  /// The stroke width on the grid.\n")
    out.append("  static const double strokeWidth = %s;\n" % num(root.get("stroke")))
    out.append("  static const double grid = %s;\n\n" % num(root.get("grid")))
    for name in names:
        has_fill = any("Path _%sFill()" % name in f for f in functions)
        args = ["'%s'" % name, "_%sStroke" % name]
        if has_fill or name in mirrored:
            args.append("_%sFill" % name if has_fill else "null")
        if name in mirrored:
            args.append("true")
        out.append("  static const %s = BCGlyph(%s);\n" % (name, ", ".join(args)))
    out.append("\n  static const List<BCGlyph> all = [\n")
    out += ["    %s,\n" % n for n in names]
    out.append("  ];\n}\n\n")
    out += functions
    return "".join(out).rstrip("\n") + "\n"


def main(argv):
    ap = argparse.ArgumentParser()
    ap.add_argument("--xml", default=DEFAULT_XML)
    ap.add_argument("--out", default=DEFAULT_OUT)
    ap.add_argument("--check", action="store_true")
    args = ap.parse_args(argv[1:])
    try:
        text = generate(args.xml)
    except (ValueError, ET.ParseError) as exc:
        print("gen_design_icons: %s" % exc, file=sys.stderr)
        return 1
    if args.check:
        try:
            with open(args.out, encoding="utf-8") as fh:
                current = fh.read()
        except OSError:
            current = None
        if current != text:
            print("gen_design_icons: %s differs from the data file, run "
                  "python3 scripts/gen_design_icons.py" % os.path.basename(args.out))
            return 1
        print("gen_design_icons: OK " + os.path.basename(args.out))
        return 0
    with open(args.out, "w", encoding="utf-8") as fh:
        fh.write(text)
    print("gen_design_icons: wrote " + args.out)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
