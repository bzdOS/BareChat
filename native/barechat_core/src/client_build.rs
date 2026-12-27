// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

use super::*;
use crate::session_model::SessionEvent;

/// What a system without root certificates is told (kind `no_root_certificates`).
pub(crate) const NO_ROOT_CERTIFICATES: &str =
    "No root certificates in the system: the server cannot be checked";

/// True for an address on this machine: `localhost` or a loopback literal.
pub(crate) fn is_loopback_url(url: &reqwest::Url) -> bool {
    url.host_str().is_some_and(|h| {
        let h = h.trim_start_matches('[').trim_end_matches(']');
        h.eq_ignore_ascii_case("localhost") || h.parse::<std::net::IpAddr>().is_ok_and(|ip| ip.is_loopback())
    })
}

/// True for an address the app may not move to on its own: plain http to
/// another machine. Only an address the user typed with `http://` is used.
pub(crate) fn is_remote_plain_http(url: &reqwest::Url) -> bool {
    url.scheme() == "http" && !is_loopback_url(url)
}

/// Redirects are followed, except from https to plain http elsewhere.
fn keep_https() -> reqwest::redirect::Policy {
    reqwest::redirect::Policy::custom(|attempt| {
        let leaves_https = attempt.previous().last().is_some_and(|u| u.scheme() == "https")
            && is_remote_plain_http(attempt.url());
        if leaves_https {
            attempt.error("a redirect from https to http was refused")
        } else {
            reqwest::redirect::Policy::default().redirect(attempt)
        }
    })
}

/// purpose: THE ONE place building a reqwest client: a system without root
///   certificates is an error to show, not a panic.
/// input: the address the client will talk to; `builder` makes a fresh one.
/// output: the client; for a plain http:// address without certificates, one
///   that trusts nothing (nothing there to check).
/// sideEffects: none.
pub(crate) fn build_http(
    server: &str,
    builder: impl Fn() -> reqwest::ClientBuilder,
) -> Result<reqwest::Client, String> {
    let chain = |e: reqwest::Error| {
        let mut msg = e.to_string();
        let mut cause = std::error::Error::source(&e);
        while let Some(c) = cause {
            msg.push_str(": ");
            msg.push_str(&c.to_string());
            cause = c.source();
        }
        msg
    };
    builder().build().or_else(|e| {
        let why = chain(e);
        // rustls-platform-verifier's own words.
        if !why.contains("No CA certificates") {
            return Err(why);
        }
        if server.trim_start().starts_with("http://") {
            return builder().tls_certs_only([]).build().map_err(chain);
        }
        tracing::warn!("{NO_ROOT_CERTIFICATES} ({why})");
        Err(NO_ROOT_CERTIFICATES.to_string())
    })
}

/// Build a Client for `hs` — REQ-AUTH-018/REQ-AUTH-011.
///
/// `hs` may be a bare server name ("matrix.org") or a full homeserver URL
/// ("http://localhost:8008"). `server_name_or_homeserver_url` is matrix-sdk's
/// own built-in helper for exactly this input shape (matrix-sdk-0.18.0
/// src/client/builder/mod.rs): for a bare name it performs real `.well-known`
/// discovery (`GET https://<name>/.well-known/matrix/client`, spec
/// "Server Discovery"), falling back to treating the name as a homeserver URL
/// directly if discovery fails but `/_matrix/client/versions` still answers
/// there; for a full URL it skips discovery but still confirms the server
/// answers `/_matrix/client/versions` before returning — so a bogus/
/// unreachable URL fails here with a specific error rather than silently
/// deferring to the login/register call.
///
/// Previously this parsed `hs` as a URL, extracted only the host, and called
/// `.server_name(&host)` immediately followed by `.homeserver_url(url)` for
/// any http(s) input — but `ClientBuilder` documents those two as mutually
/// exclusive ("If you set more than one, then whatever was set last will be
/// used"), so `.homeserver_url()` always won and discovery never ran at all;
/// worse, a bare domain with no scheme (what a real user types, e.g.
/// "matrix.org") failed `Url::parse` outright before any network call was
/// even attempted, returning "homeserver unreachable" for a perfectly valid
/// input.
/// Filename of the marker that records "this store directory was created
/// encrypted". See [store_state] for why a marker file rather than probing
/// the sqlite database itself.
pub(crate) const STORE_MARKER_FILE: &str = "barechat-store.json";

/// Scheme recorded in the marker. Bumping this is how a future change of
/// at-rest scheme announces itself to an older/newer binary instead of
/// silently mis-opening a store.
pub(crate) const STORE_MARKER_SCHEME: &str = "store-cipher-key-v1";

#[derive(serde::Serialize, serde::Deserialize)]
pub(crate) struct StoreMarker {
    pub(crate) scheme: String,
}

pub(crate) fn store_marker_path(db_path: &str) -> std::path::PathBuf {
    Path::new(db_path).join(STORE_MARKER_FILE)
}

/// Decode the base64 store key Dart hands us into raw bytes.
///
/// Deliberately a fixed 32-byte KEY, not a passphrase, and that distinction
/// is the whole reason this function exists rather than passing the string
/// straight through to matrix-sdk's `sqlite_store(path, passphrase)`:
///
///   * `SqliteStoreConfig::passphrase()` wraps the value as
///     `Secret::PassPhrase`, and `StoreCipher::export`/`import` then run
///     PBKDF2-HMAC-SHA256 over it at `KDF_ROUNDS = 200_000`
///     (matrix-sdk-store-encryption-0.18.0/src/lib.rs:40) — on EVERY open,
///     including every cold app start.
///   * `SqliteStoreConfig::key()` wraps it as `Secret::Key` and goes through
///     `StoreCipher::import_with_key`, which does no key derivation at all.
///
/// Key stretching exists to compensate for the low entropy of a
/// human-chosen passphrase. Our key is 32 bytes straight from the platform
/// CSPRNG (see StoreKeyService on the Dart side) — 256 bits, nothing to
/// stretch — so paying 200k PBKDF2 rounds per launch would buy exactly no
/// security. Hence `key()`, and hence this decodes to `[u8; 32]` and refuses
/// anything else rather than quietly padding or truncating.
pub(crate) fn decode_store_key(b64: &str) -> Option<[u8; 32]> {
    if b64.is_empty() {
        return None;
    }
    let bytes = BASE64_STANDARD.decode(b64).ok()?;
    <[u8; 32]>::try_from(bytes.as_slice()).ok()
}

