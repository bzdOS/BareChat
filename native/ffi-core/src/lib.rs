// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_MODULE_FFI_CORE
/// purpose: Reusable FFI helpers and generic macros for matrix-rust-sdk bridges.
///   Provides C-string converters, JSON response builders, and 6 macros
///   (ffi_room_void/str/str2/kick, ffi_client_void/str) that eliminate
///   boilerplate for FFI functions operating on Room or Client.
/// context: Separated from barechat_core so any Rust+tokio+matrix project
///   can impl FfiContext and get FFI functions for free.
/// intent: DRY — every FFI function was repeating handle cast + CStr parse +
///   room lookup + block_on + error handling. Macros reduce 15 lines to 1.
// END_MODULE_FFI_CORE

use std::ffi::{CStr, CString};
use std::os::raw::c_char;
use tokio::runtime::Runtime;

/// purpose: Parse C string pointer to &str with empty fallback on null/utf8 error.
/// input: ptr: *const c_char — nullable C string from FFI caller.
/// output: &str — valid UTF-8 slice, default empty on any error.
/// sideEffects: none.
/// safety: ptr must point to a valid null-terminated C string for the
///   call's duration, or be null (returns "").
pub unsafe fn cstr<'a>(ptr: *const c_char) -> &'a str {
    if ptr.is_null() {
        return "";
    }
    unsafe { CStr::from_ptr(ptr).to_str().unwrap_or_default() }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
/// purpose: Marker for a NULL pointer where a string argument is required.
/// output: unit error value carried by `try_cstr`.
pub struct NullArg;

/// purpose: Parse a required C string argument; NULL is an error, not a crash.
/// input: ptr: *const c_char — C string from the FFI caller.
/// output: Ok(&str) (empty on invalid UTF-8), Err(NullArg) when ptr is NULL.
/// sideEffects: none.
/// safety: ptr must be NULL or point to a valid null-terminated C string.
pub unsafe fn try_cstr<'a>(ptr: *const c_char) -> Result<&'a str, NullArg> {
    if ptr.is_null() {
        Err(NullArg)
    } else {
        Ok(unsafe { CStr::from_ptr(ptr).to_str().unwrap_or_default() })
    }
}

/// purpose: The error value an exported function returns for a NULL required
///   argument, chosen by the function's own return type.
pub trait NullArgRet {
    fn null_arg_ret() -> Self;
}
impl NullArgRet for i32 {
    fn null_arg_ret() -> Self { -1 }
}
impl NullArgRet for *mut c_char {
    fn null_arg_ret() -> Self { err_json("null string argument") }
}

/// purpose: The context behind an exported fn's handle, or the fn's error value
///   for a null one: Dart holds null after it released the client, and reading
///   through it ends the process. The one place a handle becomes a reference.
#[macro_export]
macro_rules! ctx_ref {
    ($ctx:ty, $handle:expr) => {
        match unsafe { ($handle as *const $ctx).as_ref() } {
            Some(c) => c,
            None => return $crate::NullArgRet::null_arg_ret(),
        }
    };
}

/// purpose: Required string argument inside an exported fn: yields &str, or
///   records the error on `$ctx` and returns the fn's error value on NULL.
/// input: $ctx: an FfiContext (or reference to one), $ptr: *const c_char.
#[macro_export]
macro_rules! cstr_arg {
    ($ptr:expr) => {
        match unsafe { $crate::try_cstr($ptr) } {
            Ok(s) => s,
            Err(_) => return $crate::NullArgRet::null_arg_ret(),
        }
    };
    ($ctx:expr, $ptr:expr) => {
        match unsafe { $crate::try_cstr($ptr) } {
            Ok(s) => s,
            Err(_) => {
                $crate::FfiContext::record_error(&*$ctx, "null string argument".to_owned());
                return $crate::NullArgRet::null_arg_ret();
            }
        }
    };
}

/// purpose: Owned C string pointer from &str — caller must free via CString::from_raw.
/// input: s: &str — Rust string to convert.
/// output: *mut c_char — heap-allocated C string, must be freed by the caller.
/// sideEffects: allocates on the C heap.
pub fn to_c_string(s: &str) -> *mut c_char {
    CString::new(s).unwrap_or_default().into_raw()
}

/// purpose: Build a JSON-RPC-style error response string.
/// input: msg: &str — human-readable error message.
/// output: *mut c_char — JSON string `{"error":"..."}`, must be freed by the caller.
/// sideEffects: allocates on the C heap.
pub fn err_json(msg: &str) -> *mut c_char {
    to_c_string(&serde_json::json!({"error": msg}).to_string())
}

/// purpose: Build a JSON success response with event_id field.
/// input: event_id: &str — Matrix event ID string.
/// output: *mut c_char — JSON string `{"event_id":"..."}`, must be freed by the caller.
/// sideEffects: allocates on the C heap.
pub fn ok_json(event_id: &str) -> *mut c_char {
    to_c_string(&serde_json::json!({"event_id": event_id}).to_string())
}

/// purpose: Trait for FFI handles that carry a tokio runtime and can resolve
///   Matrix resources (Room, Client, UserId) by string ID.
/// context: Each project (barechat_core, etc.) implements this on its handle
///   struct. The macros below call trait methods, staying generic over the
///   concrete types.
pub trait FfiContext {
    type Room;
    type Client;
    type UserId;
    /// purpose: Access the tokio runtime for block_on.
    fn rt(&self) -> &Runtime;
    /// purpose: Resolve a room by its Matrix room ID string.
    /// input: id: &str — room_id like "!abc:matrix.org".
    /// output: Ok(Room) on success, Err(i32) on not found/not logged in.
    fn room_by_id(&self, id: &str) -> Result<Self::Room, i32>;
    /// purpose: Access the logged-in Matrix client.
    /// output: Err(i32) if not logged in.
    fn client(&self) -> Result<&Self::Client, i32>;
    /// purpose: Parse a user ID string into the project's UserId type.
    /// input: s: &str — user_id like "@user:matrix.org".
    /// output: Err(i32) on invalid format.
    fn parse_user_id(&self, s: &str) -> Result<Self::UserId, i32>;
    /// purpose: Record the last FFI error message (for Dart to surface).
    /// default: no-op; implement to store into the handle.
    fn record_error(&self, _msg: String) {}
    /// purpose: Start `fut` as a background job under the slot name `op` and
    ///   return at once; the caller polls the slot for the outcome. REQ-ROOM-045.
    /// input: op: &str - the job slot name (a name with ':' is private to one
    ///   call); fut: the owned, 'static work, resolving to Ok(()) or the
    ///   failure text.
    /// output: 0 when the job was started, nonzero when it could not be.
    /// sideEffects: spawns a task on the context's runtime and stores its
    ///   outcome in the slot: a non-empty success marker, or the failure text.
    fn spawn_status_job(
        &self,
        op: &str,
        fut: std::pin::Pin<Box<dyn std::future::Future<Output = Result<(), String>> + Send>>,
    ) -> i32;
}

/// purpose: Run a closure's future and convert `Result<T, E>` into i32 status,
///   recording the error message on failure (result value is discarded).
pub fn result_to_status<C: FfiContext, T, E: std::fmt::Display>(ctx: &C, res: Result<T, E>) -> i32 {
    match res {
        Ok(_) => 0,
        Err(e) => { ctx.record_error(e.to_string()); -1 }
    }
}

/// purpose: Generate extern "C" fn that looks up a Room, calls an async closure
///   on it with no extra params, returns i32 (0 = ok, -1 = error).
/// input: $ctx: FfiContext implementor, $fn: C function name, $body: |Room| -> impl Future.
///   Also emits `<fn>_start` (background job form, REQ-ROOM-045).
#[macro_export]
macro_rules! ffi_room_void {
    ($ctx:ty, $fn:ident, $body:expr) => {
        #[unsafe(no_mangle)]
        pub extern "C" fn $fn(
            handle: *mut ::std::ffi::c_void,
            room_id: *const ::std::os::raw::c_char,
        ) -> i32 {
            let ctx: &$ctx = $crate::ctx_ref!($ctx, handle);
            let rid = $crate::cstr_arg!(ctx, room_id);
            match ctx.room_by_id(rid) {
                Ok(room) => $crate::result_to_status(ctx, ctx.rt().block_on($body(room))),
                Err(e) => e,
            }
        }

        // START_FFI_ROOM_VOID_START
        const _: () = {
            #[unsafe(export_name = concat!(stringify!($fn), "_start"))]
            /// purpose: `<fn>_start`: the same action as a background job, so the
            ///   caller (the Flutter UI isolate) never waits for the homeserver. REQ-ROOM-045.
            /// input: handle, room_id, op: the job slot name; every C string is
            ///   copied to an owned String before the job is spawned.
            /// output: 0 when the job was started, else the room-lookup error code.
            /// sideEffects: spawns one task on the context's runtime; its outcome is
            ///   read through the context's job poll under `op`.
            pub extern "C" fn start(
                handle: *mut ::std::ffi::c_void,
                room_id: *const ::std::os::raw::c_char,
                op: *const ::std::os::raw::c_char,
            ) -> i32 {
                let ctx: &$ctx = $crate::ctx_ref!($ctx, handle);
                let rid = $crate::cstr_arg!(ctx, room_id).to_owned();
                let op = $crate::cstr_arg!(ctx, op).to_owned();
                match ctx.room_by_id(&rid) {
                    Ok(room) => ctx.spawn_status_job(
                        &op,
                        Box::pin(async move { $body(room).await.map(|_| ()).map_err(|e| e.to_string()) }),
                    ),
                    Err(e) => e,
                }
            }
        };
        // END_FFI_ROOM_VOID_START
    };
}

/// purpose: Generate extern "C" fn that takes room_id + one String param,
///   looks up the Room, calls an async closure with both.
/// input: $ctx: FfiContext, $fn: C name, $body: |Room, String| -> impl Future.
///   The string param is converted to owned String before the closure.
#[macro_export]
macro_rules! ffi_room_str {
    ($ctx:ty, $fn:ident, $body:expr) => {
        #[unsafe(no_mangle)]
        pub extern "C" fn $fn(
            handle: *mut ::std::ffi::c_void,
            room_id: *const ::std::os::raw::c_char,
            param: *const ::std::os::raw::c_char,
        ) -> i32 {
            let ctx: &$ctx = $crate::ctx_ref!($ctx, handle);
            let rid = $crate::cstr_arg!(ctx, room_id);
            let p = $crate::cstr_arg!(ctx, param).to_owned();
            match ctx.room_by_id(rid) {
                Ok(room) => $crate::result_to_status(ctx, ctx.rt().block_on($body(room, p))),
                Err(e) => e,
            }
        }

        // START_FFI_ROOM_STR_START
        const _: () = {
            #[unsafe(export_name = concat!(stringify!($fn), "_start"))]
            /// purpose: `<fn>_start`: the same action as a background job (REQ-ROOM-045).
            /// input: handle, room_id, param, op: the job slot name; every C string
            ///   is copied to an owned String before the job is spawned.
            /// output: 0 when the job was started, else the room-lookup error code.
            /// sideEffects: spawns one task on the context's runtime.
            pub extern "C" fn start(
                handle: *mut ::std::ffi::c_void,
                room_id: *const ::std::os::raw::c_char,
                param: *const ::std::os::raw::c_char,
                op: *const ::std::os::raw::c_char,
            ) -> i32 {
                let ctx: &$ctx = $crate::ctx_ref!($ctx, handle);
                let rid = $crate::cstr_arg!(ctx, room_id).to_owned();
                let p = $crate::cstr_arg!(ctx, param).to_owned();
                let op = $crate::cstr_arg!(ctx, op).to_owned();
                match ctx.room_by_id(&rid) {
                    Ok(room) => ctx.spawn_status_job(
                        &op,
                        Box::pin(async move { $body(room, p).await.map(|_| ()).map_err(|e| e.to_string()) }),
                    ),
                    Err(e) => e,
                }
            }
        };
        // END_FFI_ROOM_STR_START
    };
}

/// purpose: Generate extern "C" fn that takes room_id + two String params.
/// input: $ctx: FfiContext, $fn: C name, $body: |Room, String, String| -> impl Future.
#[macro_export]
macro_rules! ffi_room_str2 {
    ($ctx:ty, $fn:ident, $body:expr) => {
        #[unsafe(no_mangle)]
        pub extern "C" fn $fn(
            handle: *mut ::std::ffi::c_void,
            room_id: *const ::std::os::raw::c_char,
            p1: *const ::std::os::raw::c_char,
            p2: *const ::std::os::raw::c_char,
        ) -> i32 {
            let ctx: &$ctx = $crate::ctx_ref!($ctx, handle);
            let rid = $crate::cstr_arg!(ctx, room_id);
            let a = $crate::cstr_arg!(ctx, p1).to_owned();
            let b = $crate::cstr_arg!(ctx, p2).to_owned();
            match ctx.room_by_id(rid) {
                Ok(room) => $crate::result_to_status(ctx, ctx.rt().block_on($body(room, a, b))),
                Err(e) => e,
            }
        }
    };
}

/// purpose: Generate extern "C" fn with room_id + user_id (parsed via
///   FfiContext::parse_user_id) + optional reason string.
/// input: $ctx: FfiContext, $fn: C name,
///   $body: |Room, UserId, Option<String>| -> impl Future.
#[macro_export]
macro_rules! ffi_room_kick {
    ($ctx:ty, $fn:ident, $body:expr) => {
        #[unsafe(no_mangle)]
        pub extern "C" fn $fn(
            handle: *mut ::std::ffi::c_void,
            room_id: *const ::std::os::raw::c_char,
            user_id: *const ::std::os::raw::c_char,
            reason: *const ::std::os::raw::c_char,
        ) -> i32 {
            let ctx: &$ctx = $crate::ctx_ref!($ctx, handle);
            let rid = $crate::cstr_arg!(ctx, room_id);
            let uid = match ctx.parse_user_id($crate::cstr_arg!(ctx, user_id)) {
                Ok(u) => u,
                Err(e) => return e,
            };
            let rsn = if reason.is_null() { None } else { Some($crate::cstr_arg!(ctx, reason).to_owned()) };
            match ctx.room_by_id(rid) {
                Ok(room) => $crate::result_to_status(ctx, ctx.rt().block_on($body(room, uid, rsn))),
                Err(e) => e,
            }
        }

        // START_FFI_ROOM_KICK_START
        const _: () = {
            #[unsafe(export_name = concat!(stringify!($fn), "_start"))]
            /// purpose: `<fn>_start`: the same action as a background job (REQ-ROOM-045).
            /// input: handle, room_id, user_id, reason (nullable), op: the job slot
            ///   name; every C string is copied to an owned String before the job
            ///   is spawned.
            /// output: 0 when the job was started, else the lookup/parse error code.
            /// sideEffects: spawns one task on the context's runtime.
            pub extern "C" fn start(
                handle: *mut ::std::ffi::c_void,
                room_id: *const ::std::os::raw::c_char,
                user_id: *const ::std::os::raw::c_char,
                reason: *const ::std::os::raw::c_char,
                op: *const ::std::os::raw::c_char,
            ) -> i32 {
                let ctx: &$ctx = $crate::ctx_ref!($ctx, handle);
                let rid = $crate::cstr_arg!(ctx, room_id).to_owned();
                let uid = match ctx.parse_user_id($crate::cstr_arg!(ctx, user_id)) {
                    Ok(u) => u,
                    Err(e) => return e,
                };
                let rsn = if reason.is_null() { None } else { Some($crate::cstr_arg!(ctx, reason).to_owned()) };
                let op = $crate::cstr_arg!(ctx, op).to_owned();
                match ctx.room_by_id(&rid) {
                    Ok(room) => ctx.spawn_status_job(
                        &op,
                        Box::pin(async move { $body(room, uid, rsn).await.map(|_| ()).map_err(|e| e.to_string()) }),
                    ),
                    Err(e) => e,
                }
            }
        };
        // END_FFI_ROOM_KICK_START
    };
}

/// purpose: Generate extern "C" fn that operates on Client (no room lookup).
/// input: $ctx: FfiContext, $fn: C name, $body: |&Client| -> impl Future.
#[macro_export]
macro_rules! ffi_client_void {
    ($ctx:ty, $fn:ident, $body:expr) => {
        #[unsafe(no_mangle)]
        pub extern "C" fn $fn(
            handle: *mut ::std::ffi::c_void,
        ) -> i32 {
            let ctx: &$ctx = $crate::ctx_ref!($ctx, handle);
            match ctx.client() {
                Ok(client) => $crate::result_to_status(ctx, ctx.rt().block_on($body(client))),
                Err(e) => e,
            }
        }
    };
}

/// purpose: Generate extern "C" fn returning JSON string from Client.
/// input: $ctx: FfiContext, $fn: C name, $body: |&Client| -> Future<String>.
#[macro_export]
macro_rules! ffi_client_json {
    ($ctx:ty, $fn:ident, $body:expr) => {
        #[unsafe(no_mangle)]
        pub extern "C" fn $fn(
            handle: *mut ::std::ffi::c_void,
        ) -> *mut ::std::os::raw::c_char {
            let ctx: &$ctx = $crate::ctx_ref!($ctx, handle);
            match ctx.client() {
                Ok(client) => ctx.rt().block_on($body(client)),
                Err(_) => $crate::err_json("not logged in"),
            }
        }
    };
}

/// purpose: Generate extern "C" fn on Client + one String param.
/// input: $ctx: FfiContext, $fn: C name,
///   $body: |&Client, String| -> impl Future.
#[macro_export]
macro_rules! ffi_client_str {
    ($ctx:ty, $fn:ident, $body:expr) => {
        #[unsafe(no_mangle)]
        pub extern "C" fn $fn(
            handle: *mut ::std::ffi::c_void,
            param: *const ::std::os::raw::c_char,
        ) -> i32 {
            let ctx: &$ctx = $crate::ctx_ref!($ctx, handle);
            let p = $crate::cstr_arg!(ctx, param).to_owned();
            match ctx.client() {
                Ok(client) => $crate::result_to_status(ctx, ctx.rt().block_on($body(client, p))),
                Err(e) => e,
            }
        }
    };
}

// START_TEST_FFI_CORE_JOBS
// purpose: The `<fn>_start` function each room macro emits returns at once with
//   0 while the action is still pending, delivers the outcome through the
//   context's job slot once the action finishes (success and failure text),
//   copies its C strings before returning, and reports a lookup failure without
//   spawning. The synchronous fn of the same macro blocks until the action
//   finishes: that control run shows the test can tell the two apart.
// covers: REQ-ROOM-045
// END_TEST_FFI_CORE_JOBS
#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::HashMap;
    use std::ffi::c_void;
    use std::sync::{Arc, Mutex};
    use std::time::{Duration, Instant};
    use tokio::sync::oneshot;

    struct Fake {
        rt: Runtime,
        outcomes: Arc<Mutex<HashMap<String, Result<(), String>>>>,
    }

    impl FfiContext for Fake {
        type Room = String;
        type Client = ();
        type UserId = String;
        fn rt(&self) -> &Runtime { &self.rt }
        fn room_by_id(&self, id: &str) -> Result<String, i32> {
            if id.starts_with("!missing") { Err(-7) } else { Ok(id.to_owned()) }
        }
        fn client(&self) -> Result<&(), i32> { Ok(&()) }
        fn parse_user_id(&self, s: &str) -> Result<String, i32> {
            if s.starts_with('@') { Ok(s.to_owned()) } else { Err(-9) }
        }
        fn spawn_status_job(
            &self,
            op: &str,
            fut: std::pin::Pin<Box<dyn std::future::Future<Output = Result<(), String>> + Send>>,
        ) -> i32 {
            let out = self.outcomes.clone();
            let op = op.to_owned();
            self.rt.spawn(async move {
                let r = fut.await;
                out.lock().unwrap().insert(op, r);
            });
            0
        }
    }

    fn fake() -> Box<Fake> {
        Box::new(Fake {
            rt: tokio::runtime::Builder::new_multi_thread().worker_threads(2).build().unwrap(),
            outcomes: Arc::default(),
        })
    }

    /// Per-room gates: a body waits for the gate registered under its room id.
    static GATES: Mutex<Option<HashMap<String, oneshot::Receiver<()>>>> = Mutex::new(None);
    /// What the kick body saw: (room, user, reason).
    static SEEN: Mutex<Vec<(String, String, Option<String>)>> = Mutex::new(Vec::new());

    fn gate(room: &str) -> oneshot::Sender<()> {
        let (tx, rx) = oneshot::channel();
        GATES.lock().unwrap().get_or_insert_with(HashMap::new).insert(room.to_owned(), rx);
        tx
    }

    async fn wait_gate(room: String) -> Result<(), String> {
        let rx = GATES.lock().unwrap().as_mut().unwrap().remove(&room);
        match rx {
            Some(rx) => rx.await.map_err(|_| "gate dropped".to_owned()),
            None => Ok(()),
        }
    }

    ffi_room_void!(Fake, t_void, |room: String| async move {
        wait_gate(room.clone()).await?;
        if room.contains("fail") { Err("homeserver said no".to_owned()) } else { Ok(()) }
    });
    ffi_room_str!(Fake, t_str, |room: String, p: String| async move {
        wait_gate(room).await?;
        if p == "bad" { Err("bad param".to_owned()) } else { Ok(()) }
    });
    ffi_room_kick!(Fake, t_kick, |room: String, user: String, reason: Option<String>| async move {
        wait_gate(room.clone()).await?;
        SEEN.lock().unwrap().push((room, user, reason));
        Ok::<(), String>(())
    });

    // The `<fn>_start` functions are reachable only by their exported C symbol.
    unsafe extern "C" {
        #[link_name = "t_void_start"]
        fn start_void(h: *mut c_void, room: *const c_char, op: *const c_char) -> i32;
        #[link_name = "t_str_start"]
        fn start_str(h: *mut c_void, room: *const c_char, p: *const c_char, op: *const c_char) -> i32;
        #[link_name = "t_kick_start"]
        fn start_kick(h: *mut c_void, room: *const c_char, user: *const c_char, reason: *const c_char, op: *const c_char) -> i32;
    }

    fn c(s: &str) -> CString { CString::new(s).unwrap() }

    /// Runs `f` on its own thread; true when it returned within `limit`.
    fn returns_within<F: FnOnce() + Send + 'static>(limit: Duration, f: F) -> bool {
        let (tx, rx) = std::sync::mpsc::channel();
        std::thread::spawn(move || { f(); let _ = tx.send(()); });
        rx.recv_timeout(limit).is_ok()
    }

    fn outcome(f: &Fake, op: &str) -> Option<Result<(), String>> {
        let deadline = Instant::now() + Duration::from_secs(5);
        while Instant::now() < deadline {
            if let Some(r) = f.outcomes.lock().unwrap().get(op) { return Some(r.clone()); }
            std::thread::sleep(Duration::from_millis(10));
        }
        None
    }

    #[test]
    fn void_start_returns_while_pending_then_delivers() {
        let f = fake();
        let h = &*f as *const Fake as usize;
        let open = gate("!room-a");
        let (room, op) = (c("!room-a"), c("leave:1"));
        let started = returns_within(Duration::from_millis(500), move || {
            assert_eq!(unsafe { start_void(h as *mut c_void, room.as_ptr(), op.as_ptr()) }, 0);
        });
        assert!(started, "_start must return while the action is still pending");
        assert!(f.outcomes.lock().unwrap().get("leave:1").is_none(), "no outcome before the gate opens");
        open.send(()).unwrap();
        assert_eq!(outcome(&f, "leave:1"), Some(Ok(())));
    }

    #[test]
    fn control_sync_fn_blocks_until_the_action_finishes() {
        let f = fake();
        let h = &*f as *const Fake as usize;
        let open = gate("!room-b");
        let room = c("!room-b");
        let (tx, rx) = std::sync::mpsc::channel();
        std::thread::spawn(move || {
            let r = t_void(h as *mut c_void, room.as_ptr());
            let _ = tx.send(r);
        });
        assert!(rx.recv_timeout(Duration::from_millis(500)).is_err(),
            "the synchronous fn is expected to still be blocked here");
        open.send(()).unwrap();
        assert_eq!(rx.recv_timeout(Duration::from_secs(5)).unwrap(), 0);
    }

    #[test]
    fn start_reports_the_action_failure_text() {
        let f = fake();
        let h = &*f as *const Fake as usize;
        let (room, op) = (c("!room-fail"), c("leave:2"));
        assert_eq!(unsafe { start_void(h as *mut c_void, room.as_ptr(), op.as_ptr()) }, 0);
        assert_eq!(outcome(&f, "leave:2"), Some(Err("homeserver said no".to_owned())));
    }

    #[test]
    fn start_with_unknown_room_returns_the_lookup_code_and_spawns_nothing() {
        let f = fake();
        let h = &*f as *const Fake as usize;
        let (room, op) = (c("!missing:s"), c("leave:3"));
        assert_eq!(unsafe { start_void(h as *mut c_void, room.as_ptr(), op.as_ptr()) }, -7);
        std::thread::sleep(Duration::from_millis(100));
        assert!(f.outcomes.lock().unwrap().is_empty());
    }

    #[test]
    fn str_start_copies_its_strings_before_returning() {
        let f = fake();
        let h = &*f as *const Fake as usize;
        let open = gate("!room-c");
        let (room, param, op) = (c("!room-c"), c("bad"), c("s:1"));
        assert_eq!(unsafe { start_str(h as *mut c_void, room.as_ptr(), param.as_ptr(), op.as_ptr()) }, 0);
        drop((room, param, op)); // the C buffers are gone while the job is pending
        open.send(()).unwrap();
        assert_eq!(outcome(&f, "s:1"), Some(Err("bad param".to_owned())));
    }

    #[test]
    fn kick_start_passes_user_and_optional_reason_and_rejects_a_bad_user() {
        let f = fake();
        let h = &*f as *const Fake as usize;
        let open = gate("!room-d");
        let (room, user, reason, op) = (c("!room-d"), c("@u:s"), c("spam"), c("k:1"));
        assert_eq!(unsafe { start_kick(h as *mut c_void, room.as_ptr(), user.as_ptr(), reason.as_ptr(), op.as_ptr()) }, 0);
        drop((room, user, reason, op));
        open.send(()).unwrap();
        assert_eq!(outcome(&f, "k:1"), Some(Ok(())));
        let (room, user, op) = (c("!room-e"), c("@v:s"), c("k:2"));
        assert_eq!(unsafe { start_kick(h as *mut c_void, room.as_ptr(), user.as_ptr(), std::ptr::null(), op.as_ptr()) }, 0);
        assert_eq!(outcome(&f, "k:2"), Some(Ok(())));
        let seen = SEEN.lock().unwrap().clone();
        assert!(seen.contains(&("!room-d".into(), "@u:s".into(), Some("spam".into()))));
        assert!(seen.contains(&("!room-e".into(), "@v:s".into(), None)));
        let (room, user, op) = (c("!room-f"), c("nobody"), c("k:3"));
        assert_eq!(unsafe { start_kick(h as *mut c_void, room.as_ptr(), user.as_ptr(), std::ptr::null(), op.as_ptr()) }, -9);
    }
}
