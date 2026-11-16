# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_SCENARIO_LIB
# purpose: Pure parsing and verdict helpers shared by the device scenario
#   driver and the second-party peer: uiautomator XML nodes, label lookup,
#   console-tool JSON lines, timeline matching and the summary line.
# input: uiautomator dump XML text; one JSON line per console-tool call;
#   timeline event lists.
# output: plain Python values; account helpers call the shared stand script.
# sideEffects: only the account helpers run scripts/stand_accounts.sh, which
#   talks to the homeserver (register) or reads the credentials file (get).
# END_SCENARIO_LIB

import json
import os
import re
import subprocess
import xml.etree.ElementTree as ET

PREFIX = "bc_and_"
STAND_SCRIPT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "scripts", "stand_accounts.sh")


# purpose: Turn a short name into the full sandbox user name.
def full_name(short):
    return short if short.startswith(PREFIX) else PREFIX + short


# purpose: Run the shared stand account script with this scenario's prefix.
# input: args: list (command, suffix, optional --password).
# output: stdout stripped; raises RuntimeError on failure (no secret in the message).
def stand(args):
    e = dict(os.environ, STAND_USER_PREFIX=PREFIX)
    args = [a[len(PREFIX):] if i == 1 and a.startswith(PREFIX) else a for i, a in enumerate(args)]
    r = subprocess.run(["bash", STAND_SCRIPT] + args, env=e, capture_output=True, text=True, timeout=120)
    if r.returncode != 0:
        raise RuntimeError("stand_accounts %s: %s" % (args[0], r.stderr.strip()[:120]))
    return r.stdout.strip()


# purpose: Ensure each suffix is registered on the stand.
# output: (ok_count, failed_names).
def ensure(suffixes):
    ok, failed = 0, []
    for s in suffixes:
        try:
            stand(["register", s])
            ok += 1
        except RuntimeError as ex:
            failed.append("%s(%s)" % (s, str(ex)[:60]))
    return ok, failed


# purpose: Password of a recorded user, via the shared script. output: str.
def password(short):
    return stand(["get", short, "--password"])


# purpose: Parse a uiautomator dump into flat node dicts.
# input: xml: str. output: list of {cls,text,desc,rid,bounds,focused,checked}.
def parse_dump(xml):
    try:
        root = ET.fromstring(xml)
    except ET.ParseError:
        return []
    nodes = []
    for n in root.iter("node"):
        m = re.findall(r"\d+", n.get("bounds", ""))
        bounds = tuple(int(v) for v in m) if len(m) == 4 else (0, 0, 0, 0)
        nodes.append({
            "cls": n.get("class", "").split(".")[-1],
            "text": n.get("text", ""),
            "desc": n.get("content-desc", ""),
            "rid": n.get("resource-id", ""),
            "bounds": bounds,
            "focused": n.get("focused") == "true",
            "checked": n.get("checked") == "true",
        })
    return nodes


# purpose: Centre point of a node, for a tap.
def center(node):
    x1, y1, x2, y2 = node["bounds"]
    return (x1 + x2) // 2, (y1 + y2) // 2


# purpose: Does a node have visible area (off-screen scrolled nodes do not)?
def visible(node):
    x1, y1, x2, y2 = node["bounds"]
    return x2 > x1 and y2 > y1


# purpose: First node whose text or content-description contains any needle
#   (case-insensitive); optional class filter. Needles list several locales.
# output: node dict or None.
def find(nodes, needles, cls=None):
    if isinstance(needles, str):
        needles = [needles]
    low = [n.lower() for n in needles]
    for node in nodes:
        if not visible(node) or (cls and node["cls"] != cls):
            continue
        hay = (node["text"] + "\n" + node["desc"]).lower()
        if any(n in hay for n in low):
            return node
    return None


# purpose: Visible nodes of one class, in document order.
def of_class(nodes, cls):
    return [n for n in nodes if n["cls"] == cls and visible(n)]


# purpose: Does any node's text/description contain the needle?
def has_text(nodes, needle):
    return find(nodes, needle) is not None


# purpose: Parse one console-tool output into a dict; the tool prints one JSON
#   object per call and a non-zero exit with {"ok":false,...} on failure.
# output: dict with at least "ok" (False for anything unparseable).
def parse_console(out):
    for line in reversed(out.strip().splitlines()):
        line = line.strip()
        if line.startswith("{"):
            try:
                v = json.loads(line)
                if isinstance(v, dict):
                    v.setdefault("ok", False)
                    return v
            except ValueError:
                pass
    return {"ok": False, "error": "no JSON in output"}


# purpose: Prove a decrypted message from `sender` containing `needle` is in a
#   timeline. A still-encrypted event has type m.room.encrypted and an empty
#   body, so it can never satisfy this (that is the point: UTD is a failure).
# output: True/False.
def message_received(events, sender, needle):
    for ev in events:
        if (ev.get("type") == "m.room.message" and ev.get("sender") == sender
                and needle in (ev.get("body") or "")):
            return True
    return False