/// The store key as a caller passes it. Empty: the platform has no secure
/// storage, so there is none. Any other text that is not a key is an error,
/// never "none": that would write the session in the open.
pub(crate) fn passed_store_key(text: &str) -> Result<Option<[u8; 32]>, &'static str> {
    match text {
        "" => Ok(None),
        text => decode_store_key(text).map(Some).ok_or("the storage key is not 32 bytes of base64"),
    }
}

/// What we know about the store directory at `db_path`, without opening it.
///
/// Deliberately decided by a marker file we write ourselves rather than by
/// inspecting the sqlite database for matrix-sdk's own `cipher` row: the
/// `rusqlite` dependency that would allow reading it is only a DIRECT
/// dependency on Windows (see Cargo.toml's Windows SQLite linkage note), so
/// reaching for it here would either need a new cross-platform dependency or
/// a cfg-split detection path. The marker also survives being the only thing
/// we must keep consistent, whereas probing four separate database files
/// (state/crypto/event-cache/media, each with its own `kv` table) would not
/// be atomic.
///
/// Returns `(exists, encrypted)` where `exists` means "there is already a
/// store here", so `(true, false)` is precisely the case that must NOT be
/// opened with a key: matrix-sdk's `get_or_create_store_cipher` would find
/// no `cipher` row, cheerfully CREATE one, and from then on hash keys and
/// encrypt values that the existing rows were written without — orphaning
/// every row already there instead of failing loudly.
pub(crate) fn store_state(db_path: &str) -> (bool, bool) {
    let dir = Path::new(db_path);
    let marker = store_marker_path(db_path);
    // A marker that is there and cannot be read is still a marker: a store
    // taken for an unencrypted one opens without its key and looks signed out.
    let encrypted = match std::fs::read_to_string(&marker) {
        Ok(text) => serde_json::from_str::<StoreMarker>(&text)
            .map_or(true, |m| m.scheme == STORE_MARKER_SCHEME),
        Err(e) => e.kind() != std::io::ErrorKind::NotFound,
    };
    // matrix-sdk names its state database with this exact constant, so an
    // existing one is the authoritative "a store lives here" signal —
    // session.json alone is not (an import writes it before any store
    // exists).
    let has_db = dir.join(matrix_sdk::STATE_STORE_DATABASE_NAME).exists();
    (has_db || encrypted, encrypted)
}

/// What discovery answers instead of using a plain http address by itself.
pub(crate) fn plain_http_refusal(url: &str) -> String {
    format!("The server is offered over plain http only: {url}. Type the address with http:// to use it without encryption")
}

/// purpose: The store directory is open to its owner only.
pub(crate) fn make_private_dir(path: &str) {
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let _ = std::fs::set_permissions(path, std::fs::Permissions::from_mode(0o700));
    }
    #[cfg(not(unix))]
    let _ = path;
}

/// Record that the store at `db_path` is encrypted, so a later open knows to
/// supply the key. Written only after the directory exists, and only when it is
/// not there yet: another handle may be asking about the same store.
pub(crate) fn write_store_marker(db_path: &str) {
    let _ = std::fs::create_dir_all(db_path);
    make_private_dir(db_path);
    let marker = store_marker_path(db_path);
    let Ok(json) = serde_json::to_string(&StoreMarker { scheme: STORE_MARKER_SCHEME.to_owned() }) else { return };
    if std::fs::read_to_string(&marker).is_ok_and(|text| text == json) {
        return;
    }
    if let Err(e) = write_file_replacing(&marker, json.as_bytes()) {
        tracing::warn!("store marker not written path={} error={e}", marker.display());
    }
}

/// Attach the sqlite store at `path` to `builder`, encrypted under `key` when
/// one is supplied.
///
/// The one place that decides encrypted-vs-not, so the login/register path
/// (make_client) and the restore path (barechat_init) cannot drift apart —
/// which would be a particularly nasty bug, since a store created encrypted
/// and later opened without the key (or vice versa) fails at the matrix-sdk
/// layer with an opaque store error.
pub(crate) fn attach_store(
    builder: matrix_sdk::ClientBuilder,
    path: &str,
    key: Option<&[u8; 32]>,
) -> matrix_sdk::ClientBuilder {
    match key {
        Some(key) => {
            // Marker first: if the process dies between creating the database
            // and writing the marker, the next open would see an existing
            // store with no marker and refuse it as legacy-unencrypted, even
            // though it is encrypted. Writing the marker first turns that
            // same crash window into the harmless opposite — a marker for a
            // store that does not exist yet, which store_state reports as
            // `(true, true)` and which opening with the key then simply
            // creates.
            write_store_marker(path);
            let config = matrix_sdk::SqliteStoreConfig::new(path).key(Some(key));
            builder.sqlite_store_with_config_and_cache_path(config, None::<&Path>)
        }
        None => builder.sqlite_store(Path::new(path), None),
    }
}

/// How long a response may stall (no byte read) before the request fails.
/// Longer than the 30 s sync long poll with margin (10 s). A link that goes dead
/// under an in-flight request (packets vanish, the connection stays open)
/// would otherwise hold the send-queue worker inside that request for
/// minutes, and a queue wake cannot reach a worker that is awaiting a request.
pub const HTTP_READ_TIMEOUT: Duration = Duration::from_secs(40);

/// How long establishing a TCP connection may take before the request fails.
/// On a dead link (packets dropped, not refused) the SYN is retried by the
/// kernel with doubling pauses (1, 2, 4 ... 64 s); a connect started while the
/// link was down would then complete only at the next retry after the link is
/// back, up to about a minute late, and a queue wake cannot reach a worker that
/// is awaiting a connect. A short limit makes it fail and retry on a fresh SYN.
pub const HTTP_CONNECT_TIMEOUT: Duration = Duration::from_secs(10);

