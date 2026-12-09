// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

//! Devices an account left behind (every scenario login makes a new device).
//! Each dead device is a recipient whose one-time key is gone, and an encrypted
//! send waits in the key claim back-off for every one of them. Matrix-generic:
//! `GET /devices`, `DELETE /devices` with password UIA.

use matrix_sdk::Client;
use ruma::api::client::uiaa;
use std::collections::BTreeSet;

/// A device as `GET /devices` lists it: id and last-seen time (ms), if the server has one.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct DeviceSeen { pub id: String, pub last_seen_ms: Option<u64> }

/// Pure: the devices that count as stale. Never `current` (the session doing
/// the cleanup), never a device seen within `older_than_ms` of `now_ms`
/// (including one seen in the future of a skewed clock). A device the server
/// never saw at all counts as stale. Result is sorted by id.
pub fn stale_devices(devices: &[DeviceSeen], current: &str, now_ms: u64, older_than_ms: u64) -> Vec<String> {
    let set: BTreeSet<String> = devices.iter()
        .filter(|d| d.id != current)
        .filter(|d| match d.last_seen_ms {
            Some(t) => now_ms.saturating_sub(t) > older_than_ms,
            None => true,
        })
        .map(|d| d.id.clone())
        .collect();
    set.into_iter().collect()
}

/// Lists the account's devices, picks the stale ones and (unless `dry_run`)
/// deletes them, in batches, with the password as UIA answer. The password goes
/// only into the request body. Returns (listed, stale, deleted).
pub async fn prune_devices(client: &Client, password: &str, older_than_hours: u64, dry_run: bool) -> Result<(usize, Vec<String>, usize), String> {
    let uid = client.user_id().ok_or("not logged in")?.to_string();
    let current = client.device_id().map(|d| d.to_string()).unwrap_or_default();
    let listed = client.devices().await.map_err(|e| e.to_string())?.devices;
    let seen: Vec<DeviceSeen> = listed.iter()
        .map(|d| DeviceSeen { id: d.device_id.to_string(), last_seen_ms: d.last_seen_ts.map(|t| u64::from(t.0)) })
        .collect();
    let now_ms = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_millis() as u64).unwrap_or(0);
    let stale = stale_devices(&seen, &current, now_ms, older_than_hours.saturating_mul(3_600_000));
    let mut deleted = 0;
    if !dry_run {
        for chunk in stale.chunks(50) {
            let ids: Vec<ruma::OwnedDeviceId> = chunk.iter().map(|s| ruma::OwnedDeviceId::from(s.as_str())).collect();
            match client.delete_devices(&ids, None).await {
                Ok(_) => {}
                Err(e) => {
                    let Some(info) = e.as_uiaa_response() else { return Err(e.to_string().replace(password, "<password>")) };
                    let mut auth = uiaa::Password::new(
                        uiaa::UserIdentifier::Matrix(uiaa::MatrixUserIdentifier::new(uid.clone())),
                        password.to_owned());
                    auth.session = info.session.clone();
                    client.delete_devices(&ids, Some(uiaa::AuthData::Password(auth))).await
                        .map_err(|e| e.to_string().replace(password, "<password>"))?;
                }
            }
            deleted += chunk.len();
        }
    }
    Ok((seen.len(), stale, deleted))
}
