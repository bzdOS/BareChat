// START_AI_HEADER
// MODULE: tests/observer_admin.rs
// PURPOSE: Process-level test of the admin CLI: `mrgd-admin observer` appends the
//          observer record to accounts.jsonl, writes the token to the given path
//          with mode 600, never prints the token to stdout/stderr, and the minted
//          token verifies against the same secret. Then a real matrix-hs starts on
//          that data dir and the token works for /sync while writes are 403.
//          The secret is generated per run and is a test value only — nothing here
//          is or carries a production credential.
// DEPENDENCIES: mrgd lib (auth), mrgd-admin + matrix-hs bins (crate::matrix_hs_bin()), std, libc
// PUBLIC_API: admin_mints_observer_token_to_600_file_and_server_accepts_it
// END_AI_HEADER

use std::io::{Read, Write};
use std::net::{TcpListener, TcpStream};
use std::os::unix::fs::PermissionsExt;
use std::process::{Child, Command, Stdio};
use std::time::{Duration, Instant};

// free_port:start
//   purpose: Ask the kernel for an unused loopback port.
//   input:  none
//   output: u16
//   sideEffects: binds and drops a listener on 127.0.0.1:0
// free_port:end
fn free_port() -> u16 {
    TcpListener::bind("127.0.0.1:0").unwrap().local_addr().unwrap().port()
}

// request:start
//   purpose: One raw HTTP/1.1 request over a fresh loopback connection, returning
//            (status line, body). GET carries no body; writes carry "{}".
//   input:  method, port, path, optional bearer token
//   output: (String like "HTTP/1.1 403 Forbidden", String body)
//   sideEffects: opens/closes one socket
// request:end
fn request(method: &str, port: u16, path: &str, bearer: Option<&str>) -> (String, String) {
    let mut s = TcpStream::connect(("127.0.0.1", port)).expect("connect");
    s.set_read_timeout(Some(Duration::from_secs(5))).unwrap();
    let auth = bearer.map(|t| format!("Authorization: Bearer {t}\r\n")).unwrap_or_default();
    let head = if method == "GET" {
        format!("{method} {path} HTTP/1.1\r\nHost: 127.0.0.1\r\n{auth}Connection: close\r\n\r\n")
    } else {
        format!("{method} {path} HTTP/1.1\r\nHost: 127.0.0.1\r\n{auth}Content-Length: 2\r\nConnection: close\r\n\r\n{{}}")
    };
    s.write_all(head.as_bytes()).unwrap();
    let mut buf = String::new();
    s.read_to_string(&mut buf).unwrap();
    let mut parts = buf.splitn(2, "\r\n\r\n");
    let status = parts.next().unwrap_or("").lines().next().unwrap_or("").to_string();
    let body = parts.next().unwrap_or("").to_string();
    (status, body)
}

fn child_stderr(child: &mut Child) -> String {
    match child.stderr.take() {
        Some(mut se) => {
            let mut err = String::new();
            let _ = se.read_to_string(&mut err);
            err
        }
        None => String::new(),
    }
}

// wait_up:start
//   purpose: Poll /_matrix/client/versions until 200, failing if the child dies or 30s pass;
//            on a panic the child's piped stderr is drained and shown.
//   input:  child — &mut Child; port
//   output: none
//   sideEffects: connects to the loopback port repeatedly
// wait_up:end
fn wait_up(child: &mut Child, port: u16) {
    let t0 = Instant::now();
    loop {
        // Soft probe: the listener may not exist yet, which is not an error here.
        if let Ok(mut s) = TcpStream::connect(("127.0.0.1", port)) {
            let _ = s.set_read_timeout(Some(Duration::from_secs(2)));
            let _ = s
                .write_all(b"GET /_matrix/client/versions HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n");
            let mut b = String::new();
            let _ = s.read_to_string(&mut b);
            if b.lines().next().unwrap_or("").contains(" 200") {
                return;
            }
        }
        match child.try_wait() {
            Ok(Some(_)) => panic!("server exited before serving; child stderr:\n{}", child_stderr(child)),
            Ok(None) => {}
            Err(e) => panic!("wait_up: try_wait failed: {e}"),
        }
        assert!(t0.elapsed() < Duration::from_secs(30), "server did not start");
        std::thread::sleep(Duration::from_millis(100));
    }
}