/// The HTTP client of [app_client_builder], also what a changed network is
/// answered with (`Client::reconnect`). `server`: see [build_http].
#[allow(clippy::disallowed_methods)]
pub(crate) fn app_http_client(server: &str) -> Result<reqwest::Client, String> {
    build_http(server, || {
        reqwest::Client::builder()
            .user_agent(USER_AGENT)
            .redirect(keep_https())
            .min_tls_version(reqwest::tls::Version::TLS_1_2)
            .http2_keep_alive_interval(Duration::from_secs(10))
            .http2_keep_alive_timeout(Duration::from_secs(5))
            .http2_keep_alive_while_idle(true)
            .read_timeout(HTTP_READ_TIMEOUT)
            .connect_timeout(HTTP_CONNECT_TIMEOUT)
    })
}

// START_APP_CLIENT_BUILDER_FN
/// purpose: (contract) THE ONE place that creates a `ClientBuilder` in the
///   core (clippy.toml forbids `Client::builder` and `ClientBuilder::new`
///   everywhere else): user agent (FC #912), the HTTP read and connect timeouts, the
///   encryption settings and the refresh-token handling (REQ-AUTH-013), so
///   login, register, restore and probes cannot drift apart.
/// input: the server text or address. output: the builder; the caller adds
///   homeserver and store; an error when no client can be built.
/// sideEffects: none.
// END_APP_CLIENT_BUILDER_FN
#[allow(clippy::disallowed_methods)]
pub(crate) fn app_client_builder(server: &str) -> Result<matrix_sdk::ClientBuilder, String> {
    Ok(Client::builder()
        .http_client(app_http_client(server)?)
        // The address a person signed in to stays: the login answer may name
        // another one, plain http included. Delegation is discovery's, before
        // the sign-in.
        .respect_login_well_known(false)
        .with_encryption_settings(encryption_settings())
        .handle_refresh_tokens())
}

/// A client for callers that own no BareChatClient handle (tests, the console
/// tool, throwaway probes): it gets its own empty per-account state. Anything
/// attached to a handle goes through [`make_client_for`] with the handle's state.
pub async fn make_client(
    hs: &str,
    db_path: Option<&str>,
    store_key: Option<&[u8; 32]>,
) -> Result<Client, String> {
    make_client_for(AccountState::shared(), hs, db_path, store_key).await
}

// START_MAKE_CLIENT_FOR
/// purpose: Build a Client whose per-account handlers (member events that
///   mark recipients stale, REQ-E2EE-029) write into [state], the state of the
///   handle the client will be attached to.
/// input: the handle's AccountState, homeserver, optional store path and key.
/// output: the built Client, or an error string.
/// sideEffects: opens the store, registers event handlers holding a clone of [state].
// END_MAKE_CLIENT_FOR
pub async fn make_client_for(
    state: Arc<AccountState>,
    hs: &str,
    db_path: Option<&str>,
    store_key: Option<&[u8; 32]>,
) -> Result<Client, String> {
    let mut builder = app_client_builder(hs)?;
    if hs.starts_with("http://") || hs.starts_with("https://") {
        // Full URL: skip .well-known discovery (matrix-sdk still probes it
        // even for plain http:// URLs per lib.rs:1133-1136, which fails on
        // HTTP-only self-hosted servers). Use homeserver_url directly.
        builder = builder.homeserver_url(hs);
    } else {
        // Bare server name: keep discovery.
        builder = builder.server_name(&ServerName::parse(hs).map_err(|e| e.to_string())?);
    }
    if let Some(path) = db_path {
        if !path.is_empty() {
            // Attach the SAME sqlite store barechat_init uses, so a
            // successful login/register here persists to disk instead of
            // living only in this in-memory Client — and under the same
            // at-rest key, or the store this login writes could not be
            // reopened on the next launch.
            builder = attach_store(builder, path, store_key);
        }
    }
    let client = builder.build().await.map_err(|e| describe_build_error(&e))?;
    // Discovery may not turn an address typed without a scheme into plain http.
    if !hs.starts_with("http://") && is_remote_plain_http(&client.homeserver()) {
        return Err(plain_http_refusal(client.homeserver().as_str()));
    }
    // REQ-CHAT-064/065: enable matrix-sdk's own persisted SendQueue for
    // every client this app ever builds (fresh login/register — barechat_init's
    // restore path does the same for a restored session; see there). Off by
    // default in matrix-sdk 0.18 (`SendQueueData::new(false)` unless a
    // caller opts in) — nothing in this codebase ever called
    // `Client::send_queue()` before this fix, so every outgoing message went
    // through a direct, one-shot `Room::send_raw()`/`Room::send()` call with
    // no persistence and no retry of its own. See barechat_send_message's
    // own doc comment for the other half of this fix (routing sends through
    // the now-enabled queue instead of around it).
    // The one enable (gated); a client just built has no room with unsent requests to wake.
    crate::e2ee_guard::enable_send_queue(&state, &client, false).await;
    register_probe_invalidation_handler(&client, state.clone());
    register_media_redaction_handler(&client, db_path.filter(|p| !p.is_empty()), store_key.copied(), state);
    // REQ-E2EE-007: turn on matrix-sdk's EventCache once per client, so
    // barechat_get_messages/barechat_clear_message_cache have a real,
    // observable local cache to populate/purge (see their own doc
    // comments) — matrix-sdk's own EventCache does nothing at all until
    // this is called (its own doc comment: "hasn't subscribed to sync
    // responses yet, call EventCache::subscribe()"). Synchronous, cheap,
    // and idempotent per its own doc comment ("re-running this has no
    // effect if we already subscribed before"), so calling it here
    // unconditionally is safe even though make_client is shared by both
    // login and register.
    // The subscribe itself is NOT done here: it starts the SDK's
    // redecryptor, which needs an OlmMachine (created by login/register/
    // restore_session) at that moment and shuts down for good without one.
    // Callers subscribe once a session exists: barechat_init after
    // restore_session, barechat_auth_poll after a fresh login/register.
    Ok(client)
}

