# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_REDACTION_GATE
# purpose: Pure checks that a redacted reaction leaves no trace in the chat:
#   the reaction is gone, no extra own bubble appeared, and no "message
#   removed" placeholder is shown. Works on parsed uiautomator nodes.
# input: node lists from scenario_lib.parse_dump, peer output lines.
# output: counts, booleans and a (ok, reasons) verdict.
# sideEffects: none.
# END_REDACTION_GATE

import json
import os
import re

import scenario_lib as lib

# Texts of a redacted message, read from the app's own arb files so they cannot
# drift from what the UI shows: the "message removed" label and the short tag.
REMOVED_KEYS = ["chatViewMessageRemovedLabel", "chatViewRedactedTag"]
ARB_FILES = ["intl_ru.arb", "intl_en.arb"]


def load_removed_markers():
    root = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
    out = []
    for f in ARB_FILES:
        with open(os.path.join(root, "lib", "l10n", f), encoding="utf-8") as fh:
            arb = json.load(fh)
        for k in REMOVED_KEYS:
            out.append(arb[k])
    return out


REMOVED_MARKERS = load_removed_markers()


# Only OWN bubbles are counted, on purpose: the phone is the author of the
# reaction, so a reaction stored wrongly as a message would appear as an extra
# own bubble. The peer side is not counted here; it is covered by the removed-
# text check and by the peer no longer decrypting the reaction. This is not a
# full bubble count.
# purpose: Number of visible own message bubbles (sender line "Вы"/"You" plus
#   at least one more line). A placeholder bubble counts like any other.
def own_bubble_count(nodes):
    n = 0
    for node in nodes:
        if not lib.visible(node) or node["cls"] != "Button":
            continue
        lines = [x.strip() for x in node["desc"].split("\n") if x.strip()]
        if len(lines) >= 2 and lines[0] in lib.N_OWN_SENDER:
            n += 1
    return n


# purpose: Visible node carrying a "message removed" text, or None.
def removed_marker(nodes):
    return lib.find(nodes, REMOVED_MARKERS)


# purpose: Number of reactions the peer still decrypts, from its `react` output
#   line ("... decrypted_reactions=N"); None when the line has no count.
def peer_reaction_count(line):
    m = re.search(r"decrypted_reactions=(\d+)", line or "")
    return int(m.group(1)) if m else None


# purpose: Verdict for one screen after the reaction was taken back.
# input: nodes; bubbles_before: own bubble count before the reaction (None if
#   unknown); peer_count: peer_reaction_count result.
# output: (ok, reasons) with one reason per failed check.
def verdict(nodes, bubbles_before, peer_count):
    why = []
    if lib.reaction_visible(nodes, lib.THUMBS_UP):
        why.append("reaction still visible on the phone")
    if peer_count is None:
        why.append("peer side not readable")
    elif peer_count > 0:
        why.append("reaction still visible on the peer side (%d)" % peer_count)
    now = own_bubble_count(nodes)
    if bubbles_before is None:
        why.append("bubble count before the reaction unknown")
    elif now > bubbles_before:
        why.append("own bubbles grew %d -> %d" % (bubbles_before, now))
    mk = removed_marker(nodes)
    if mk is not None:
        hay = (mk["text"] + "\n" + mk["desc"]).lower()
        hit = [m for m in REMOVED_MARKERS if m.lower() in hay]
        why.append("removed-message text visible: %s" % ", ".join(hit))
    return (not why), why
