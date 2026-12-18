# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_SECOND_ACCOUNT_CORE
# purpose: The second-account scenario's step logic, written once for the Linux and Windows stand
#   harnesses. second_account_steps.json is the single source of the wire ids and symbolic markers;
#   the step order comes from the generated table (schema/barechat.xml -> add-second-account.*.g.tsv).
#   Servers and accounts are read from the caller's environment: no address or credential is stored here.
# input: an env mapping (os.environ or the harness's scrubbed env); the generated g.tsv path.
# output: step_names() in file order, servers(env), assert_distinct_servers(env), messages(), wire_ids().
# sideEffects: none. Fail carries a reason and never prints a secret.
# CLI: `python3 second_account_core.py dump <key>` prints DATA[key] (a string as is, else JSON).
# END_SECOND_ACCOUNT_CORE

import csv
import json
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))

with open(os.path.join(HERE, "second_account_steps.json"), encoding="utf-8") as _f:
    DATA = json.load(_f)


class Fail(Exception):
    """A step failed with a stated reason; secrets are never part of the reason."""


# START_SA_STEP_NAMES
# purpose: The scenario's step ids in the order the schema generated them, so no harness keeps a copy.
# input: table: path of a generated add-second-account g.tsv (default the Linux one).
# output: list[str] of step ids in file order.
# END_SA_STEP_NAMES
def step_names(table=None):
    path = table or os.path.join(HERE, DATA["table"])
    with open(path, encoding="utf-8") as fh:
        rows = [r for r in csv.DictReader((l for l in fh if not l.startswith("#")),
                                          delimiter="\t")]
    return [r["step"] for r in rows]


# START_SA_SERVERS
# purpose: Read the two stands from the environment; the scenario never carries an address.
# input: env: mapping with the server keys named in DATA; None means os.environ.
# output: tuple (server_a, server_b), each possibly None when the env does not provide it.
# END_SA_SERVERS
def servers(env=None):
    env = os.environ if env is None else env
    return env.get(DATA["server_a_env"]), env.get(DATA["server_b_env"])


# START_SA_ASSERT_DISTINCT_SERVERS
# purpose: REQ-AUTH-032 is met only when B lives on another server; two accounts on one are not enough.
# input: env: mapping with the two server keys.
# output: tuple (server_a, server_b) when both are present and different.
# raises: Fail when either is missing or when they are equal.
# END_SA_ASSERT_DISTINCT_SERVERS
def assert_distinct_servers(env=None):
    a, b = servers(env)
    if not a or not b:
        raise Fail("both stands must come from the scenario's environment")
    if a == b:
        raise Fail("second account must be on a different server (REQ-AUTH-032)")
    return a, b


# START_SA_MESSAGES
# purpose: The two message markers, one per direction, as the generated table expects them.
# input: none.
# output: tuple (b_to_a, a_to_b) of shared symbolic markers.
# END_SA_MESSAGES
def messages():
    return DATA["b_to_a"], DATA["a_to_b"]


# START_SA_WIRE_IDS
# purpose: The semantics ids a harness taps to drive the scenario, never a caption.
# input: none.
# output: tuple of shared semantics ids.
# END_SA_WIRE_IDS
def wire_ids():
    keys = ("add_account", "signin_homeserver", "signin_username", "signin_password",
            "signin_submit", "chat_row", "message_bubble")
    return tuple(DATA[k] for k in keys)


# START_SA_TOKENS
# purpose: Every value a scenario step is allowed to carry; anything else in a g.tsv is a leak.
# input: none.
# output: set of symbolic markers and placeholders.
# END_SA_TOKENS
def tokens():
    keys = ("switch_to_a", "switch_to_b", "b_to_a", "a_to_b",
            "placeholder_server", "placeholder_user", "placeholder_password")
    return {DATA[k] for k in keys}


def main(argv):
    if len(argv) == 3 and argv[1] == "dump":
        v = DATA.get(argv[2])
        if v is None:
            return 2
        print(v if isinstance(v, str) else json.dumps(v, sort_keys=True))
        return 0
    print("usage: second_account_core.py dump <key>", file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