/// Bound how long an auth attempt (login, register, and their SSO/token
/// variants) is allowed to run — REQ-AUTH-023. Without this, a network that
/// accepts the TCP connection but never sends a response (as opposed to an
/// outright refused/unreachable one, already handled distinctly by
/// `describe_build_error`/REQ-AUTH-008) left the spawned auth task awaiting
/// forever: nothing would ever populate `AuthState`, so `barechat_auth_poll`
/// kept reporting "still pending" and the UI's loading spinner
/// (login.dart's `_loading`) never cleared — exactly the "hangs indefinitely
/// without feedback" case the requirement calls out. 45s is generous enough
/// for a slow network (well past a real login/registration round trip, which
/// includes homeserver discovery, UIA probing, and — for registration — an
/// extra round trip to auto-complete `m.login.dummy`) while still bounded;
/// longer than `barechat_discover_homeserver`'s own 20s bound (REQ-AUTH-011)
/// since this covers a full multi-request exchange, not just a single
/// reachability probe.
pub(crate) const AUTH_TIMEOUT: Duration = Duration::from_secs(45);

pub(crate) async fn with_auth_timeout<F, T>(fut: F) -> Result<T, String>
where
    F: Future<Output = Result<T, String>>,
{
    with_auth_timeout_for(AUTH_TIMEOUT, fut).await
}

async fn with_auth_timeout_for<F, T>(limit: Duration, fut: F) -> Result<T, String>
where
    F: Future<Output = Result<T, String>>,
{
    match tokio::time::timeout(limit, fut).await {
        Ok(result) => result,
        Err(_) => Err("Timed out contacting the homeserver — check your connection and try again".to_string()),
    }
}

/// How long the client setup (`make_client_for`: homeserver discovery, store
/// open) of a login may take before the request is even sent. Separate from
/// [AUTH_TIMEOUT] so a slow setup is not cut by the request bound.
pub(crate) const AUTH_BUILD_TIMEOUT: Duration = Duration::from_secs(90);

/// Two-phase auth bound: `build` gets `build_limit`; only then `request(client)`
/// starts and gets `request_limit`. REQ-AUTH-023's bound (no auth attempt hangs
/// forever) still holds: each phase is bounded, the request phase by
/// [AUTH_TIMEOUT] and the setup by [AUTH_BUILD_TIMEOUT].
pub(crate) async fn with_phased_auth_timeout<C, T, BF, RF>(
    build: BF,
    build_limit: Duration,
    request: impl FnOnce(C) -> RF,
    request_limit: Duration,
) -> Result<T, String>
where
    BF: Future<Output = Result<C, String>>,
    RF: Future<Output = Result<T, String>>,
{
    let built = match tokio::time::timeout(build_limit, build).await {
        Ok(r) => r?,
        Err(_) => {
            return Err(format!(
                "Login timed out: client setup took too long ({}s)",
                build_limit.as_secs()
            ))
        }
    };
    with_auth_timeout_for(request_limit, request(built)).await
}

/// Homeserver address used by the homeserver-dependent tests below.
///
/// Historically each such test module pinned its own
/// `const HS: &str = "http://127.0.0.1:8449"`, which made a live run against
/// a different server require editing the source: point the constant at the
/// stand, run, edit it back. That is a trap in both directions -- the edit is
/// easy to forget when committing, and a run that hits the wrong port looks
/// like a product failure rather than a configuration mistake.
///
/// `BARECHAT_TEST_HS` (mirroring `BARECHAT_HS`, which `bc_console` already
/// reads) selects the server at run time instead, leaving the default exactly
/// where it was:
///
/// ```sh
/// BARECHAT_TEST_HS=http://HOST:PORT cargo test --lib \
///     e2ee_no_olm_withheld -- --ignored --test-threads=1
/// ```
///
/// An empty value is treated as unset rather than as a base URL, since
/// `make_client` would otherwise fail with a far less obvious message.
#[cfg(test)]
pub(crate) fn test_homeserver() -> String {
    match std::env::var("BARECHAT_TEST_HS") {
        Ok(v) if !v.trim().is_empty() => v.trim().to_owned(),
        _ => "http://127.0.0.1:8449".to_owned(),
    }
}

#[cfg(test)]
mod make_client_tests {
    // REQ-MISC-011/FC #912: regression test for the exact gap the audit
    // found — `make_client` (used by `barechat_login`/`barechat_register`,
    // i.e. every fresh real session) previously never called
    // `.user_agent(...)` at all, so real login/registration traffic carried
    // matrix-rust-sdk's own default header instead of identifying BareChat.
    // This drives `make_client` against a tiny hand-rolled TCP server
    // standing in for a homeserver and asserts the actual bytes received on
    // the wire carry the `USER_AGENT` header, rather than asserting
    // anything indirect.
    //
    // IMPORTANT for anyone re-running this: `cargo test`/`cargo build` in
    // this shell must have `http_proxy`/`https_proxy` unset first. A global
    // proxy configured in this environment (same root cause as the
    // documented `flutter_tester` VM-service loopback quirk) makes
    // reqwest route the request THROUGH that external proxy instead of
    // straight to 127.0.0.1 — which can't reach back into this same
    // process's own listening socket — surfacing as a confusing
    // `client error (SendRequest): connection closed before message
    // completed` on the `.well-known/matrix/client` request, not an
    // obvious "proxy" error. Diagnosed by first proving the mock server
    // itself works (a plain manual `TcpStream` client against it, no
    // matrix-sdk/reqwest involved, succeeded instantly) — which narrowed
    // it to something reqwest-specific — then finding `http_proxy`/
    // `https_proxy` set in the environment.
    //
    // The mock server loops accepting connections/requests, on a real
    // HTTP/1.1 keep-alive connection, rather than assuming a fixed request
    // count or closing after one exchange (both assumptions this test hit
    // for real while under development: `ClientBuilder::build()` actually
    // probes `/.well-known/matrix/client` even for a plain `http://` URL,
    // contrary to `make_client`'s own doc comment, and then reuses the
    // same connection for `/_matrix/client/versions` right after). Bounded
    // by an explicit `tokio::time::timeout` so a wrong assumption about
    // the real request flow is a clean, fast test failure, never a hang.
    use super::{make_client, USER_AGENT};
    use std::sync::{Arc, Mutex};
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::TcpListener;

