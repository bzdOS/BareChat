#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_TYPING_CORE
# MODULE: typing_core.py
# purpose: The shared rules of typing into an app field and of choosing what to type, so no platform types blind
#   and no platform keeps its own copy of the derivation.
#   (1) adb_untypeable(text): why `adb shell input text` cannot type `text`, or None. `input text` sends each
#   character through the virtual keyboard's KeyCharacterMap (frameworks/base/cmds/input/Input.java ->
#   KeyCharacterMap.getEvents), which has no key event for a character outside it (Cyrillic, any non-ASCII):
#   it is dropped without an error. The words also go through the device's `sh -c` (adb joins the argv with
#   spaces), so ; & | < > ( ) $ ` \ ' " * ? [ ] { } ~ # ! ^ are shell syntax, % starts the %s of a space, and a
#   newline or tab splits or ends the command. Only letters, digits, space and . , : / @ + = _ - are typed.
#   (2) type_and_verify(dev, locate, text, label): clear the field, type, read the field back (a secret field is
#   never read back: it exposes no text) from a fresh
#   dump by the same locator and fail with "the text '<x>' is not in <label>" when it is not there.
#   (3) agent_query(lines, label_rx, name_rx): the search query of the agent row: the agent's own name, the
#   token after the label in the entry's visible name "<label>: <name> ..." (any locale, lines or one joined
#   line), never the localized label or the preview.
# API: adb_untypeable(text); check_typeable(text, label); type_and_verify(dev, locate, text, label, ...);
#   verify_landed(dev, locate, text, label, read_secs); last_edit(nodes); edit_holding(text);
#   agent_query(lines, label_rx, name_rx); class TypingFail(RuntimeError)
# input: dev with nodes() -> list of node dicts (text, desc), clear_field(node), type_text(str), wait_for(pred, secs).
# usedBy: tool/android_scenario/agent_steps.py, tool/android_scenario/scenario.py, tool/windows/stand_agent.py
# END_TYPING_CORE
import re

_TYPEABLE = re.compile(r"[A-Za-z0-9 ._,:/@+=-]*")


class TypingFail(RuntimeError):
    """The text could not be typed, or was typed and did not land in the field."""


def adb_untypeable(text):
    """None when `adb shell input text` types `text` exactly; else the reason (names the offending characters)."""
    bad = sorted({c for c in text if not _TYPEABLE.fullmatch(c)})
    if not bad:
        return None
    shown = " ".join(repr(c)[1:-1] for c in bad)
    non_ascii = [c for c in bad if ord(c) > 127]
    if non_ascii:
        return "characters outside ASCII (%s) are not typed by `adb shell input text`: they are dropped" % shown
    return "characters (%s) are shell syntax or special to `adb shell input text`: they are mangled" % shown


def check_typeable(text, label):
    why = adb_untypeable(text)
    if why:
        raise TypingFail("the text '%s' cannot be typed into %s: %s" % (text, label, why))


def _field_text(node):
    return (node["text"] or "") + "\n" + (node["desc"] or "")


def check_secret_typeable(text, label):
    """check_typeable for a secret: the refusal names the field and the characters, never the value."""
    why = adb_untypeable(text)
    if why:
        raise TypingFail("the secret cannot be typed into %s: %s" % (label, why))


def type_and_verify(dev, locate, text, label, secret=False, find_secs=15, read_secs=5):
    """Type `text` into the field `locate(nodes)` finds and prove it landed. The field is cleared first. A `secret`
    field is never read back (Flutter puts no text on an obscured field: the dump shows text="" before and after):
    the secret is only checked typeable (never named) and typed; the proof it landed is the sign-in that uses it."""
    if secret:
        check_secret_typeable(text, label)
    else:
        check_typeable(text, label)
    ns = dev.wait_for(lambda n: locate(n) is not None, find_secs)
    node = locate(ns)
    if node is None:
        raise TypingFail("%s not shown: nothing was typed" % label)
    dev.clear_field(node)
    dev.type_text(text)
    if not secret:
        verify_landed(dev, locate, text, label, read_secs)


def verify_landed(dev, locate, text, label, read_secs=5):
    """Read the field `locate(nodes)` finds back (waiting up to `read_secs`) and fail with "the text '<x>' is not in
    <label>" when it does not hold `text`. Never for an obscured field: it exposes no text."""
    def landed(n):
        f = locate(n)
        return f is not None and text in _field_text(f)

    dev.wait_for(landed, read_secs)
    if not landed(dev.nodes()):
        raise TypingFail("the text '%s' is not in %s" % (text, label))


def _edits(nodes):
    return [n for n in nodes if n["cls"].endswith("EditText")]


def last_edit(nodes):
    """The last input of the screen (the chat's message composer), or None."""
    e = _edits(nodes)
    return e[-1] if e else None


def edit_holding(text):
    """locate(nodes) -> the input that holds `text`, found by its content because a field is moved by the keyboard
    that opens when it is typed into."""
    def locate(nodes):
        return next((n for n in _edits(nodes) if text in _field_text(n)), None)
    return locate


def agent_query(lines, label_rx, name_rx):
    """The agent's own name from the visible name(s) of its chat-list entry, or None when no line starts with the
    label. `lines`: the entry's visible lines or name forms (any case; a form may hold line breaks); `label_rx`: an
    anchored regex of the localized label ('^(ai agent|ии-агент)\\b'); `name_rx`: the pattern of the names the
    scenario itself gives its agents (agent_core.agent_name_rx(run id): '<prefix>-<run id>'). The name is the
    token right after the label and its colon, whatever follows it on the same line: Android shows the lines of
    an entry apart, the Windows UIA name is ONE line 'label: name preview model id', the Linux AT-SPI name joins
    them too. 'ИИ-агент: agent-two-120037 stub-reply stub-free-b f6351b0f' -> 'agent-two-120037'. A label with
    no such name after it (the label alone, the add-a-key prompt) gives no name; when no line has a name the
    label itself is returned if some line is the label alone (the caller's typing check then decides whether it
    can be typed), else None."""
    names, bare = [], []
    for form in lines:
        for ln in re.split(r"\r?\n", form):
            ln = ln.strip()
            m = re.search(label_rx, ln, re.I)
            if not m:
                continue
            rest = re.sub(r"^\s*[:：]\s*", "", ln[m.end():]).strip()
            nm = re.match(r"(?:%s)(?![\w-])" % name_rx, rest, re.I)
            if nm:
                names.append(nm.group(0))
            elif not rest:
                bare.append(ln)
    if names:
        return min(names, key=len)
    return bare[0] if bare else None
