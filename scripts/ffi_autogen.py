#!/usr/bin/env python3

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Auto-generate FFI wrappers from matrix-rust-sdk public API.

Scans the SDK source for FFI-compatible async methods and generates:
1. Rust wrapper functions (native/barechat_core/src/autogen.rs)
2. ffi_spec.yaml entries

Usage: python3 scripts/ffi_autogen.py
"""

import re, os, glob

# The vendored copy of the SDK is the source the core is built from; MATRIX_SDK_SRC overrides it.
SDK = os.environ.get('MATRIX_SDK_SRC') or os.path.join(
    os.path.dirname(os.path.dirname(os.path.abspath(__file__))),
    'native', 'vendor', 'matrix-sdk-0.18.0', 'src')

# START_JOB_METHODS
# purpose: Room methods that wait on the homeserver; each also gets a
#   `barechat_<name>_start(handle, args..., op)` that runs the same call as a core
#   background job (REQ-ROOM-045), so the Flutter UI isolate never waits for it.
#   Keep in step with the `job: true` flag of the same entries in ffi_spec.yaml.
# END_JOB_METHODS
JOB_METHODS = {'forget', 'set_unread_flag'}

# START_EXPORTED_ROOM_METHODS
# purpose: The room methods the core actually exports from autogen.rs, in file
#   order. The SDK scan finds more compatible methods than that (it would also
#   emit request_encryption_state, sync_members, invite_user_by_id, typing_notice
#   under names nothing calls), so the scan is filtered to this list and the
#   output stays the committed surface.
# END_EXPORTED_ROOM_METHODS
EXPORTED_ROOM_METHODS = ['leave', 'join', 'set_is_direct', 'discard_room_key',
                         'enable_encryption', 'forget', 'set_unread_flag']

# START_ROOM_SUCCESS_HOOKS
# purpose: Room methods whose success the core's chat list model must hear of at
#   once (a join flips a pending invite to joined, enabling encryption sets the
#   room's `is_encrypted`), mapped to the `AccountState` method the generated
#   wrapper calls with the room id after an Ok result. Kept here so a
#   regeneration keeps the hook.
# END_ROOM_SUCCESS_HOOKS
ROOM_SUCCESS_HOOKS = {
    'join': 'chat_list_mark_joined',
    'enable_encryption': 'chat_list_mark_encrypted',
}

# Methods known NOT to exist on the type (parsing artifacts)
BLACKLIST = {
    'enable_encryption_with_state_event_encryption',
    'live_locations_observer',
    'crypto_context_info',
    'sync_up',
    'contains_only_verified_devices',
}

# Types that can be FFI-marshalled
STRING_PARAMS = {'&str', 'String', '&String', 'impl AsRef<str>'}
SIMPLE_PARAMS = {'&str', 'String', '&String', 'bool', 'i32', '&UserId', '&RoomId', '&EventId', '&OwnedUserId'}
SIMPLE_RETURNS = {'Result<()>', 'Result<bool>', 'Result<Option<String>>', 'Option<String>'}

def extract_methods(filepath):
    """Extract pub async fn signatures from a Rust source file."""
    src = open(filepath).read()
    methods = []
    # Match: pub async fn name(&self, ...) -> ...
    for m in re.finditer(r'pub async fn (\w+)\(([^)]*)\)\s*(?:->\s*([^{]+))?', src):
        name = m.group(1)
        params = m.group(2)
        ret = (m.group(3) or '()').strip()
        methods.append((name, params, ret))
    return methods

def is_ffi_compatible(name, params, ret):
    """Check if a method can be auto-wrapped for FFI."""
    # Skip methods with complex params
    for p in params.split(','):
        p = p.strip()
        if not p or p == '&self': continue
        # Extract type (after colon)
        if ':' not in p: continue
        ptype = p.split(':', 1)[1].strip()
        # Skip generic/closure/stream params
        if any(x in ptype for x in ['impl', '<', '>', '&[', 'Vec<', 'Option<&[', 'Box<', 'HashMap']):
            return False
        # Skip complex types (but allow &UserId)
        if ptype not in SIMPLE_PARAMS and ptype not in ('&UserId',) and not ptype.endswith('Option<&str>'):
            return False
    # Skip complex returns
    if any(x in ret for x in ['impl', '<', '>', 'Vec<', 'Option<Vec', '&']):
        if ret not in SIMPLE_RETURNS:
            return False
    return True


def is_void_ok(name, params, ret):
    """Only methods returning Result<()> — safe to auto-wrap."""
    return ret == 'Result<()>'

def gen_rust_wrapper(prefix, ctx_type, name, params, ret, receiver_expr):
    """Generate a Rust FFI wrapper function."""
    p = prefix
    fn_name = f'{p}{name}'
    lines = []
    lines.append(f'#[unsafe(no_mangle)]')
    lines.append(f'pub extern "C" fn {fn_name}(handle: *mut BareChatClient, ' + 
                 ', '.join(f'{pname}: *const c_char' for _, pname in [(x, x.split(':')[0].strip()) for x in params.split(',') if x.strip() and ':' in x and 'self' not in x]) + ') -> i32 {')
    # Parse params into locals
    local_params = []
    for x in params.split(','):
        x = x.strip()
        if not x or x == '&self': continue
        pname, ptype = x.split(':', 1)
        pname, ptype = pname.strip(), ptype.strip()
        local_params.append((pname, ptype))
    # Convert C strings to Rust
    for pname, ptype in local_params:
        if ptype in ('&str', 'String', '&String'):
            lines.append(f'    let {pname} = unsafe {{ cstr({pname}) }};')
        elif ptype in ('&UserId', '&OwnedUserId'):
            lines.append(f'    let {pname} = unsafe {{ cstr({pname}) }};')
    # Build the call
    lines.append('    let bc = handle_ref!(handle, -1);')
    lines.append('    let client = match &bc.client { Some(c) => c, None => return -1 };')
    args = ', '.join(local_params[0][1].split('&')[-1] + '' for local_params in [local_params]) # placeholder
    lines.append(f'    let res = bc.rt.block_on(async {{ {receiver_expr}.{name}({args}).await }});')
    lines.append('    if let Err(e) = res { set_err(bc, e); -1 } else { 0 }')
    lines.append('}')
    lines.append('')
    return '\n'.join(lines)

def gen_ffi_spec_entry(prefix, fn_name, params):
    """Generate ffi_spec.yaml entry."""
    entry = f"  - name: {prefix}{fn_name}\n"
    entry += "    params:\n"
    entry += "      - {name: handle, type: pointer}\n"
    for p in params:
        entry += f"      - {{name: {p}, type: string}}\n"
    entry += "    ret: i32\n"
    return entry


def gen_room_wrappers(ffi_room, job_methods=JOB_METHODS):
    """Generate Rust wrapper code for Room methods.

    START_GEN_ROOM_WRAPPERS
    purpose: One blocking `barechat_<name>` per room method; for the names in
      `job_methods` also `barechat_<name>_start(..., op)` that spawns the same
      call as a background job (REQ-ROOM-045).
    input: ffi_room: list of (name, params, ret); job_methods: set of names.
    output: str - the Rust source of the generated module.
    sideEffects: none.
    END_GEN_ROOM_WRAPPERS
    """
    lines = ["// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat",
             "// SPDX-License-Identifier: AGPL-3.0-or-later",
             "// AUTO-GENERATED by scripts/ffi_autogen.py — DO NOT EDIT", ""]
    for name, params, ret in ffi_room:
        fn_name = f'barechat_{name}'
        lines.append(f"#[unsafe(no_mangle)]")
        c_params = ["handle: *mut BareChatClient", "room_id: *const c_char"]
        local_decls = []
        call_args = ["room"]
        # Extract simple params
        for x in params.split(','):
            x = x.strip()
            if not x or x == '&self': continue
            if ':' not in x: continue
            pname, ptype = x.split(':', 1)
            pname, ptype = pname.strip(), ptype.strip()
            if ptype in ('&str', 'String', '&String'):
                c_params.append(f"{pname}: *const c_char")
                local_decls.append(f"    let {pname} = unsafe {{ cstr({pname}) }};")
                call_args.append(f"{pname}")
            elif ptype == '&UserId':
                c_params.append(f"{pname}: *const c_char")
                local_decls.append(f"    let {pname}_parsed = match UserId::parse(unsafe {{ cstr({pname}) }}) {{ Ok(u) => u, Err(_) => return -1 }};")
                call_args.append(f"&{pname}_parsed")
            elif ptype == 'bool':
                c_params.append(f"{pname}: i32")
                local_decls.append(f"    let {pname} = {pname} != 0;")
                call_args.append(f"{pname}")
        lines.append(f"pub extern \"C\" fn {fn_name}({', '.join(c_params)}) -> i32 {{")
        lines.append("    let bc = handle_ref!(handle, -1);")
        lines.append("    let room = match room_or_int(bc, unsafe { cstr(room_id) }) { Ok(r) => r, Err(e) => return e };")
        for decl in local_decls:
            lines.append(decl)
        lines.append(f"    let res = bc.rt.block_on(async {{ room.{name}({', '.join(call_args[1:])}).await }});")
        hook = ROOM_SUCCESS_HOOKS.get(name)
        if hook:
            lines.append(f"    if let Err(e) = res {{ set_err(bc, e); -1 }} else {{ bc.account.{hook}(room.room_id().as_str()); 0 }}")
        else:
            lines.append("    if let Err(e) = res { set_err(bc, e); -1 } else { 0 }")
        lines.append("}")
        lines.append("")
        if name in job_methods:
            lines.extend(gen_room_job_wrapper(name, params))
    return '\n'.join(lines)


def gen_room_job_wrapper(name, params):
    """START_GEN_ROOM_JOB_WRAPPER
    purpose: The `_start` twin of a room wrapper (REQ-ROOM-045): copies every C
      string to an owned String, resolves the room, and spawns the call with
      spawn_async_job; no block_on, so the caller returns at once.
    input: name: SDK method name; params: its parameter text.
    output: list[str] - Rust source lines.
    sideEffects: none.
    END_GEN_ROOM_JOB_WRAPPER
    """
    c_params = ["handle: *mut BareChatClient", "room_id: *const c_char"]
    decls = []
    call_args = []
    for x in params.split(','):
        x = x.strip()
        if not x or x == '&self' or ':' not in x:
            continue
        pname, ptype = (t.strip() for t in x.split(':', 1))
        if ptype in ('&str', 'String', '&String'):
            c_params.append(f"{pname}: *const c_char")
            decls.append(f"    let {pname} = unsafe {{ cstr({pname}) }}.to_owned();")
            call_args.append(pname if ptype == 'String' else f"&{pname}")
        elif ptype == '&UserId':
            c_params.append(f"{pname}: *const c_char")
            decls.append(f"    let {pname}_parsed = match UserId::parse(unsafe {{ cstr({pname}) }}) {{ Ok(u) => u, Err(_) => return -1 }};")
            call_args.append(f"&{pname}_parsed")
        elif ptype == 'bool':
            c_params.append(f"{pname}: i32")
            decls.append(f"    let {pname} = {pname} != 0;")
            call_args.append(pname)
    c_params.append("op: *const c_char")
    out = ["#[unsafe(no_mangle)]",
           f"pub extern \"C\" fn barechat_{name}_start({', '.join(c_params)}) -> i32 {{",
           "    let bc = handle_ref!(handle, -1);",
           "    let room = match room_or_int(bc, unsafe { cstr(room_id) }) { Ok(r) => r, Err(e) => return e };"]
    out += decls
    out.append("    let op = unsafe { cstr(op) }.to_owned();")
    out.append(f"    spawn_async_job(bc, &op, async move {{ room.{name}({', '.join(call_args)}).await"
               ".map(|_| r#\"{\"ok\":true}\"#.to_string()).map_err(|e| e.to_string()) })")
    out.append("}")
    out.append("")
    return out


def gen_spec(ffi_room, ffi_client, ffi_enc):
    """Generate ffi_spec.yaml from discovered methods."""
    out = ["# AUTO-GENERATED by scripts/ffi_autogen.py — DO NOT EDIT", "# types: void, i32, string(json output)", "", "functions:"]
    for name, params, ret in ffi_room:
        out.append(gen_ffi_spec_entry('barechat_', name, [p.split(':')[0].strip() for p in params.split(',') if ':' in p and 'self' not in p]).rstrip())
    return '\n'.join(out)


def main():
    print("=== Auto-Generating FFI from matrix-rust-sdk ===")
    
    # Scan Room methods
    room_methods = extract_methods(os.path.join(SDK, 'room/mod.rs'))
    ffi_room = [(n,p,r) for n,p,r in room_methods if is_ffi_compatible(n,p,r) and is_void_ok(n,p,r) and n not in BLACKLIST and n in EXPORTED_ROOM_METHODS]
    ffi_room.sort(key=lambda m: EXPORTED_ROOM_METHODS.index(m[0]))
    
    # Scan Client methods
    client_methods = extract_methods(os.path.join(SDK, 'client/mod.rs'))
    ffi_client = [(n,p,r) for n,p,r in client_methods if is_ffi_compatible(n,p,r) and is_void_ok(n,p,r)]
    
    # Scan Encryption methods
    enc_methods = extract_methods(os.path.join(SDK, 'encryption/mod.rs'))
    ffi_enc = [(n,p,r) for n,p,r in enc_methods if is_ffi_compatible(n,p,r) and is_void_ok(n,p,r)]

    print(f"Room: {len(ffi_room)} FFI-compatible")
    print(f"Client: {len(ffi_client)} FFI-compatible")
    print(f"Encryption: {len(ffi_enc)} FFI-compatible")

    # Generate Rust wrappers
    rust_code = gen_room_wrappers(ffi_room)
    # Derived from this script's own location, not hardcoded: the absolute
    # '/opt/fluffychat/...' this used to carry stopped existing when the
    # checkout was renamed, so the script failed outright on every run.
    out_path = os.path.join(
        os.path.dirname(os.path.dirname(os.path.abspath(__file__))),
        'native', 'barechat_core', 'src', 'autogen.rs',
    )
    with open(out_path, 'w') as f:
        f.write(rust_code)
    print(f"\nGenerated: native/barechat_core/src/autogen.rs ({len(rust_code.splitlines())} lines)")

    # Generate spec
    spec = gen_spec(ffi_room, ffi_client, ffi_enc)
    print(f"\nSpec preview:\n{spec[:600]}...")

    print("\n=== Room methods to auto-generate ===")
    for n,p,r in ffi_room:
        print(f"  {n}()")

if __name__ == '__main__':
    main()
