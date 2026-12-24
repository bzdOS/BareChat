#!/usr/bin/env python3
"""Lint: the "not protected by end-to-end encryption" banner is drawn only from
a room confirmed plain, never from the state "unknown".

Reads lib/ Dart source with comments and strings blanked, and for every place
that uses `chatViewUnencryptedBannerText` collects the conditions it really
stands under: `if (...)` of a list element or a block, `? :`, and a final
variable or a getter of the same file that holds the condition. Checks:
  1. Those conditions, joined by `&&`, include `isConfirmedUnencrypted` and
     `!_unencryptedBannerDismissed`. A condition of a form not read here counts
     for nothing, so it is an error and never a pass.
  2. The banner is found somewhere.
  3. In ChatController, `isConfirmedUnencrypted` is `encryption ==
     RoomEncryption.plain`, and `encryption` answers `unknown` first while
     `encryptionKnown` is false.
Usage: check_unencrypted_banner_guard.py [repo_root]
Exit 1 with the offending places on a violation.
"""
import pathlib
import re
import sys

KEY = "chatViewUnencryptedBannerText"
PLAIN = re.compile(r"(?:\w+\.)?isConfirmedUnencrypted")
NOT_DISMISSED = "!_unencryptedBannerDismissed"
OPEN, CLOSE = "([{", ")]}"


def blank(text):
    """The source with comments and string contents replaced by spaces, the
    offsets kept. Code inside `${...}` of a string is blanked with it."""
    out = list(text)
    n = len(text)

    def wipe(a, b):
        for k in range(a, b):
            if out[k] != "\n":
                out[k] = " "

    def string(i):
        raw = i > 0 and text[i - 1] == "r"
        q = text[i] * 3 if text.startswith(text[i] * 3, i) else text[i]
        j = i + len(q)
        while j < n and not text.startswith(q, j):
            if not raw and text[j] == "\\":
                j += 2
            elif not raw and text.startswith("${", j):
                depth, j = 1, j + 2
                while j < n and depth:
                    if text[j] in "'\"":
                        j = string(j)
                        continue
                    depth += (text[j] == "{") - (text[j] == "}")
                    j += 1
            else:
                j += 1
        return j + len(q)

    i = 0
    while i < n:
        if text.startswith("//", i):
            j = text.find("\n", i)
            j = n if j < 0 else j
        elif text.startswith("/*", i):
            j = text.find("*/", i + 2)
            j = n if j < 0 else j + 2
        elif text[i] in "'\"":
            j = string(i)
        else:
            i += 1
            continue
        wipe(i, j)
        i = j
    return "".join(out)


def closing(code, i):
    """The offset of the bracket that closes the one at `i`."""
    depth = 0
    for j in range(i, len(code)):
        depth += (code[j] in OPEN) - (code[j] in CLOSE)
        if not depth:
            return j
    return len(code)


def segments(code, pos):
    """For every bracket level around `pos`, outermost first: the text of the
    element or statement that holds `pos`, as (offset, end) of that level."""
    # per level: its bracket, start of the current element, child brackets in it
    stack = [[-1, 0, []]]
    i = 0
    while i < pos:
        c = code[i]
        if c in OPEN:
            stack.append([i, i + 1, []])
        elif c in CLOSE and len(stack) > 1:
            opened = stack.pop()[0]
            stack[-1][2].append((opened, i))
            # a block ends its statement, unless an `else` goes on with it
            if c == "}" and re.match(r"\s*(?!else\b)[A-Za-z_@]", code[i + 1:]):
                stack[-1][1:] = [i + 1, []]
        elif c in ",;":
            stack[-1][1:] = [i + 1, []]
        i += 1
    ends = [frame[0] for frame in stack[1:]] + [pos]
    return [(start, end, children) for (_, start, children), end in zip(stack, ends)]


