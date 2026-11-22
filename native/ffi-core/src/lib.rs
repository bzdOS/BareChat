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
    to_c_string(&format!(r#"{{"error":"{}"}}"#, msg))
}

/// purpose: Build a JSON success response with event_id field.
/// input: event_id: &str — Matrix event ID string.
/// output: *mut c_char — JSON string `{"event_id":"..."}`, must be freed by the caller.
/// sideEffects: allocates on the C heap.
pub fn ok_json(event_id: &str) -> *mut c_char {
    to_c_string(&format!(r#"{{"event_id":"{}"}}"#, event_id))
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
#[macro_export]
macro_rules! ffi_room_void {
    ($ctx:ty, $fn:ident, $body:expr) => {
        #[unsafe(no_mangle)]
        pub extern "C" fn $fn(
            handle: *mut ::std::ffi::c_void,
            room_id: *const ::std::os::raw::c_char,
        ) -> i32 {
            let ctx: &$ctx = unsafe { &*(handle as *const $ctx) };
            let rid = $crate::cstr_arg!(ctx, room_id);
            match ctx.room_by_id(rid) {
                Ok(room) => $crate::result_to_status(ctx, ctx.rt().block_on($body(room))),
                Err(e) => e,
            }
        }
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
            let ctx: &$ctx = unsafe { &*(handle as *const $ctx) };
            let rid = $crate::cstr_arg!(ctx, room_id);
            let p = $crate::cstr_arg!(ctx, param).to_owned();
            match ctx.room_by_id(rid) {
                Ok(room) => $crate::result_to_status(ctx, ctx.rt().block_on($body(room, p))),
                Err(e) => e,
            }
        }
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
            let ctx: &$ctx = unsafe { &*(handle as *const $ctx) };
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
            let ctx: &$ctx = unsafe { &*(handle as *const $ctx) };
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
            let ctx: &$ctx = unsafe { &*(handle as *const $ctx) };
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
            let ctx: &$ctx = unsafe { &*(handle as *const $ctx) };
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
            let ctx: &$ctx = unsafe { &*(handle as *const $ctx) };
            let p = $crate::cstr_arg!(ctx, param).to_owned();
            match ctx.client() {
                Ok(client) => $crate::result_to_status(ctx, ctx.rt().block_on($body(client, p))),
                Err(e) => e,
            }
        }
    };
}