    /// Accepts connections in a loop until the listener itself is dropped
    /// (which happens when this task is aborted), answering each request
    /// according to its path: a minimal valid discovery document for
    /// `/.well-known/matrix/client` (pointing back at itself) and a
    /// minimal valid versions document for everything else (in practice
    /// just `/_matrix/client/versions`) — and appends every request's raw
    /// header text (lowercased, for a case-insensitive check — HTTP header
    /// names/values aren't guaranteed a specific case) to `captured`.
    async fn serve_forever(listener: TcpListener, captured: Arc<Mutex<Vec<String>>>) {
        let self_url = format!("http://{}", listener.local_addr().expect("local_addr"));
        loop {
            let (socket, _) = match listener.accept().await {
                Ok(x) => x,
                Err(_) => return,
            };
            let captured = captured.clone();
            let self_url = self_url.clone();
            tokio::spawn(handle_connection(socket, captured, self_url));
        }
    }

    /// Serves every request on a single accepted connection with HTTP/1.1
    /// keep-alive, in a loop, until the client itself closes it — a real
    /// homeserver client may send more than one request over the same
    /// connection (well-known discovery immediately followed by the
    /// versions check), so this doesn't assume otherwise.
    async fn handle_connection(
        mut socket: tokio::net::TcpStream,
        captured: Arc<Mutex<Vec<String>>>,
        self_url: String,
    ) {
        let mut buf = vec![0u8; 8192];
        let mut pending = String::new();
        loop {
            // Read (accumulating across reads) until a full request's
            // headers have arrived, reusing any leftover bytes already
            // buffered from a previous iteration first.
            let header_end = loop {
                if let Some(idx) = pending.find("\r\n\r\n") {
                    break idx + 4;
                }
                match socket.read(&mut buf).await {
                    Ok(0) => return, // client closed the connection — done
                    Ok(n) => pending.push_str(&String::from_utf8_lossy(&buf[..n])),
                    Err(_) => return,
                }
            };
            let request = pending[..header_end].to_string();
            pending.drain(..header_end); // keep any bytes of a pipelined next request
            let path = request
                .lines()
                .next()
                .and_then(|line| line.split_whitespace().nth(1))
                .unwrap_or("")
                .to_string();
            captured.lock().unwrap().push(request.to_lowercase());
            let body = if path == "/.well-known/matrix/client" {
                format!("{{\"m.homeserver\":{{\"base_url\":\"{self_url}\"}}}}")
            } else {
                "{\"versions\":[\"v1.1\"],\"unstable_features\":{}}".to_string()
            };
            let response = format!(
                "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: keep-alive\r\n\r\n",
                body.len()
            );
            if socket.write_all(response.as_bytes()).await.is_err() { return; }
            if socket.write_all(body.as_bytes()).await.is_err() { return; }
            if socket.flush().await.is_err() { return; }
        }
    }

    // covers: REQ-MISC-011
    #[tokio::test]
    async fn login_client_sends_the_barechat_user_agent() {
        let listener = TcpListener::bind("127.0.0.1:0").await.expect("bind mock homeserver");
        let addr = listener.local_addr().expect("local_addr");
        let captured: Arc<Mutex<Vec<String>>> = Arc::new(Mutex::new(Vec::new()));
        let server = tokio::spawn(serve_forever(listener, captured.clone()));

        let hs_url = format!("http://{addr}");
        // make_client with a full URL builds without any network traffic
        // (no well-known probe), so make the client issue its first real
        // request; that request is what must carry the user agent.
        let build_result = tokio::time::timeout(std::time::Duration::from_secs(20), async {
            let client = make_client(&hs_url, None, None).await?;
            client.supported_versions().await.map_err(|e| e.to_string())?;
            Ok::<matrix_sdk::Client, String>(client)
        })
        .await;
        server.abort();

        let client = build_result.expect(
            "make_client did not finish within 20s against the mock homeserver \
             — it likely expects more/different HTTP traffic than this mock provides",
        );
        assert!(
            client.is_ok(),
            "make_client should succeed against the mock homeserver: {:?}",
            client.err()
        );
        let requests = captured.lock().unwrap();
        assert!(!requests.is_empty(), "the mock homeserver never received any request at all");
        assert!(
            requests.iter().any(|r| r.contains(&format!("user-agent: {}", USER_AGENT.to_lowercase()))),
            "expected at least one of the real login client's requests to carry the \
             BareChat user agent; got these request(s) instead:\n{requests:?}"
        );
    }
}