// admin_mints_observer_token_to_600_file_and_server_accepts_it:start
//   purpose: Full acceptance of the admin-tool rule: token into the named file at
//            mode 600, never printed; the record replays into a real server which
//            accepts the token for /sync (200) and refuses writes (403 M_FORBIDDEN).
//   input:  none (temp dir, per-run generated secret)
//   output: assertions; kills the server and removes the temp dir
//   sideEffects: spawns mrgd-admin and matrix-hs, writes temp files
// admin_mints_observer_token_to_600_file_and_server_accepts_it:end
#[test]
fn admin_mints_observer_token_to_600_file_and_server_accepts_it() {
    let dir = std::env::temp_dir().join(format!("mrgd-obsadm-{}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    let token_file = dir.join("observer.token");
    let secret = format!(
        "obs-{:x}-{:x}",
        std::process::id(),
        std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_nanos()
    );

    let out = Command::new(crate::matrix_hs_bin())
        .env("MATRIX_HS_TOKEN_SECRET", &secret)
        .env_remove("MATRIX_HS_DATA_DIR")
        .env_remove("MATRIX_HS_SERVER_NAME")
        .args([
            "admin",
            "observer",
            "--data-dir",
            &dir.to_string_lossy(),
            "--user",
            "observer",
            "--server",
            "test.local",
            "--token-file",
            &token_file.to_string_lossy(),
        ])
        .output()
        .expect("spawn mrgd-admin");
    assert!(out.status.success(), "mrgd-admin must exit 0; stderr: {}", String::from_utf8_lossy(&out.stderr));
    let stdout = String::from_utf8_lossy(&out.stdout).to_string();
    let stderr = String::from_utf8_lossy(&out.stderr).to_string();
    assert!(stdout.contains("@observer:test.local"), "stdout must name the account; got {stdout}");

    let token = std::fs::read_to_string(&token_file).unwrap().trim().to_string();
    assert!(token.starts_with("mxt_"), "token must be an mxt_ token");
    assert!(
        !stdout.contains(&token) && !stderr.contains(&token),
        "admin output must not print the token"
    );
    assert!(!stdout.contains(&secret) && !stderr.contains(&secret), "admin output must not print the secret");

    let mode = std::fs::metadata(&token_file).unwrap().permissions().mode();
    assert_eq!(mode & 0o777, 0o600, "token file must be mode 600");

    let (uid, did, epoch) =
        crate::auth::verify_token(secret.as_bytes(), &token).expect("token must verify against the secret");
    assert_eq!(uid, "@observer:test.local");
    assert_eq!(did, "OBS1");
    assert_eq!(epoch, 0);

    let accounts = std::fs::read_to_string(dir.join("accounts.jsonl")).unwrap();
    let last = accounts.lines().last().unwrap();
    let rec: serde_json::Value = serde_json::from_str(last).unwrap();
    assert_eq!(rec["observer"].as_bool(), Some(true), "accounts line must carry observer:true");
    assert!(rec["password_hash"].as_str().is_some_and(|h| !h.is_empty()), "record must carry a password hash");

    // A server started on this data dir replays the record and honours the token.
    let port = free_port();
    let mut child: Child = Command::new(crate::matrix_hs_bin())
        .env("MATRIX_HS_LISTEN", format!("127.0.0.1:{port}"))
        .env("MATRIX_HS_DATA_DIR", &dir)
        .env("MATRIX_HS_TOKEN_SECRET", &secret)
        .env("MATRIX_HS_SERVER_NAME", "test.local")
        .stdout(Stdio::null())
        .stderr(Stdio::piped())
        .spawn()
        .expect("spawn matrix-hs");
    wait_up(&mut child, port);

    let (sync_status, sync_body) =
        request("GET", port, "/_matrix/client/v3/sync", Some(&token));
    assert!(sync_status.contains(" 200"), "observer token must pass /sync on a restarted server; got {sync_status} / {sync_body}");
    assert!(sync_body.contains("next_batch"), "sync body must be a sync response");

    let (send_status, send_body) = request(
        "PUT",
        port,
        "/_matrix/client/v3/rooms/!nope:test.local/send/m.room.message/t1",
        Some(&token),
    );
    assert!(send_status.contains(" 403"), "observer write must be refused; got {send_status}");
    assert!(send_body.contains("M_FORBIDDEN"), "refusal must carry M_FORBIDDEN; got {send_body}");

    unsafe { libc::kill(child.id() as libc::pid_t, libc::SIGTERM) };
    let _ = child.wait();
    let _ = std::fs::remove_dir_all(&dir);
}

// admin_dispatch_usage_exit_code:start
//   purpose: Spawn the matrix-hs bin with the admin subcommand and no further args;
//            the dispatch must surface the admin CLI's usage exit code (2), not 0.
//   input:  none
//   output: exit code 2 for each spawn; stderr carries the admin usage/error line.
//   sideEffects: spawns the matrix-hs bin with ["admin"] and ["admin", "observer"].
// admin_dispatch_usage_exit_code:end
#[test]
fn admin_dispatch_usage_error_exits_2() {
    for args in [&["admin"][..], &["admin", "observer"][..]] {
        let out = Command::new(crate::matrix_hs_bin())
            .args(args)
            .output()
            .expect("spawn matrix-hs with the admin subcommand");
        let stderr = String::from_utf8_lossy(&out.stderr).to_string();
        assert_eq!(
            out.status.code(),
            Some(2),
            "exit code must be 2; args {args:?}; stderr: {stderr}"
        );
        assert!(
            !stderr.is_empty(),
            "args {args:?} must print a usage/error line; stderr is empty"
        );
    }
}
