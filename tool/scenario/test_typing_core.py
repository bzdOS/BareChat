# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_TEST_TYPING_CORE
# MODULE: test_typing_core.py
# purpose: Behaviour tests of tool/scenario/typing_core.py: untypeable text is refused loudly, typed text is read
#   back from the field, and the agent search query is derived from real visible-name forms.
# usedBy: [pytest]
# END_TEST_TYPING_CORE
import os
import sys

import pytest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import typing_core as T  # noqa: E402
import agent_core  # noqa: E402
import search_clear  # noqa: E402

LABEL = r"^(ai agent|ии-агент)\b"


def n(text="", desc=""):
    return {"text": text, "desc": desc}


class Dev:
    """A device whose field keeps what an `adb shell input text` would type (non-ASCII dropped)."""
    def __init__(self, drop_all=False):
        self.field, self.typed, self.drop_all = "", [], False
        self.drop_all = drop_all

    def nodes(self):
        return [n(self.field)]

    def wait_for(self, pred, secs=15, step=0.5):
        ns = self.nodes()
        return ns

    def clear_field(self, node):
        self.field = ""

    def type_text(self, text):
        self.typed.append(text)
        if not self.drop_all:
            self.field += text.encode("ascii", "ignore").decode()


def test_non_ascii_is_refused_naming_the_text_and_nothing_is_typed():
    d = Dev()
    with pytest.raises(T.TypingFail) as e:
        T.type_and_verify(d, lambda ns: ns[0], "ИИ-агент: agent-two", "the field")
    assert "'ИИ-агент: agent-two'" in str(e.value) and "outside ASCII" in str(e.value)
    assert d.typed == []


@pytest.mark.parametrize("bad", ["a;b", "a&b", "a|b", "a<b", "a>b", "(a)", "a'b", 'a"b', "a$b", "a`b", "a\\b",
                                 "a*b", "a%b", "a\nb", "a#b", "a!b"])
def test_shell_special_characters_are_refused(bad):
    assert T.adb_untypeable(bad) is not None
    assert "mangled" in T.adb_untypeable(bad)


@pytest.mark.parametrize("ok", ["agent-two-120037", "http://127.0.0.1:8080/v1", "secret 12ab", "a.b,c@d+e=f_g"])
def test_plain_text_is_typeable(ok):
    assert T.adb_untypeable(ok) is None


def test_typed_text_that_lands_passes():
    d = Dev()
    T.type_and_verify(d, lambda ns: ns[0], "agent-two-1", "the field")
    assert d.typed == ["agent-two-1"]


def test_typed_text_that_does_not_land_fails_with_the_message():
    d = Dev(drop_all=True)
    with pytest.raises(T.TypingFail) as e:
        T.type_and_verify(d, lambda ns: ns[0], "agent-two-1", "the room search field")
    assert str(e.value) == "the text 'agent-two-1' is not in the room search field"


def test_a_secret_is_typed_without_a_read_back_and_never_named():
    # an obscured field exposes text="" before and after typing (real device): the old length proof failed here
    d = Dev(drop_all=True)
    d.nodes = lambda: [n("")]
    T.type_and_verify(d, lambda ns: ns[0], "hunter2hunter2", "the password field", secret=True)
    assert d.typed == ["hunter2hunter2"]


def test_an_untypeable_secret_is_refused_without_naming_it():
    d = Dev()
    with pytest.raises(T.TypingFail) as e:
        T.type_and_verify(d, lambda ns: ns[0], "p\u0430ss;w", "the password field", secret=True)
    assert "p\u0430ss" not in str(e.value) and "password field" in str(e.value)
    assert d.typed == []


def test_a_missing_field_types_nothing():
    d = Dev()
    with pytest.raises(T.TypingFail, match="not shown"):
        T.type_and_verify(d, lambda ns: None, "abc", "the field", find_secs=0)
    assert d.typed == []


NAME = agent_core.agent_name_rx("120037")


@pytest.mark.parametrize("lines,want", [
    # the Windows UIA name: ONE line, label name preview model id (09.12 red run: the query held all of it)
    (["ии-агент: agent-two-133703 stub-reply stub-free-b f6351b0f"], "agent-two-133703"),
    # the Android entry: the lines apart
    (["ИИ-агент: agent-two-120037", "stub-reply", "stub-free-b f6351b0f"], "agent-two-120037"),
    (["ИИ-агент: agent-two-120037"], "agent-two-120037"),
    (["AI agent: agent-two-120037"], "agent-two-120037"),
    (["ии-агент: agent-two-120037", "ии-агент: agent-two-120037\nstub-reply abc"], "agent-two-120037"),
    # a multi-line name: the title line, then the reply preview line
    (["AI agent: agent-two-120037\nSTUB-REPLY stub-free-b 1a2b3c4d"], "agent-two-120037"),
    # the MSAA form joins label and tooltip with ". ": the parts are forms too
    (["ai agent: agent-two-120037. preview", "ai agent: agent-two-120037", "preview"], "agent-two-120037"),
    (["Add an API key to chat with the agent\nИИ-агент: agent-effort-9"], "agent-effort-9"),
])
def test_agent_query_is_the_agents_own_name(lines, want):
    assert T.agent_query(lines, LABEL, agent_core.agent_name_rx(want.rsplit("-", 1)[1])) == want


def test_agent_query_of_a_label_only_row_is_the_label_and_none_without_one():
    assert T.agent_query(["AI agent"], LABEL, NAME) == "AI agent"
    assert T.agent_query(["Chats (3)", "Search rooms"], LABEL, NAME) is None


class _SearchField:
    """A fake platform: `clears` is the list of clear primitives; the field loses its text only for one that works."""
    def __init__(self, works):
        self.text, self.works, self.calls = "agent-two-1", works, 0

    def clear(self):
        self.calls += 1
        if self.works:
            self.text = ""

    def read(self):
        return self.text


def test_clear_search_fails_when_the_field_still_holds_the_text_and_does_not_retry():
    f = _SearchField(works=False)
    with pytest.raises(T.TypingFail) as e:
        search_clear.clear_search("the room search field", f.clear, f.read)
    assert "still holds 'agent-two-1'" in str(e.value)
    assert f.calls == 1


def test_clear_search_passes_when_the_field_is_empty_afterwards():
    f = _SearchField(works=True)
    search_clear.clear_search("the room search field", f.clear, f.read)
    assert f.text == "" and f.calls == 1