/// Turn a `ClientBuildError` into a message that tells a TLS/certificate
/// problem apart from a generic connectivity failure — REQ-AUTH-008.
/// Without this, a self-signed/expired/invalid certificate and an
/// unreachable server were indistinguishable: both just produced whatever
/// opaque string `ClientBuildError`'s `Display` gave (or, before this fix,
/// weren't even reachable — see `make_client`'s doc comment). This crate's
/// reqwest backend uses rustls, not native-tls/OpenSSL (see
/// native/barechat_core/Cargo.toml's comment on the workspace's matrix-sdk
/// dependency and matrix-sdk-0.18.0's own `Cargo.toml`, which pulls reqwest
/// with `default-features = false, features = ["rustls"]`), so certificate
/// failures surface via rustls's own error text ("invalid peer certificate:
/// UnknownIssuer", "NotValidForName", "Expired", etc.) somewhere in the
/// `std::error::Error::source()` chain — walked here however deeply the SDK
/// wraps it (ClientBuildError -> HttpError -> reqwest::Error -> rustls
/// error), because the outermost `Display` alone (checked first, in
/// isolation, against a self-signed local test server while building this)
/// only ever said "error sending request", never mentioning "certificate" at
/// all.
pub(crate) fn describe_build_error(e: &matrix_sdk::ClientBuildError) -> String {
    let mut msg = e.to_string();
    let mut cause: Option<&(dyn std::error::Error + 'static)> = std::error::Error::source(e);
    while let Some(c) = cause {
        msg.push_str(": ");
        msg.push_str(&c.to_string());
        cause = c.source();
    }
    if is_certificate_error(&msg) {
        format!("TLS certificate problem: {msg}")
    } else {
        msg
    }
}

pub(crate) fn is_certificate_error(msg: &str) -> bool {
    let m = msg.to_lowercase();
    m.contains("certificate") || m.contains("self signed") || m.contains("self-signed")
        || m.contains("unknownissuer") || m.contains("notvalidforname")
        || m.contains("invalidcertificate") || m.contains("certificateexpired")
        || m.contains("certificaterevoked") || m.contains("expired certificate")
        || m.contains("unable to get local issuer certificate")
}

/// Where the logged-in session is saved alongside the sqlite store.
/// matrix-sdk's sqlite_store persists room and crypto state but NOT the
/// session tokens themselves — SessionMeta/tokens aren't part of its
/// key-value store — so the application has to save and restore them itself
/// via Client::session()/Client::restore_session(). The homeserver is saved
/// too: rebuilding the Client with it (via homeserver_url) skips homeserver
/// discovery, which barechat_init's placeholder "localhost" server_name
/// can't do (there's no real server there — see below).
#[derive(serde::Serialize, serde::Deserialize)]
pub struct SavedSession {
    pub homeserver: String,
    pub session: MatrixSession,
}

pub(crate) fn session_file(db_path: &str) -> std::path::PathBuf {
    Path::new(db_path).join("session.json")
}

/// Format tag of an encrypted `session.json`. Distinct from
/// [SESSION_EXPORT_FORMAT] on purpose: that one is a user-facing export
/// wrapped under a typed passphrase at 600k PBKDF2 rounds, this one is
/// at-rest storage under the store's own full-entropy key with no KDF at
/// all. Sharing a tag would let one be fed to the other's reader, which
/// would fail confusingly instead of immediately.
pub(crate) const SESSION_AT_REST_FORMAT: &str = "barechat-session-at-rest-v1";

#[derive(serde::Serialize, serde::Deserialize)]
pub(crate) struct SessionAtRestFile {
    pub(crate) format: String,
    pub(crate) nonce: String,
    pub(crate) ciphertext: String,
}

/// Encrypt a [SavedSession] for storage under the store key.
///
/// No key derivation: `key` is 32 bytes of CSPRNG output (see
/// [decode_store_key]), so there is nothing to stretch. A fresh random nonce
/// per write is what keeps that safe — never reuse one with the same key.
pub(crate) fn encrypt_session_at_rest(saved: &SavedSession, key: &[u8; 32]) -> Result<String, String> {
    use chacha20poly1305::{
        aead::{Aead, AeadCore, KeyInit, OsRng},
        ChaCha20Poly1305, Key,
    };
    let plaintext = serde_json::to_vec(saved).map_err(|e| e.to_string())?;
    let cipher = ChaCha20Poly1305::new(Key::from_slice(key));
    let nonce = ChaCha20Poly1305::generate_nonce(&mut OsRng);
    let ciphertext = cipher
        .encrypt(&nonce, plaintext.as_ref())
        .map_err(|_| "Encryption failed".to_string())?;
    serde_json::to_string(&SessionAtRestFile {
        format: SESSION_AT_REST_FORMAT.to_owned(),
        nonce: BASE64_STANDARD.encode(nonce),
        ciphertext: BASE64_STANDARD.encode(ciphertext),
    })
    .map_err(|e| e.to_string())
}

/// Reverse of [encrypt_session_at_rest]. Fails closed on a wrong key — AEAD
/// authentication means a mismatched key is rejected outright rather than
/// yielding garbage that would then be "restored" as a broken session.
pub(crate) fn decrypt_session_at_rest(text: &str, key: &[u8; 32]) -> Option<SavedSession> {
    use chacha20poly1305::{
        aead::{Aead, KeyInit},
        ChaCha20Poly1305, Key, Nonce,
    };
    let file: SessionAtRestFile = serde_json::from_str(text).ok()?;
    if file.format != SESSION_AT_REST_FORMAT {
        return None;
    }
    let nonce_bytes = BASE64_STANDARD.decode(&file.nonce).ok()?;
    if nonce_bytes.len() != 12 {
        return None;
    }
    let ciphertext = BASE64_STANDARD.decode(&file.ciphertext).ok()?;
    let cipher = ChaCha20Poly1305::new(Key::from_slice(key));
    let plaintext = cipher.decrypt(Nonce::from_slice(&nonce_bytes), ciphertext.as_ref()).ok()?;
    serde_json::from_slice(&plaintext).ok()
}

/// Persist the session next to the store, encrypted whenever a store key is
/// in play.
///
/// This file matters as much as the sqlite store does — it holds the access
/// and refresh tokens, i.e. everything needed to act as this device — so
/// leaving it in plaintext beside an encrypted store would have made the
/// encryption largely decorative.
pub fn save_session(
    db_path: &str,
    homeserver: &str,
    session: &MatrixSession,
    key: Option<&[u8; 32]>,
) {
    let path = session_file(db_path);
    if let Err(e) = try_save_session(&path, homeserver, session, key) {
        // A refreshed token that is not on disk is a sign-in form after the
        // next relaunch, so a failed save is never silent.
        tracing::warn!("restore: session.json save failed path={} error={e}", path.display());
    }
}

/// The write behind [save_session], with the failure returned. The file is
/// replaced whole (temp file, then rename), so a process that dies mid-write,
/// or a write that fails, leaves the previous complete `session.json` in
/// place instead of an empty or half-written one that restores nothing.
pub(crate) fn try_save_session(
    path: &Path,
    homeserver: &str,
    session: &MatrixSession,
    key: Option<&[u8; 32]>,
) -> Result<(), String> {
    let saved = SavedSession { homeserver: homeserver.to_owned(), session: session.clone() };
    let serialized = match key {
        Some(key) => encrypt_session_at_rest(&saved, key)?,
        None => serde_json::to_string(&saved).map_err(|e| e.to_string())?,
    };
    write_file_replacing(path, serialized.as_bytes()).map_err(|e| e.to_string())
}

/// Write `bytes` to a sibling temp file, flush it to disk, then rename it over
/// `path`. The rename is retried a few times: on Windows a reader holding the
/// target open (a scanner, a backup tool) makes it fail for a moment. One write
/// at a time: two handles of one store share the name of the temp file.
pub(crate) fn write_file_replacing(path: &Path, bytes: &[u8]) -> std::io::Result<()> {
    use std::io::Write;
    static ONE: std::sync::Mutex<()> = std::sync::Mutex::new(());
    let _one = ONE.lock().unwrap_or_else(|p| p.into_inner());
    let mut tmp_name = path.file_name().map(|n| n.to_os_string()).unwrap_or_default();
    tmp_name.push(".tmp");
    let tmp = path.with_file_name(tmp_name);
    let result = (|| {
        let mut options = std::fs::OpenOptions::new();
        options.write(true).create(true).truncate(true);
        #[cfg(unix)]
        std::os::unix::fs::OpenOptionsExt::mode(&mut options, 0o600);
        let mut f = options.open(&tmp)?;
        // A leftover temp file keeps the mode it had.
        #[cfg(unix)]
        f.set_permissions(std::os::unix::fs::PermissionsExt::from_mode(0o600))?;
        f.write_all(bytes)?;
        f.sync_all()?;
        drop(f);
        let mut last = Ok(());
        for attempt in 0..4 {
            if attempt > 0 {
                std::thread::sleep(std::time::Duration::from_millis(50));
            }
            last = std::fs::rename(&tmp, path);
            if last.is_ok() {
                break;
            }
        }
        last
    })();
    if result.is_err() {
        let _ = std::fs::remove_file(&tmp);
    }
    result
}

/// Read the session back. Accepts both shapes regardless of whether a key was
/// given, which is what lets a store written by an older build keep working:
/// a plaintext `session.json` is still readable, and the next save_session
/// re-writes it encrypted. The reverse (an encrypted file, no key) returns
/// None rather than pretending there is no session, so the caller surfaces a
/// re-login instead of silently discarding a valid one.
pub fn load_session(db_path: &str, key: Option<&[u8; 32]>) -> Option<SavedSession> {
    load_session_diag(db_path, key).ok()
}

/// Same as [load_session] but the failure carries the exact log line naming
/// the reason. Only the reason and the file path are ever in the line: never
/// a token, key or user id.
pub fn load_session_diag(db_path: &str, key: Option<&[u8; 32]>) -> Result<SavedSession, String> {
    let file = session_file(db_path);
    let path = file.display();
    let data = match std::fs::read_to_string(&file) {
        Ok(d) => d,
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => {
            return Err(format!("restore: session.json absent path={path}"));
        }
        Err(e) => {
            return Err(format!("restore: session.json unreadable path={path} error={e}"));
        }
    };
    if let Some(key) = key {
        if let Some(saved) = decrypt_session_at_rest(&data, key) {
            return Ok(saved);
        }
    }
    match serde_json::from_str::<SavedSession>(&data) {
        Ok(saved) => Ok(saved),
        Err(e) => {
            // An encrypted file that we hold no key for is a key problem, not
            // a corrupt file.
            let encrypted = serde_json::from_str::<SessionAtRestFile>(&data)
                .is_ok_and(|f| f.format == SESSION_AT_REST_FORMAT);
            if encrypted && key.is_none() {
                Err(format!("restore: store key absent (session.json is encrypted) path={path}"))
            } else if encrypted {
                Err(format!("restore: session.json unparseable (store key does not open it) path={path}"))
            } else {
                Err(format!("restore: session.json unparseable path={path} error={}", e.classify_name()))
            }
        }
    }
}

/// serde_json error category without its message (the message can quote file
/// content, which holds tokens).
pub(crate) trait ClassifyName {
    fn classify_name(&self) -> &'static str;
}
impl ClassifyName for serde_json::Error {
    fn classify_name(&self) -> &'static str {
        match self.classify() {
            serde_json::error::Category::Io => "io",
            serde_json::error::Category::Syntax => "syntax",
            serde_json::error::Category::Data => "data",
            serde_json::error::Category::Eof => "eof",
        }
    }
}

