// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_AI_HEADER
// module: local_store
// purpose: durable, encrypted records of one store directory (`local.sqlite3`), for what the
//   app keeps beside the SDK store: conversation content that must not sit in preferences.
// deps: rusqlite; the outbox at-rest cipher (same key form, same "no key means an
//   unencrypted store" meaning).
// END_AI_HEADER

use std::os::raw::c_char;

use serde_json::{json, Value};

use crate::client_build::decode_store_key;
use crate::outbox::{decrypt_outbox_content, encrypt_outbox_content};

/// The file inside the store directory.
pub(crate) const LOCAL_STORE_FILE: &str = "local.sqlite3";

const SCHEMA: &str = "
CREATE TABLE IF NOT EXISTS meta (name TEXT PRIMARY KEY, value TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS records (
  kind TEXT NOT NULL, id TEXT NOT NULL, value TEXT NOT NULL, PRIMARY KEY (kind, id));
";

/// What an encrypted database holds under `meta.canary`, sealed with its key.
const CANARY: &str = "barechat-local-store";
/// `meta.canary` of a database made where there is no secure storage.
const PLAIN: &str = "plain";

/// The key the rows of this database are sealed with, settled by the canary written when the
/// database was made: a sealed one opens with that key only, a plain one ignores any key.
fn settle_key(tx: &rusqlite::Transaction, key: Option<[u8; 32]>) -> Result<Option<[u8; 32]>, String> {
    use rusqlite::OptionalExtension;
    let canary: Option<String> = tx
        .query_row("SELECT value FROM meta WHERE name='canary'", [], |r| r.get(0))
        .optional()
        .map_err(|e| e.to_string())?;
    match canary {
        None => {
            let value = match &key {
                Some(k) => encrypt_outbox_content(CANARY, "canary", "meta", k)?,
                None => PLAIN.to_owned(),
            };
            tx.execute("INSERT INTO meta (name, value) VALUES ('canary', ?1)", [value])
                .map_err(|e| e.to_string())?;
            Ok(key)
        }
        Some(v) if v == PLAIN => Ok(None),
        Some(v) => {
            let k = key.ok_or("no_key")?;
            if decrypt_outbox_content(&v, "canary", "meta", &k).as_deref() != Some(CANARY) {
                return Err("wrong_key".into());
            }
            Ok(Some(k))
        }
    }
}

fn text<'a>(op: &'a [Value], at: usize) -> Result<&'a str, String> {
    op.get(at).and_then(Value::as_str).ok_or_else(|| "bad_request".to_owned())
}

// START_LOCAL_STORE_RUN
/// purpose: apply `ops` to the database of `dir` in one transaction, in order.
/// input: ops - `["put", kind, id, value]`, `["del", kind, id]`, `["clear", kind]`,
///   `["list", kind]`; key - the store key, None where there is no secure storage.
/// output: one `[[id, value], ...]` per "list", rows in id order. A row whose seal does not
///   open is left in place and not listed.
/// sideEffects: creates the directory and the database. Everything is on disk when this
///   returns Ok; on Err nothing was changed.
pub(crate) fn run(dir: &str, key: Option<[u8; 32]>, ops: &[Value]) -> Result<Vec<Value>, String> {
    std::fs::create_dir_all(dir).map_err(|e| e.to_string())?;
    let path = std::path::Path::new(dir).join(LOCAL_STORE_FILE);
    let mut conn = rusqlite::Connection::open(path).map_err(|e| e.to_string())?;
    conn.busy_timeout(std::time::Duration::from_secs(10)).map_err(|e| e.to_string())?;
    conn.execute_batch("PRAGMA secure_delete=ON; PRAGMA synchronous=FULL;")
        .map_err(|e| e.to_string())?;
    conn.execute_batch(SCHEMA).map_err(|e| e.to_string())?;
    let tx = conn
        .transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)
        .map_err(|e| e.to_string())?;
    let key = settle_key(&tx, key)?;
    let mut lists = Vec::new();
    for op in ops {
        let op = op.as_array().ok_or("bad_request")?;
        let kind = text(op, 1)?;
        match text(op, 0)? {
            "put" => {
                let (id, value) = (text(op, 2)?, text(op, 3)?);
                let stored = match &key {
                    Some(k) => encrypt_outbox_content(value, id, kind, k)?,
                    None => value.to_owned(),
                };
                tx.execute(
                    "INSERT OR REPLACE INTO records (kind, id, value) VALUES (?1, ?2, ?3)",
                    [kind, id, stored.as_str()],
                )
                .map_err(|e| e.to_string())?;
            }
            "del" => {
                tx.execute("DELETE FROM records WHERE kind=?1 AND id=?2", [kind, text(op, 2)?])
                    .map_err(|e| e.to_string())?;
            }
            "clear" => {
                tx.execute("DELETE FROM records WHERE kind=?1", [kind]).map_err(|e| e.to_string())?;
            }
            "list" => {
                let mut st = tx
                    .prepare("SELECT id, value FROM records WHERE kind=?1 ORDER BY id")
                    .map_err(|e| e.to_string())?;
                let rows = st
                    .query_map([kind], |r| Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?)))
                    .map_err(|e| e.to_string())?;
                let mut out = Vec::new();
                for row in rows {
                    let (id, stored) = row.map_err(|e| e.to_string())?;
                    let value = match &key {
                        Some(k) => decrypt_outbox_content(&stored, &id, kind, k),
                        None => Some(stored),
                    };
                    if let Some(value) = value {
                        out.push(json!([id, value]));
                    }
                }
                lists.push(Value::Array(out));
            }
            _ => return Err("bad_request".into()),
        }
    }
    tx.commit().map_err(|e| e.to_string())?;
    Ok(lists)
}
// END_LOCAL_STORE_RUN

