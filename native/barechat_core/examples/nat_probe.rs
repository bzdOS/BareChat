// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

//! purpose: The STUN probe: one UDP socket sends STUN Binding requests to
//!   the public STUN servers, the responses give the external address:port
//!   each server sees for this machine, and one line is printed: the number
//!   of servers and the observed ports.

use std::net::{Ipv4Addr, SocketAddr, ToSocketAddrs, UdpSocket};
use std::time::Duration;

const STUN_SERVERS: [(&str, u16); 3] = [
    ("stun.l.google.com", 19302),
    ("stun1.l.google.com", 19302),
    ("stun.sipgate.net", 3478),
];

// START_STUN_SERVERS_RESOLVE
/// purpose: The STUN server addresses to probe: every configured server
///   that resolves on this machine.
/// input: none.
/// output: one address per resolvable configured server.
/// sideEffects: none.
fn resolve_stun_servers() -> Vec<SocketAddr> {
    let mut servers = Vec::new();
    for (host, port) in STUN_SERVERS {
        if let Ok(mut addrs) = format!("{host}:{port}").to_socket_addrs() {
            if let Some(addr) = addrs.next() {
                servers.push(addr);
            }
        }
    }
    servers
}
// END_STUN_SERVERS_RESOLVE

// START_STUN_BINDING_REQUEST
/// purpose: A STUN Binding Request message: type Binding, no attributes.
/// input: `transaction`: the transaction id to stamp.
/// output: the 20-byte request message.
/// sideEffects: none.
fn binding_request(transaction: u32) -> [u8; 20] {
    let mut msg = [0u8; 20];
    msg[0..2].copy_from_slice(&1u16.to_be_bytes());
    msg[2..4].copy_from_slice(&0u16.to_be_bytes());
    msg[4..8].copy_from_slice(&[0x21, 0x12, 0xA4, 0x42]);
    msg[8..12].copy_from_slice(&transaction.to_be_bytes());
    msg
}
// END_STUN_BINDING_REQUEST

// START_STUN_MAPPED_ADDRESS
/// purpose: The external address a STUN success message reports: the
///   MAPPED-ADDRESS attribute (0x0001), or XOR-MAPPED-ADDRESS (0x0020)
///   un-XORed with the STUN magic cookie.
/// input: `data`: the response datagram.
/// output: Some((address, port)) or None.
/// sideEffects: none.
fn parse_stun_mapped(data: &[u8]) -> Option<(Ipv4Addr, u16)> {
    if data.len() < 20 || data[4..8] != [0x21, 0x12, 0xA4, 0x42] {
        return None;
    }
    if u16::from_be_bytes([data[0], data[1]]) & 0x0110 != 0x0100 {
        return None;
    }
    let length = u16::from_be_bytes([data[2], data[3]]) as usize;
    let end = (20 + length).min(data.len());
    let mut pos = 20;
    while pos + 4 <= end {
        let attr_type = u16::from_be_bytes([data[pos], data[pos + 1]]);
        let attr_len = u16::from_be_bytes([data[pos + 2], data[pos + 3]]) as usize;
        pos += 4;
        if pos + attr_len > end {
            break;
        }
        if attr_type == 0x0001 || attr_type == 0x0020 {
            if attr_len < 8 {
                break;
            }
            // The attribute value is 8 bytes: one zero pad byte, the
            // address family (0x01 = IPv4), the port (2 bytes), the
            // IPv4 address (4 bytes).
            let value = &data[pos..pos + 8];
            if value[0] != 0 || value[1] != 0x01 {
                break;
            }
            let port = if attr_type == 0x0001 {
                u16::from_be_bytes([value[2], value[3]])
            } else {
                // XOR-MAPPED-ADDRESS: port XOR the first two magic-cookie
                // bytes, address XOR the full magic cookie.
                u16::from_be_bytes([value[2] ^ 0x21, value[3] ^ 0x12])
            };
            let ip = if attr_type == 0x0001 {
                Ipv4Addr::new(value[4], value[5], value[6], value[7])
            } else {
                Ipv4Addr::new(
                    value[4] ^ 0x21,
                    value[5] ^ 0x12,
                    value[6] ^ 0xA4,
                    value[7] ^ 0x42,
                )
            };
            return Some((ip, port));
        }
        pos += attr_len;
    }
    None
}
// END_STUN_MAPPED_ADDRESS

fn main() {
    let servers = resolve_stun_servers();
    if servers.is_empty() {
        println!("servers=0 ports=none");
        return;
    }
    let sock = match UdpSocket::bind("0.0.0.0:0") {
        Ok(sock) => sock,
        Err(_) => {
            println!("servers=0 ports=none");
            return;
        }
    };
    sock.set_read_timeout(Some(Duration::from_secs(2))).ok();
    let txs: Vec<u32> = (0..servers.len() as u32)
        .map(|i| i.wrapping_mul(0x9E3779B1))
        .collect();
    for (i, addr) in servers.iter().enumerate() {
        let request = binding_request(txs[i]);
        let _ = sock.send_to(&request, addr);
    }
    let mut observed: Vec<Option<(Ipv4Addr, u16)>> = vec![None; servers.len()];
    let mut buf = [0u8; 2048];
    while let Ok((n, _addr)) = sock.recv_from(&mut buf) {
        let data = &buf[..n];
        if let Some((ip, port)) = parse_stun_mapped(data) {
            if n >= 12 {
                let tx = u32::from_be_bytes([data[8], data[9], data[10], data[11]]);
                if let Some(i) = txs.iter().position(|&t| t == tx) {
                    if observed[i].is_none() {
                        observed[i] = Some((ip, port));
                    }
                }
            }
        }
    }
    let mut ports: Vec<String> = Vec::new();
    for entry in observed {
        if let Some((ip, port)) = entry {
            ports.push(format!("{ip}:{port}"));
        }
    }
    let list = if ports.is_empty() {
        "none".to_string()
    } else {
        ports.join(",")
    };
    println!("servers={} ports={}", servers.len(), list);
}
