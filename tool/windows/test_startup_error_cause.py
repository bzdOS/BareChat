"""startup_error_cause must find the platform cause text and never a
window/class name such as FLUTTERVIEW."""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import stand_scenario as S  # noqa: E402


def test_details_node_wins_over_class_name():
    nodes = [dict(name="FLUTTERVIEW"),
             dict(id="startup-error.details", name="CryptProtectData failed"),
             dict(name="Retry", type="ControlType.Button")]
    assert S.startup_error_cause(nodes) == ["CryptProtectData failed"]


def test_only_class_name_is_no_cause():
    nodes = [dict(name="FLUTTERVIEW"), dict(name="BareChat"),
             dict(name="Retry", type="ControlType.Button"),
             dict(name="BareChat could not get its encryption key")]
    assert S.startup_error_cause(nodes) == []
