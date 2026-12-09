#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
"""How a harness finds the chat list's search field, read from search_steps.json (field_locator.<platform>).

by "id": the accessible id (field_id). by "name": the AT-SPI accessible name, matched by a regex built from the
app's l10n string named by l10n_key (l10n_core.needle, the same builder as wl_scenario.sh search_needle).
The Flutter Linux embedder exports no Semantics identifier to ATK, so the Linux app (also side B of the Windows
stand) is found by name; one reader for every harness, a change of the file applies to all.
"""
import json
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import l10n_core  # noqa: E402


def load(path=None):
    with open(path or os.path.join(HERE, "search_steps.json"), encoding="utf-8") as fh:
        return json.load(fh)


def locate(platform, steps=None, root=None):
    """(by, value) for the platform: ("id", field_id) or ("name", regex needle)."""
    steps = steps or load()
    loc = steps["field_locator"][platform]
    if loc["by"] == "id":
        return "id", steps["field_id"]
    if loc["by"] == "name":
        return "name", l10n_core.needle([loc["l10n_key"]], root=root)
    raise ValueError("field_locator.%s.by is %r, not id or name" % (platform, loc["by"]))