/// `{"key": base64|"", "ops": [...]}` to `{"ok": [lists]}` or `{"error": word}`.
fn answer(dir: &str, request: &str) -> Value {
    let done = serde_json::from_str::<Value>(request)
        .map_err(|_| "bad_request".to_owned())
        .and_then(|r| {
            let key = r["key"].as_str().unwrap_or_default();
            let decoded = decode_store_key(key);
            if decoded.is_none() && !key.is_empty() {
                return Err("bad_key".into());
            }
            run(dir, decoded, r["ops"].as_array().ok_or("bad_request")?)
        });
    match done {
        Ok(lists) => json!({ "ok": lists }),
        Err(e) => json!({ "error": e }),
    }
}

/// See [run]; neither argument is logged.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_local_store(dir: *const c_char, request: *const c_char) -> *mut c_char {
    let dir = ffi_core::cstr_arg!(dir);
    let request = ffi_core::cstr_arg!(request);
    ffi_core::to_c_string(&answer(dir, request).to_string())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn dir(name: &str) -> String {
        let d = std::env::temp_dir().join(format!("bc-local-store-{}-{name}", std::process::id()));
        let _ = std::fs::remove_dir_all(&d);
        d.to_str().unwrap().to_owned()
    }

    fn put(kind: &str, id: &str, value: &str) -> Value {
        json!(["put", kind, id, value])
    }

    fn list(dir: &str, key: Option<[u8; 32]>, kind: &str) -> Value {
        run(dir, key, &[json!(["list", kind])]).unwrap().remove(0)
    }

    #[test]
    fn what_is_saved_is_read_back_sealed_and_in_order() {
        let d = dir("sealed");
        let key = Some([7u8; 32]);
        run(&d, key, &[put("msg", "1", "second"), put("msg", "0", "first words"), put("other", "0", "x")]).unwrap();
        assert_eq!(list(&d, key, "msg"), json!([["0", "first words"], ["1", "second"]]));
        let disk = std::fs::read(std::path::Path::new(&d).join(LOCAL_STORE_FILE)).unwrap();
        assert!(!String::from_utf8_lossy(&disk).contains("first words"));
        run(&d, key, &[json!(["del", "msg", "0"])]).unwrap();
        assert_eq!(list(&d, key, "msg"), json!([["1", "second"]]));
        run(&d, key, &[json!(["clear", "msg"])]).unwrap();
        assert_eq!(list(&d, key, "msg"), json!([]));
        assert_eq!(list(&d, key, "other"), json!([["0", "x"]]));
        std::fs::remove_dir_all(&d).unwrap();
    }

    #[test]
    fn a_sealed_database_is_refused_without_its_key_and_left_as_it_is() {
        let d = dir("foreign");
        let key = Some([1u8; 32]);
        run(&d, key, &[put("k", "a", "kept")]).unwrap();
        for (other, word) in [(None, "no_key"), (Some([2u8; 32]), "wrong_key")] {
            let refused = run(&d, other, &[json!(["clear", "k"]), put("k", "b", "new")]);
            assert_eq!(refused.unwrap_err(), word);
        }
        assert_eq!(list(&d, key, "k"), json!([["a", "kept"]]));
        std::fs::remove_dir_all(&d).unwrap();
    }

    #[test]
    fn a_database_made_without_a_key_stays_plain() {
        let d = dir("plain");
        run(&d, None, &[put("k", "a", "v")]).unwrap();
        run(&d, Some([3u8; 32]), &[put("k", "b", "w")]).unwrap();
        assert_eq!(list(&d, None, "k"), json!([["a", "v"], ["b", "w"]]));
        std::fs::remove_dir_all(&d).unwrap();
    }

    #[test]
    fn a_request_that_fails_changes_nothing() {
        let d = dir("atomic");
        run(&d, None, &[put("k", "a", "v")]).unwrap();
        assert!(run(&d, None, &[json!(["clear", "k"]), json!(["put", "k"])]).is_err());
        assert_eq!(list(&d, None, "k"), json!([["a", "v"]]));
        std::fs::remove_dir_all(&d).unwrap();
    }

    /// Run again as a child of the test below, which kills it the moment the answer is out.
    #[test]
    fn child_saves_answers_and_waits() {
        let Ok(d) = std::env::var("BC_LOCAL_STORE_CHILD") else { return };
        let request = json!({"key": "", "ops": [put("k", "a", "said before the kill")]});
        assert_eq!(answer(&d, &request.to_string()), json!({"ok": []}));
        println!("saved");
        loop {
            std::thread::sleep(std::time::Duration::from_secs(1));
        }
    }

    #[test]
    fn a_process_killed_right_after_saved_loses_nothing() {
        use std::io::BufRead;
        let d = dir("killed");
        let mut child = std::process::Command::new(std::env::current_exe().unwrap())
            .args(["--exact", "local_store::tests::child_saves_answers_and_waits", "--nocapture"])
            .env("BC_LOCAL_STORE_CHILD", &d)
            .stdout(std::process::Stdio::piped())
            .spawn()
            .unwrap();
        let out = std::io::BufReader::new(child.stdout.take().unwrap());
        assert!(out.lines().any(|l| l.unwrap().ends_with("saved")));
        child.kill().unwrap();
        child.wait().unwrap();
        assert_eq!(list(&d, None, "k"), json!([["a", "said before the kill"]]));
        std::fs::remove_dir_all(&d).unwrap();
    }
}