# purpose: Count events that are undecryptable.
def undecryptable(events):
    return sum(1 for e in events if e.get("type") == "m.room.encrypted")


# purpose: Render the final summary line.
# input: results: list of (name, ok). output: `scenario steps=K/N ok[; failed: a, b]`.
def summary(results):
    k = sum(1 for _, ok in results if ok)
    line = "scenario steps=%d/%d ok" % (k, len(results))
    failed = [name for name, ok in results if not ok]
    if failed:
        line += "; failed: " + ", ".join(failed)
    return line


# Needle lists per UI concept; the device may run in any supported locale, so
# each lists the strings of the locales the scenario has been seen under.
N_CHAT_LIST = ["Чаты (", "Chats ("]
N_BACK = ["Назад к комнатам", "Back to rooms"]
N_SEND = ["Прислать", "Send"]
N_ALLOW = ["Разрешить", "Allow"]
N_PUSH_UNAVAILABLE = ["Push-уведомления недоступны", "Push notifications unavailable",
                      "Push notifications are unavailable"]
N_OK = ["Ок", "OK"]
N_EDIT = ["Редактировать", "Edit"]
N_REPLY = ["Ответить", "Reply"]
N_MORE = ["Больше", "More"]
N_SETTINGS = ["Настройки", "Settings"]
N_EDITING = ["Редактирование", "Editing"]
N_REPLYING = ["Ответ на", "Replying to"]
N_ENCRYPTED = ["Зашифровано", "Encrypted"]
N_COPY_USER = ["Скопировать ID пользователя", "Copy user ID"]
N_INVITES_CHIP = ["Приглашения", "Invites"]
N_CLEAR = ["Очистить", "Clear"]
N_ACCEPT = ["Принять", "Accept"]
THUMBS_UP = "\U0001F44D"


# purpose: Is this the login screen (homeserver, user and password fields
#   plus a sign-in button)? Needs no label: three editable fields and a Button.
def is_login_screen(nodes):
    return len(of_class(nodes, "EditText")) >= 2 and any(
        n["cls"] == "Button" and visible(n) and n["desc"] in ("Войти", "Sign in", "Log in", "Login")
        for n in nodes)


# purpose: Is the chat list showing (header `Chats (N)`)?
def is_chat_list(nodes):
    return find(nodes, N_CHAT_LIST) is not None and not is_login_screen(nodes)


# purpose: Is a chat open (back button plus composer field)?
def is_room_open(nodes):
    return find(nodes, N_BACK) is not None and len(of_class(nodes, "EditText")) >= 1


# purpose: Is `text` shown as a message (Button/View description)?
def message_visible(nodes, text):
    return any(text in n["desc"] and visible(n) and n["cls"] in ("Button", "View") for n in nodes)


# purpose: Number of visible nodes that carry `text` as a message body.
def message_count(nodes, text):
    return sum(1 for n in nodes if visible(n) and n["cls"] == "Button" and text in n["desc"])


# purpose: Is `text` shown as an encrypted message (message node that also
#   carries the encrypted marker)?
def encrypted_message_visible(nodes, text):
    for n in nodes:
        if visible(n) and text in n["desc"] and any(e in n["desc"] for e in N_ENCRYPTED):
            return True
    return False


# purpose: Is a reaction with `emoji` shown on a message?
def reaction_visible(nodes, emoji):
    return any(visible(n) and emoji in n["desc"] and ("react" in n["desc"].lower() or "реакц" in n["desc"].lower())
               and not n["desc"].startswith(("Реагировать", "React:", "React "))
               for n in nodes)


# purpose: Is the composer in edit mode showing `old` as the text being edited?
def edit_mode(nodes, old):
    return any(visible(n) and any(e in n["desc"] for e in N_EDITING) and old in n["desc"] for n in nodes)


# purpose: Is the composer in reply mode quoting `quoted`?
def reply_mode(nodes, quoted):
    return any(visible(n) and any(e in n["desc"] for e in N_REPLYING) and quoted in n["desc"] for n in nodes)


# purpose: Is the settings screen showing (own user id row)?
def settings_visible(nodes, user_prefix):
    return any(visible(n) and any(c in n["desc"] for c in N_COPY_USER) and user_prefix in n["desc"] for n in nodes)


# purpose: Is the system notification-permission dialog showing?
def allow_dialog(nodes):
    return find(nodes, N_ALLOW, cls="Button") is not None and any(
        "BareChat" in n["text"] and visible(n) for n in nodes)


# purpose: Is the in-app "push unavailable" dialog showing?
def push_unavailable_dialog(nodes):
    return find(nodes, N_PUSH_UNAVAILABLE) is not None
