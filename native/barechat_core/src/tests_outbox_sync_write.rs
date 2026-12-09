// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// Outbox step 3: ordering by created_at, delete-after-ack.
use crate::{
    outbox_count, outbox_delete, outbox_init, outbox_insert, outbox_insert_with_key, outbox_list, outbox_list_with_key,
};
use std::fs;
use std::thread;
use std::time::Duration;

#[test]
fn outbox_row_exists_before_network() {
    let dir = std::env::temp_dir().join("outbox_test4");
    let _ = fs::remove_dir_all(&dir);
    fs::create_dir_all(&dir).unwrap();
    let db = dir.to_str().unwrap();
    outbox_init(db).unwrap();
    let txn = outbox_insert(db, "!room:example.org", r#"{"body":"hi"}"#, None).unwrap();
    assert!(!txn.is_empty());
    assert_eq!(outbox_count(db).unwrap(), 1);
    let rows = outbox_list(db).unwrap();
    assert_eq!(rows.len(), 1);
    assert_eq!(rows[0].0, "!room:example.org");
    assert_eq!(rows[0].1, txn);
    outbox_delete(db, &txn).unwrap();
    assert_eq!(outbox_count(db).unwrap(), 0);
    let _ = fs::remove_dir_all(&dir);
}

#[test]
fn outbox_list_ordered_by_created_at() {
    let dir = std::env::temp_dir().join("outbox_test5");
    let _ = fs::remove_dir_all(&dir);
    fs::create_dir_all(&dir).unwrap();
    let db = dir.to_str().unwrap();
    outbox_init(db).unwrap();
    let t1 = outbox_insert(db, "!room:example.org", "first", None).unwrap();
    thread::sleep(Duration::from_millis(5));
    let t2 = outbox_insert(db, "!room:example.org", "second", None).unwrap();
    let rows = outbox_list(db).unwrap();
    assert_eq!(rows.len(), 2);
    assert_eq!(rows[0].1, t1);
    assert_eq!(rows[1].1, t2);
    let _ = fs::remove_dir_all(&dir);
}

#[test]
fn outbox_respawn_reuses_txn_id() {
    let dir = std::env::temp_dir().join("outbox_test6");
    let _ = fs::remove_dir_all(&dir);
    fs::create_dir_all(&dir).unwrap();
    let db = dir.to_str().unwrap();
    outbox_init(db).unwrap();
    let txn = outbox_insert(db, "!room:example.org", "payload", None).unwrap();
    let rows = outbox_list(db).unwrap();
    assert_eq!(rows.len(), 1);
    assert_eq!(rows[0].1, txn);
    outbox_delete(db, &txn).unwrap();
    assert_eq!(outbox_count(db).unwrap(), 0);
    let _ = fs::remove_dir_all(&dir);
}

/// Deleted outbox rows must not stay readable in free pages of the file.
#[test]
fn outbox_delete_leaves_no_plaintext_in_file() {
    let dir = std::env::temp_dir().join("outbox_secure_delete_test");
    let _ = fs::remove_dir_all(&dir);
    fs::create_dir_all(&dir).unwrap();
    let db = dir.to_str().unwrap();
    let marker = "SECRETMARKER-7f3a9c1e-outbox-body";
    let txn = outbox_insert(db, "!room:example.org", marker, None).unwrap();
    assert!(fs::read(dir.join("outbox.sqlite3")).unwrap().windows(marker.len()).any(|w| w == marker.as_bytes()));
    outbox_delete(db, &txn).unwrap();
    assert_eq!(outbox_count(db).unwrap(), 0);
    for name in ["outbox.sqlite3", "outbox.sqlite3-wal", "outbox.sqlite3-journal"] {
        if let Ok(bytes) = fs::read(dir.join(name)) {
            assert!(
                !bytes.windows(marker.len()).any(|w| w == marker.as_bytes()),
                "marker still readable in {name}"
            );
        }
    }
    let _ = fs::remove_dir_all(&dir);
}

/// With a store key the outbox body must not be readable anywhere in the
/// file, while the keyed list still hands back the plaintext body.
#[test]
fn outbox_body_encrypted_at_rest_with_store_key() {
    let dir = std::env::temp_dir().join("outbox_encrypt_at_rest");
    let _ = fs::remove_dir_all(&dir);
    fs::create_dir_all(&dir).unwrap();
    let db = dir.to_str().unwrap();
    let key = [0x2au8; 32];
    let marker = r#"{"body":"SECRETMARKER-b741c2d9-outbox-enc"}"#;
    let txn = outbox_insert_with_key(db, "!room:example.org", marker, None, Some(&key)).unwrap();
    let mut assert_no_marker = |stage: &str| {
        for name in ["outbox.sqlite3", "outbox.sqlite3-wal", "outbox.sqlite3-journal"] {
            if let Ok(bytes) = fs::read(dir.join(name)) {
                assert!(
                    !bytes.windows(marker.len()).any(|w| w == marker.as_bytes()),
                    "body still readable in {name} ({stage})"
                );
            }
        }
    };
    assert_no_marker("after insert");
    let rows = outbox_list_with_key(db, Some(&key)).unwrap();
    assert_eq!(rows.len(), 1);
    assert_eq!(rows[0].1, txn);
    assert_eq!(rows[0].2, marker);
    assert_no_marker("after list");
    // Reading again neither rewrites nor corrupts the stored row.
    let rows = outbox_list_with_key(db, Some(&key)).unwrap();
    assert_eq!(rows.len(), 1);
    assert_eq!(rows[0].2, marker);
    assert_no_marker("after second list");
    let _ = fs::remove_dir_all(&dir);
}

/// A plaintext row written by an older build migrates to encrypted at rest
/// on the first keyed read: same body returned, marker gone from the file.
#[test]
fn outbox_plaintext_row_migrates_on_keyed_list() {
    let dir = std::env::temp_dir().join("outbox_migrate_plaintext");
    let _ = fs::remove_dir_all(&dir);
    fs::create_dir_all(&dir).unwrap();
    let db = dir.to_str().unwrap();
    let key = [0x33u8; 32];
    let marker = "PLAINMARKER-m1grate-outbox";
    let txn = outbox_insert(db, "!room:example.org", marker, None).unwrap();
    assert!(fs::read(dir.join("outbox.sqlite3")).unwrap().windows(marker.len()).any(|w| w == marker.as_bytes()));
    let rows = outbox_list_with_key(db, Some(&key)).unwrap();
    assert_eq!(rows.len(), 1);
    assert_eq!(rows[0].1, txn);
    assert_eq!(rows[0].2, marker);
    for name in ["outbox.sqlite3", "outbox.sqlite3-wal", "outbox.sqlite3-journal"] {
        if let Ok(bytes) = fs::read(dir.join(name)) {
            assert!(
                !bytes.windows(marker.len()).any(|w| w == marker.as_bytes()),
                "plaintext row not migrated: marker still in {name}"
            );
        }
    }
    // The migrated row still reads back under the same key.
    let rows = outbox_list_with_key(db, Some(&key)).unwrap();
    assert_eq!(rows.len(), 1);
    assert_eq!(rows[0].2, marker);
    let _ = fs::remove_dir_all(&dir);
}

/// Without a store key the outbox stays plaintext, as before: the store key
/// and the outbox file belong to the same store, so no key means the store
/// itself is unencrypted.
#[test]
fn outbox_without_store_key_stays_plaintext() {
    let dir = std::env::temp_dir().join("outbox_no_key_fallback");
    let _ = fs::remove_dir_all(&dir);
    fs::create_dir_all(&dir).unwrap();
    let db = dir.to_str().unwrap();
    let marker = "OPENMARKER-n0key-outbox";
    let txn = outbox_insert(db, "!room:example.org", marker, None).unwrap();
    assert!(fs::read(dir.join("outbox.sqlite3")).unwrap().windows(marker.len()).any(|w| w == marker.as_bytes()));
    let rows = outbox_list_with_key(db, None).unwrap();
    assert_eq!(rows.len(), 1);
    assert_eq!(rows[0].1, txn);
    assert_eq!(rows[0].2, marker);
    let _ = fs::remove_dir_all(&dir);
}

/// A row written under one key is not handed out under another: the keyed
/// list comes back without it, the row survives in the table, and the right
/// key still reads it. Failing closed is what stops a wrong-key flush from
/// sending ciphertext garbage to a room.
#[test]
fn outbox_wrong_key_does_not_return_or_drop_row() {
    let dir = std::env::temp_dir().join("outbox_wrong_key");
    let _ = fs::remove_dir_all(&dir);
    fs::create_dir_all(&dir).unwrap();
    let db = dir.to_str().unwrap();
    let good = [0x11u8; 32];
    let wrong = [0x22u8; 32];
    let marker = r#"{"body":"WRONGKEYMARKER-9d0e1f2a"}"#;
    outbox_insert_with_key(db, "!room:example.org", marker, None, Some(&good)).unwrap();
    let rows = outbox_list_with_key(db, Some(&wrong)).unwrap();
    assert!(rows.is_empty(), "wrong key must not yield the body");
    assert_eq!(outbox_count(db).unwrap(), 1, "unreadable row must stay in the table");
    let rows = outbox_list_with_key(db, Some(&good)).unwrap();
    assert_eq!(rows.len(), 1);
    assert_eq!(rows[0].2, marker);
    let _ = fs::remove_dir_all(&dir);
}

/// The ciphertext is bound to its row identity (txn_id + room) as AAD:
/// rewriting the room column behind the row's back must fail decryption
/// instead of yielding the body for another room.
#[test]
fn outbox_ciphertext_bound_to_room_via_aad() {
    let dir = std::env::temp_dir().join("outbox_aad_binding");
    let _ = fs::remove_dir_all(&dir);
    fs::create_dir_all(&dir).unwrap();
    let db = dir.to_str().unwrap();
    let key = [0x44u8; 32];
    let marker = r#"{"body":"AADMIRROR-4a4d4out"}"#;
    let txn = outbox_insert_with_key(db, "!room:example.org", marker, None, Some(&key)).unwrap();
    let conn = rusqlite::Connection::open(dir.join("outbox.sqlite3")).unwrap();
    conn.execute(
        "UPDATE outbox SET room = '!other:example.org' WHERE txn_id = ?1",
        [&txn],
    )
    .unwrap();
    drop(conn);
    let rows = outbox_list_with_key(db, Some(&key)).unwrap();
    assert!(rows.is_empty(), "swapped room must fail decryption");
    assert_eq!(outbox_count(db).unwrap(), 1, "unreadable row must stay in the table");
    let _ = fs::remove_dir_all(&dir);
}
