// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_AI_HEADER
// module: native/barechat_core/src/hub_node.rs
// purpose: The hub inside the app: one `runtime::embed::HubNode` per process over
//   a directory in the app's own data, with the C exports the app calls.
// intent: no server, account or external program; the view and the actions are
//   the hub plugin's, this module only holds the node and carries JSON across.
// contract: every export answers `{"ok": <value>}` or `{"error": "<text>",
//   "kind": "<word>"}` (the kinds are the node's `HubError` ones), the
//   string is freed with `barechat_free_string`. Calls block on disk (sync on the
//   network): the app makes them off the UI thread.
// invariant: at most one node is open; no call holds the lock while it runs.
//   The storage key is held in memory only and is part of no answer or log.
// END_AI_HEADER

use std::os::raw::c_char;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, MutexGuard};

use ffi_core::{to_c_string, try_cstr};
use runtime::embed::{HubError, HubNode};
use serde_json::{json, Value};

struct Open {
    dir: PathBuf,
    store_key: Option<[u8; 32]>,
    node: Arc<HubNode>,
}

static HUB: Mutex<Option<Open>> = Mutex::new(None);

/// A call that panicked poisons the lock; the hub's state is its files, so the
/// next call goes on.
fn lock() -> MutexGuard<'static, Option<Open>> {
    HUB.lock().unwrap_or_else(|poisoned| poisoned.into_inner())
}

// START_HUB_NODE_FILE
/// purpose: `<hub dir>.node`. The whole directory name is kept: `with_extension`
///   would give `hub.a` and `hub.b` the same file.
fn node_file(dir: &Path) -> Result<PathBuf, String> {
    let mut name = dir.file_name().ok_or("hub node name: the hub folder has no name")?.to_os_string();
    name.push(".node");
    Ok(dir.with_file_name(name))
}
// END_HUB_NODE_FILE

// START_HUB_NODE_NAME
/// purpose: the name this device writes its hub records under; made once and
///   kept beside the hub directory, so it is not part of what is replicated.
fn node_name(dir: &Path) -> Result<String, String> {
    let file = node_file(dir)?;
    if let Ok(name) = std::fs::read_to_string(&file) {
        if !name.trim().is_empty() {
            return Ok(name.trim().to_owned());
        }
    }
    let random = ruma::TransactionId::new().to_string();
    let name = format!("bc-{}", &random[random.len() - 8..]);
    if let Some(parent) = file.parent() {
        std::fs::create_dir_all(parent).map_err(|e| format!("hub node name: {e}"))?;
    }
    std::fs::write(&file, &name).map_err(|e| format!("hub node name: {e}"))?;
    Ok(name)
}
// END_HUB_NODE_NAME

// START_HUB_NODE_OPEN
/// purpose: open the hub in `dir`, making it when there is none; the same
///   directory and key again keeps the node already open. `store_key` seals the
///   device key of a repository connection; without one it is kept as given and
///   the status says "key_storage": "plain".
pub fn open(dir: &Path, store_key: Option<[u8; 32]>) -> Result<String, HubError> {
    let mut hub = lock();
    let node = node_name(dir)?;
    if hub.as_ref().is_none_or(|open| open.dir != dir || open.store_key != store_key) {
        // Released first: a hub directory has one writer.
        *hub = None;
        *hub = Some(Open {
            dir: dir.to_owned(),
            store_key,
            node: Arc::new(HubNode::open_with_store_key(dir, &node, store_key)?),
        });
    }
    Ok(json!({ "node": node }).to_string())
}
// END_HUB_NODE_OPEN

/// purpose: let go of the open hub, so its files can be removed; nothing open
///   is not an error. A call still running holds the node until it returns.
pub fn close() -> Result<String, HubError> {
    lock().take();
    Ok("{}".to_owned())
}

/// The open node, outside the lock: a long call (join, sync) must not keep
/// `status` from reading its progress.
fn node() -> Result<Arc<HubNode>, String> {
    lock()
        .as_ref()
        .map(|open| open.node.clone())
        .ok_or_else(|| "hub is not open".to_owned())
}

/// purpose: the hub's project rooms.
pub fn rooms() -> Result<String, HubError> {
    Ok(node()?.rooms()?)
}

/// purpose: the view package of one room.
pub fn view(room_id: &str) -> Result<String, HubError> {
    Ok(node()?.view(room_id)?)
}