/// Log line for a failed `ClientBuilder::build()` during restore.
pub(crate) fn restore_build_failure_line(path: &str, e: &matrix_sdk::ClientBuildError) -> String {
    match e {
        matrix_sdk::ClientBuildError::SqliteStore(inner) => {
            format!("restore: store open failed path={path} error={inner}")
        }
        other => format!("restore: client build failed path={path} error={other}"),
    }
}

/// Log line for a SessionChange seen after restore; Some only when the server
/// refused the restored token for good.
pub(crate) fn restore_token_refused_line(change: &SessionChange) -> Option<&'static str> {
    if session_change_ends_session(change) {
        Some("restore: server refused the token")
    } else {
        None
    }
}

/// REQ-AUTH-013, second half of the safe fix (see barechat_login's doc
/// comment for the first half, `.request_refresh_token()`): matrix-sdk's
/// `ClientBuilder::handle_refresh_tokens()` (enabled by every builder in this
/// file — see make_client/barechat_init) makes the `Client` transparently
/// call `client.refresh_access_token()` and retry whenever a request comes
/// back `M_UNKNOWN_TOKEN`, but that refresh only ever updates the in-memory
/// `Client` — nothing re-persists the rotated tokens to `session.json`
/// on its own. Without this listener, a token rotated mid-session would work
/// fine until the next app restart, at which point `barechat_init` would
/// restore the ORIGINAL (now-invalid, already-rotated-away) refresh token
/// from disk and force a needless re-login — silently regressing
/// REQ-AUTH-024's restart-persistence guarantee the moment refresh tokens
/// were introduced at all.
///
/// `Client::subscribe_to_session_changes()` (matrix-sdk-0.18.0
/// src/client/mod.rs:3195) is the documented way to learn a rotation
/// happened: it broadcasts `SessionChange::TokensRefreshed` right after
/// `refresh_access_token()` updates the session tokens (matrix-sdk-0.18.0
/// src/authentication/matrix/mod.rs:553-558), whether that refresh was
/// triggered automatically (via `handle_refresh_tokens()`, on the next
/// request that hits an expired token — this app's own background sync loop
/// calls `client.sync_once()` every 5-60s, so in practice a rotation is
/// never far away) or manually (`barechat_refresh_access_token`). On that
/// event, this re-reads the CURRENT tokens via
/// `client.matrix_auth().session()` (a live read of the client's session
/// state, not a stale snapshot — see that method's doc comment) and calls
/// the same `save_session` login/register/refresh already use.
///
/// Safe to call any time `bc.client` changes (fresh login/register/restore):
/// always aborts whatever listener was previously watching the OLD `Client`
/// first, so there is never more than one live listener per handle (no
/// double-spawn on re-login) and a stale listener never keeps an
/// unreachable `Client` alive. No-op if there is no on-disk session to
/// persist to (`bc.db_path` is `None`), matching every other save_session
/// call site in this file.
///
/// Lifecycle/panic-safety: the returned `JoinHandle` is stored on
/// `bc.session_listener_task` and aborted by `barechat_destroy` alongside
/// `sync_task`/`auth_task`/`jobs` — deliberately a plain `.abort()`, with no
/// explicit join, exactly mirroring how those existing background tasks are
/// torn down. That is enough here (unlike the special-cased `bc.client`
/// field itself, which barechat_destroy explicitly drops via
/// `rt.block_on(async move { drop(client) })` before the struct's fields
/// auto-drop): this task owns its OWN `Client` clone entirely separately
/// from `bc.client`, so its eventual drop is just one of several Arc
/// refcount decrements, not "the" final teardown. `Runtime::drop` (which
/// fires when `bc.rt` itself is dropped, further down the same struct)
/// blocks until every task it ever spawned — aborted or not — has actually
/// finished being dropped, and that drop necessarily runs on a live worker
/// thread (i.e. with an active tokio context) while the runtime is still
/// shutting down, never after. So this can never reintroduce the "no
/// reactor running" panic this codebase's own barechat_destroy comment
/// documents for `bc.client` — that risk is specific to `bc.client` being a
/// plain struct field whose drop order relative to `bc.rt` is NOT otherwise
/// guaranteed, not to task-owned clones like this one.
/// A server-side session end is "hard" (the session is gone for good) unless
/// the server flagged it as a soft logout (re-authentication is required but
/// the device session survives, so the app must NOT drop it).
pub(crate) fn is_hard_logout(soft_logout: bool) -> bool {
    !soft_logout
}

