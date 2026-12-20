#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_MODULE_HUB_MATRIX
# MODULE: hub_matrix.py
# purpose: The hub scenario x configuration grid, generated from its two
#   sources: the schema-generated *.hub.g.tsv set (what every K fixture runs,
#   via the one glob in hub_fixtures/common.sh) and verify_kconfig.py's
#   N_A_BY_CONFIG (the documented write scenarios a configuration cannot run).
#   Every cell is either "run" or "N/A: <reason>", never silence; a scenario
#   named N/A that no generated table has is reported as missing, and a table
#   no configuration can run is never claimed.
# input: hub_matrix.py [--dir GENERATED_DIR] prints the markdown grid.
# output: the markdown table; exit 0, or 1 when a matrix line names a
#   scenario the generated set does not have.
# sideEffects: reads the generated directory only.
# usedBy: [test_hub_fixture_scenarios.py, tool/scenario/hub-coverage.md]
# END_MODULE_HUB_MATRIX
import glob
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import verify_kconfig as V  # noqa: E402

GENERATED = os.path.join(HERE, "generated")
CONFIGS = V.CONFIGS


def scenarios(directory=GENERATED):
    """The generated hub scenario names, sorted - the set every K fixture runs."""
    return sorted(os.path.basename(p)[: -len(".hub.g.tsv")]
                  for p in glob.glob(os.path.join(directory, "*.hub.g.tsv")))


def na_reasons(config):
    return dict(V.N_A_BY_CONFIG.get(config, []))


def cell(config, scenario):
    reason = na_reasons(config).get(scenario)
    return "N/A: " + reason if reason else "run"


def grid(directory=GENERATED):
    """scenario -> config -> "run" or "N/A: <reason>"."""
    return {name: {k: cell(k, name) for k in CONFIGS} for name in scenarios(directory)}


def missing(directory=GENERATED):
    """(config, scenario) N/A lines that name no generated table."""
    names = set(scenarios(directory))
    return [(k, name) for k in CONFIGS for name in na_reasons(k) if name not in names]


def unrun(directory=GENERATED):
    """(scenario, config) cells that are neither run nor an explicit N/A."""
    out = []
    for name, cells in grid(directory).items():
        for k in CONFIGS:
            value = cells.get(k)
            if value is None:
                out.append((name, k))
            elif value != "run" and not value.startswith("N/A: "):
                out.append((name, k))
            elif value.startswith("N/A: ") and not value[len("N/A: "):].strip():
                out.append((name, k))
    return out


def render_markdown(directory=GENERATED):
    lines = ["| scenario | " + " | ".join(k.upper() for k in CONFIGS) + " |",
             "| --- |" + " --- |" * len(CONFIGS)]
    for name, cells in grid(directory).items():
        lines.append("| `%s` | %s |" % (name, " | ".join(
            cells[k].replace("|", "/") for k in CONFIGS)))
    return "\n".join(lines) + "\n"


def main(argv):
    directory = GENERATED
    if "--dir" in argv:
        directory = argv[argv.index("--dir") + 1]
    sys.stdout.write(render_markdown(directory))
    bad = missing(directory) + unrun(directory)
    for k, name in missing(directory):
        print("missing: %s names scenario %s, no generated table" % (k, name), file=sys.stderr)
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