/// purpose: one hub action (task_add, task_set, task_list, report, ...).
pub fn call(tool: &str, args_json: &str) -> Result<String, HubError> {
    Ok(node()?.call(tool, args_json)?)
}

/// purpose: connect the hub kept in a git repository and load it. The record is
///   {"url","node"} for a local path, {"url","host_key","node","key"} over ssh;
///   it carries the device key and is never logged.
pub fn join(record: &str) -> Result<String, HubError> {
    node()?.join(record)
}

/// purpose: synchronise with the configured nodes.
pub fn sync() -> Result<String, HubError> {
    node()?.sync()
}

/// purpose: the sync state, with the load progress while a join runs.
pub fn status() -> Result<String, HubError> {
    Ok(node()?.status())
}

/// The envelope of every export.
pub fn envelope(answer: Result<String, HubError>) -> Value {
    match answer.and_then(|text| {
        serde_json::from_str::<Value>(&text)
            .map_err(|e| format!("hub answer is not JSON: {e}").into())
    }) {
        Ok(value) => json!({ "ok": value }),
        Err(error) => json!({ "error": error.message, "kind": error.kind }),
    }
}

fn reply(answer: Result<String, HubError>) -> *mut c_char {
    to_c_string(&envelope(answer).to_string())
}

fn arg<'a>(ptr: *const c_char) -> Result<&'a str, String> {
    // SAFETY: the caller passes a NUL-terminated string or null, which is refused.
    unsafe { try_cstr(ptr) }.map_err(|_| "bad string argument".to_owned())
}

// START_HUB_NODE_STORE_KEY
/// purpose: the key as `barechat_init` takes it, base64 of 32 bytes; null or
///   empty when the platform has no secure storage. Anything else is refused, so
///   a damaged key never turns into storage in the open.
fn store_key(ptr: *const c_char) -> Result<Option<[u8; 32]>, String> {
    if ptr.is_null() {
        return Ok(None);
    }
    match arg(ptr)? {
        "" => Ok(None),
        text => crate::client_build::decode_store_key(text)
            .map(Some)
            .ok_or_else(|| "the storage key is not 32 bytes of base64".to_owned()),
    }
}
// END_HUB_NODE_STORE_KEY

#[unsafe(no_mangle)]
pub extern "C" fn barechat_hub_open(dir: *const c_char, key: *const c_char) -> *mut c_char {
    reply(arg(dir)
        .map_err(HubError::from)
        .and_then(|dir| open(Path::new(dir), store_key(key)?)))
}

#[unsafe(no_mangle)]
pub extern "C" fn barechat_hub_close() -> *mut c_char {
    reply(close())
}

#[unsafe(no_mangle)]
pub extern "C" fn barechat_hub_rooms() -> *mut c_char {
    reply(rooms())
}

#[unsafe(no_mangle)]
pub extern "C" fn barechat_hub_view(room_id: *const c_char) -> *mut c_char {
    reply(arg(room_id).map_err(HubError::from).and_then(view))
}

#[unsafe(no_mangle)]
pub extern "C" fn barechat_hub_call(tool: *const c_char, args_json: *const c_char) -> *mut c_char {
    reply(arg(tool)
        .map_err(HubError::from)
        .and_then(|tool| call(tool, arg(args_json)?)))
}

#[unsafe(no_mangle)]
pub extern "C" fn barechat_hub_join(record: *const c_char) -> *mut c_char {
    reply(arg(record).map_err(HubError::from).and_then(join))
}

#[unsafe(no_mangle)]
pub extern "C" fn barechat_hub_sync() -> *mut c_char {
    reply(sync())
}

#[unsafe(no_mangle)]
pub extern "C" fn barechat_hub_status() -> *mut c_char {
    reply(status())
}

#[cfg(test)]
mod tests {
    use super::*;

    // CONTRACT: A refusal of the node crosses the export with its kind.
    #[test]
    fn the_envelope_carries_the_kind_of_a_refusal() {
        let refused = envelope(Err(HubError::new("server-key", "not the key")));
        assert_eq!(refused, json!({"error": "not the key", "kind": "server-key"}));
        let own = envelope(Err("hub is not open".into()));
        assert_eq!(own["kind"], "local");
    }
}
