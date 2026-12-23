// Yod: C interface to Anki's Rust engine.
// License: GNU AGPL, version 3 or later; http://www.gnu.org/licenses/agpl.html
//
// One opaque backend handle, one "run this protobuf method" call, one free.
// Every call returns a buffer the caller must hand back to yod_buffer_free().

use std::panic::catch_unwind;
use std::panic::AssertUnwindSafe;
use std::ptr;
use std::slice;

use anki::backend::init_backend;
use anki::backend::Backend;
use anki_proto::backend::backend_error::Kind;
use anki_proto::backend::BackendError;
use prost::Message;

/// `status`: 0 = protobuf response, 1 = protobuf `BackendError`.
#[repr(C)]
pub struct YodBuffer {
    pub data: *mut u8,
    pub len: usize,
    pub cap: usize,
    pub status: i32,
}

impl YodBuffer {
    fn new(mut bytes: Vec<u8>, status: i32) -> Self {
        let buffer = YodBuffer {
            data: bytes.as_mut_ptr(),
            len: bytes.len(),
            cap: bytes.capacity(),
            status,
        };
        std::mem::forget(bytes);
        buffer
    }

    fn error(message: String) -> Self {
        let err = BackendError {
            message,
            kind: Kind::AnkidroidPanicError as i32,
            ..Default::default()
        };
        YodBuffer::new(err.encode_to_vec(), 1)
    }
}

unsafe fn bytes<'a>(data: *const u8, len: usize) -> &'a [u8] {
    if data.is_null() || len == 0 {
        &[]
    } else {
        slice::from_raw_parts(data, len)
    }
}

/// Create a backend from an encoded `BackendInit`. Null on failure.
///
/// # Safety
/// `data` must point to `len` readable bytes.
#[no_mangle]
pub unsafe extern "C" fn yod_backend_open(data: *const u8, len: usize) -> *mut Backend {
    let input = bytes(data, len);
    match catch_unwind(|| init_backend(input)) {
        Ok(Ok(backend)) => Box::into_raw(Box::new(backend)),
        _ => ptr::null_mut(),
    }
}

/// # Safety
/// `backend` must come from `yod_backend_open` and must not be used afterwards.
#[no_mangle]
pub unsafe extern "C" fn yod_backend_close(backend: *mut Backend) {
    if !backend.is_null() {
        drop(Box::from_raw(backend));
    }
}

/// Run one engine method. Safe to call from several threads at once: the engine
/// guards the collection with its own lock.
///
/// # Safety
/// `backend` must be a live handle and `data` must point to `len` readable bytes.
#[no_mangle]
pub unsafe extern "C" fn yod_backend_run(
    backend: *const Backend,
    service: u32,
    method: u32,
    data: *const u8,
    len: usize,
) -> YodBuffer {
    let Some(backend) = backend.as_ref() else {
        return YodBuffer::error("engine is not running".into());
    };
    let input = bytes(data, len);
    // A panic must not cross into Swift: report it as an error instead.
    let result = catch_unwind(AssertUnwindSafe(|| {
        backend.run_service_method(service, method, input)
    }));
    match result {
        Ok(Ok(out)) => YodBuffer::new(out, 0),
        Ok(Err(err)) => YodBuffer::new(err, 1),
        Err(panic) => {
            let message = panic
                .downcast_ref::<String>()
                .cloned()
                .or_else(|| panic.downcast_ref::<&str>().map(|s| s.to_string()))
                .unwrap_or_else(|| "unknown".into());
            YodBuffer::error(format!("engine panic: {message}"))
        }
    }
}

/// # Safety
/// `buffer` must come from `yod_backend_run` and be freed only once.
#[no_mangle]
pub unsafe extern "C" fn yod_buffer_free(buffer: YodBuffer) {
    if !buffer.data.is_null() {
        drop(Vec::from_raw_parts(buffer.data, buffer.len, buffer.cap));
    }
}