def level_conditions(code, start, end, children):
    """The conditions of one level: (start, end) spans of the source."""
    flat = list(code[start:end])
    for a, b in children:  # what is inside a child bracket is not this level's
        for k in range(a + 1, b):
            flat[k - start] = "_"
    flat = "".join(flat)
    base = 0
    for m in re.finditer(r"=>|(?<![=!<>+\-*/%&|^~?])=(?![=>])|\breturn\b|^\s*\w+\s*:", flat):
        base = max(base, m.end())
    found = []
    while True:
        m = re.compile(r"\s*(else\s+)?if\s*\(").match(flat, base)
        if not m:
            break
        stop = closing(code, start + m.end() - 1) - start
        rest = flat[stop + 1:]
        if not re.search(r"\belse\b", rest):
            found.append((start + m.end(), start + stop))
        base = stop + 1
        if re.search(r"\belse\b", rest):
            base = stop + 1 + list(re.finditer(r"\belse\b", rest))[-1].end()
    ternary, since = [], base
    for m in re.finditer(r"(?<!\?)\?(?![.?\[])|:", flat[base:]):
        at = base + m.start()
        if m.group() == "?":
            ternary.append((start + since, start + at))
        elif ternary:
            ternary.pop()  # past the `:`, the branch of the negation
        since = at + 1
    return found + ternary


def declared(code, name):
    """The expression a final variable or a getter of this file holds, or None
    when there is no such declaration or more than one."""
    found = [
        m.group(1)
        for m in re.finditer(
            rf"(?:\bfinal\s+(?:bool\s+)?|\bconst\s+(?:bool\s+)?|\bbool\s+get\s+){name}\s*(?:=>|=)([^;]*);", code)
    ]
    return found[0] if len(found) == 1 else None


def conjuncts(code, expr, seen=()):
    """The terms `expr` requires all of. A term under `||` is required by none."""
    expr = " ".join(expr.split())
    parts, depth, last = [], 0, 0
    for i, c in enumerate(expr):
        depth += (c in OPEN) - (c in CLOSE)
        if not depth and expr.startswith("||", i):
            return []
        if not depth and expr.startswith("&&", i):
            parts.append(expr[last:i])
            last = i + 2
    parts.append(expr[last:])
    if len(parts) > 1:
        return [t for p in parts for t in conjuncts(code, p, seen)]
    term = expr.strip()
    if term.startswith("(") and closing(term, 0) == len(term) - 1:
        return conjuncts(code, term[1:-1], seen)
    if term == "_unencryptedBannerDismissed" or PLAIN.fullmatch(term):
        return [term]
    if re.fullmatch(r"\w+", term) and term not in seen:
        held = declared(code, term)
        if held is not None:
            return conjuncts(code, held, (*seen, term))
    return [term.replace("! ", "!")]


def banner_sites(code):
    """(offset of the use, spans of the conditions it stands under)."""
    for m in re.finditer(rf"\b{KEY}\b", code):
        spans = []
        for start, end, children in segments(code, m.start()):
            spans += level_conditions(code, start, end, children)
        yield m.start(), spans


def check(root):
    bad, uses = [], 0
    for p in sorted((root / "lib").rglob("*.dart")):
        rel = p.relative_to(root).as_posix()
        if rel.startswith("lib/l10n/"):
            continue  # generated: defines the string, never draws the banner
        code = blank(p.read_text(encoding="utf-8"))
        for pos, spans in banner_sites(code):
            uses += 1
            terms = [t for a, b in spans for t in conjuncts(code, code[a:b])]
            if NOT_DISMISSED in terms and any(PLAIN.fullmatch(t) for t in terms):
                continue
            line = code.count("\n", 0, pos) + 1
            read = " && ".join(" ".join(code[a:b].split()) for a, b in spans) or "no condition read"
            bad.append(f"{rel}:{line}: banner not provably behind isConfirmedUnencrypted "
                       f"and {NOT_DISMISSED}: {read}")
    if not uses:
        bad.append(f"{KEY} is drawn nowhere in lib/: the guard has nothing to guard")

    ctl = (root / "lib/barechat/ui/chat_controller.dart").read_text(encoding="utf-8")
    g = re.search(r"bool get isConfirmedUnencrypted\s*=>\s*([^;]*);", ctl)
    if not g or " ".join(g.group(1).split()) != "encryption == RoomEncryption.plain":
        bad.append("chat_controller.dart: isConfirmedUnencrypted must be `encryption == RoomEncryption.plain`")
    e = re.search(r"RoomEncryption get encryption\s*=>\s*([^;]*);", ctl)
    if not e or not " ".join(e.group(1).split()).startswith("!encryptionKnown ? RoomEncryption.unknown"):
        bad.append("chat_controller.dart: `encryption` must answer unknown first while !encryptionKnown")
    return bad


def main():
    root = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else pathlib.Path(__file__).resolve().parent.parent)
    bad = check(root)
    if bad:
        print("\n".join(bad))
        sys.exit(1)
    print("unencrypted banner guard: ok")


if __name__ == "__main__":
    main()