/// REQ-AUTH-013 (hard logout, no requirement of its own): does this SDK session change mean the session has ended for
/// good? `UnknownToken` is only broadcast by matrix-sdk after its own refresh
/// attempt failed or does not apply (no refresh token / refresh disabled).
pub(crate) fn session_change_ends_session(change: &SessionChange) -> bool {
    match change {
        SessionChange::UnknownToken(data) => is_hard_logout(data.soft_logout),
        SessionChange::TokensRefreshed => false,
    }
}

/// Does this API error kind mean the server ended the session for good
/// (M_UNKNOWN_TOKEN with soft_logout false or absent)?
#[cfg(test)]
pub(crate) fn error_kind_ends_session(kind: Option<&matrix_sdk::ruma::api::error::ErrorKind>) -> bool {
    match kind {
        Some(matrix_sdk::ruma::api::error::ErrorKind::UnknownToken(data)) => {
            is_hard_logout(data.soft_logout)
        }
        _ => false,
    }
}

pub(crate) fn spawn_session_listener(bc: &mut BareChatClient) {
    if let Some(task) = bc.session_listener_task.take() { task.abort(); }
    // REQ-AUTH-034: this listener marks THIS handle's progress only.
    let account = bc.account.clone();
    let Some(client) = bc.client.clone() else { return };
    let Some(db_path) = bc.db_path.clone() else { return };
    let store_key = bc.store_key;
    let homeserver = client.homeserver().to_string();
    let mut rx = client.subscribe_to_session_changes();
    let task = bc.rt.spawn(async move {
        loop {
            match rx.recv().await {
                Ok(SessionChange::TokensRefreshed) => {
                    if let Some(session) = client.matrix_auth().session() {
                        save_session(&db_path, &homeserver, &session, store_key.as_ref());
                    }
                }
                // The token was refused: the session model ends the session
                // (Dart reads it through barechat_session_ended and routes
                // to sign-in). A hard logout drops the account; a soft one
                // keeps it for re-authentication. Only a login or a
                // successful restore leaves that state.
                Ok(change @ SessionChange::UnknownToken(_)) => {
                    if let Some(line) = restore_token_refused_line(&change) {
                        tracing::warn!("{line}");
                    }
                    if let SessionChange::UnknownToken(data) = &change {
                        session_event(&account, SessionEvent::SdkUnknownToken { soft_logout: data.soft_logout });
                        if session_is_hard_ended(&account) {
                            startup_progress_update(&account, |p| p.sync_session_ended());
                        }
                    }
                }
                Err(tokio::sync::broadcast::error::RecvError::Lagged(_)) => continue,
                Err(tokio::sync::broadcast::error::RecvError::Closed) => break,
            }
        }
    });
    bc.session_listener_task = Some(task);
}

/// Get (or lazily build) the cached NotificationSettings for a client, so that
/// locally-set push rules are visible to getters without a sync round-trip.
/// Returns a cheap clone: NotificationSettings shares its rules via Arc, so
/// local mutations propagate to every clone (and to the cached instance).
pub(crate) async fn notification_settings_or_init(
    bc: &BareChatClient,
    client: &Client,
) -> matrix_sdk::notification_settings::NotificationSettings {
    // Never hold the guard across an await.
    let cached = bc.notification_settings.lock().unwrap_or_else(|p| p.into_inner()).clone();
    if let Some(s) = cached {
        return s;
    }
    let settings = client.notification_settings().await;
    let mut slot = bc.notification_settings.lock().unwrap_or_else(|p| p.into_inner());
    slot.get_or_insert(settings).clone()
}
