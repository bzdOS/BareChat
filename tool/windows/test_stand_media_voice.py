# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_TEST_STAND_MEDIA_VOICE
# MODULE: test_stand_media_voice.py
# purpose: Behaviour tests of stand_media.send_voice with a fake UI tree: the
#   stop click that takes (button back to the record label), the stop click
#   the app ignores (fails at once with its own reason, no retry), the
#   recorder that never starts (audio-device reason) and, under MSAA (no
#   AutomationId), a stale tooltip text with the stop label above the button
#   that must not be clicked instead of the button.
# input: none (pytest)
# output: pass/fail
# END_TEST_STAND_MEDIA_VOICE
import os
import sys

import pytest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import stand_media as M  # noqa: E402
import stand_scenario as S  # noqa: E402

SID = "chat.chat-send-button"
BOX = (100, 200, 140, 240)


class FakeApp:
    """One composer button; a click on the record label starts recording
    (unless broken), a click on the stop label ends it (unless ignored)."""

    def __init__(self, starts=True, honours_stop=True, msaa=False,
                 stale_tip=False):
        self.rec = M.arb_strings(["chatInputRecordVoiceTooltip"])[0]
        self.stop = M.arb_strings(["chatInputStopRecordingTooltip"])[0]
        self.label = self.rec
        self.starts = starts
        self.honours_stop = honours_stop
        self.msaa = msaa
        self.stale_tip = stale_tip
        self.clicks = []

    def click(self, at):
        self.clicks.append(at)
        if not (BOX[0] <= at[0] <= BOX[2] and BOX[1] <= at[1] <= BOX[3]):
            return   # the press landed beside the button
        if self.label == self.rec and self.starts:
            self.label = self.stop
        elif self.label == self.stop and self.honours_stop:
            self.label = self.rec

    def nodes(self):
        sid = "" if self.msaa else SID
        ns = [{"id": sid, "type": "ControlType.Button", "name": self.label,
               "offscreen": False, "box": BOX}]
        if self.stale_tip and self.label == self.stop:
            # tooltip bubble left in the tree, above the button, first in order
            ns.insert(0, {"id": "", "type": "ControlType.Text",
                          "name": self.stop, "offscreen": False,
                          "box": (90, 160, 210, 177)})
        return ns


def run(app):
    M.send_voice(app, app.nodes, lambda f, t: f(), lambda s: None)


def test_stop_click_takes():
    app = FakeApp()
    run(app)
    assert len(app.clicks) == 2 and app.label == app.rec


def test_stop_click_ignored_fails_without_retry():
    app = FakeApp(honours_stop=False)
    with pytest.raises(S.StepFail) as e:
        run(app)
    assert "stop click did not take" in str(e.value)
    assert len(app.clicks) == 2


def test_recorder_never_starts():
    app = FakeApp(starts=False)
    with pytest.raises(S.StepFail) as e:
        run(app)
    assert "recording did not start" in str(e.value)
    assert len(app.clicks) == 1


def test_stale_tooltip_text_is_not_clicked_for_the_stop_button():
    app = FakeApp(msaa=True, stale_tip=True)
    run(app)
    assert app.label == app.rec
    assert app.clicks[-1] == (120, 220)
