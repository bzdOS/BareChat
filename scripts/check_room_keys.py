#!/usr/bin/env python3

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Check the room JSON keys: generated Dart constants match the spec, lib.rs
emits exactly the spec's keys, and BCRoom.fromJson uses no key literal.

Usage: python3 scripts/check_room_keys.py   (from the repo root; exit 1 on a problem)
"""
import os
import re
import sys

import yaml

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, 'scripts'))
import gen_room_keys  # noqa: E402

SPEC = os.path.join(ROOT, 'ffi_spec.yaml')
KEYS_DART = os.path.join(ROOT, 'lib/barechat/domain/room_json_keys.dart')
MODELS = os.path.join(ROOT, 'lib/barechat/domain/models.dart')
CORE_SRC = os.path.join(ROOT, 'native/barechat_core/src')


def _read(p):
    with open(p, encoding='utf-8') as f:
        return f.read()


def _core_src() -> str:
    # the library is split into modules; read them all (not the generated
    # autogen.rs, which the old single lib.rs only included), in file-name order
    names = sorted(n for n in os.listdir(CORE_SRC) if n.endswith('.rs') and n != 'autogen.rs')
    return '\n'.join(_read(os.path.join(CORE_SRC, n)) for n in names)


def problems() -> list:
    out = []
    keys = yaml.safe_load(_read(SPEC))['room_json_keys']
    if gen_room_keys.render(SPEC) != _read(KEYS_DART):
        out.append('DRIFT: room_json_keys.dart differs from ffi_spec.yaml; run scripts/gen_room_keys.py')
    rs = _core_src()
    a = rs.index('fn room_to_json(room: &Room)')
    b = rs.index('\n}\n', a)  # end of room_to_json
    base = rs[a:b]
    # keys the base builder puts in its json!({...}) object, plus every
    # `json["k"] = ` / `room_json["k"] = ` field added by the async and sync builders
    emitted = set(re.findall(r'^\s+"([a-z_]+)":', base, re.M))
    emitted |= set(re.findall(r'\b(?:room_)?(?:json|row)\["([a-z_]+)"\]\s*=', rs))
    for k in keys:
        if k not in emitted:
            out.append(f'spec key {k!r} is never emitted by lib.rs room builders')
    for k in sorted(emitted - set(keys)):
        # json["k"] = assignments in lib.rs also build non-room objects; only
        # the base builder's keys are room-only and must be listed.
        if re.search(r'^\s+"%s":' % re.escape(k), base, re.M):
            out.append(f'lib.rs room_to_json emits {k!r} which is not in ffi_spec.yaml room_json_keys')
    m = _read(MODELS)
    s = m.index('factory BCRoom.fromJson')
    e = m.index('/// Copy with field overrides', s)
    for lit in re.findall(r"json\['([a-z_]+)'\]", m[s:e]):
        out.append(f"models.dart BCRoom.fromJson reads literal key {lit!r}; use RoomJsonKeys")
    return out


if __name__ == '__main__':
    ps = problems()
    for p in ps:
        print(p)
    if ps:
        sys.exit(1)
    print('OK: room json keys match spec, lib.rs and models.dart')
