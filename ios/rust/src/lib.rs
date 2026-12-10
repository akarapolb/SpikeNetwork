//! The iOS app's native library. Four C ABI functions, all UTF-8 strings:
//! open an engine on a directory, run a JSON command (see `spike_app::bridge`),
//! free a returned string, and close the engine.

use spike_app::bridge::Engine;
use std::ffi::{CStr, CString};
use std::os::raw::c_char;

/// Opaque handle exposed to Swift/C.
#[repr(C)]
pub struct SpikeEngine {
    _private: [u8; 0],
}

fn cstr_to_string(ptr: *const c_char) -> Option<String> {
    if ptr.is_null() {
        return None;
    }
    // SAFETY: Caller passes a valid NUL-terminated UTF-8 C string.
    let c = unsafe { CStr::from_ptr(ptr) };
    Some(c.to_string_lossy().into_owned())
}

fn string_to_c(s: String) -> *mut c_char {
    // Strip any embedded NUL bytes so CString::new cannot fail.
    let clean = if s.contains('\0') {
        s.replace('\0', "")
    } else {
        s
    };
    CString::new(clean)
        .unwrap_or_else(|_| CString::new(r#"{"err":"encoding error"}"#).expect("static json"))
        .into_raw()
}

/// Open an engine whose state lives in `data_dir`. Returns NULL on error.
#[no_mangle]
pub extern "C" fn spike_open(data_dir: *const c_char) -> *mut SpikeEngine {
    let Some(dir) = cstr_to_string(data_dir) else {
        return std::ptr::null_mut();
    };
    match std::panic::catch_unwind(|| Engine::new(dir)) {
        Ok(Ok(engine)) => Box::into_raw(Box::new(engine)) as *mut SpikeEngine,
        _ => std::ptr::null_mut(),
    }
}

/// Run one JSON command. Blocking: call from a background thread/executor.
/// Always returns a NUL-terminated UTF-8 JSON string (`{"ok":...}` or `{"err":"..."}`).
/// Free the returned string with `spike_free_string`.
#[no_mangle]
pub extern "C" fn spike_call(
    engine: *mut SpikeEngine,
    command: *const c_char,
    args_json: *const c_char,
) -> *mut c_char {
    if engine.is_null() {
        return string_to_c(r#"{"err":"the engine is not open"}"#.to_string());
    }
    let Some(command) = cstr_to_string(command) else {
        return string_to_c(r#"{"err":"missing command"}"#.to_string());
    };
    let args = cstr_to_string(args_json).unwrap_or_else(|| "{}".to_string());

    // SAFETY: `engine` came from `spike_open` and has not yet been passed to `spike_close`.
    let eng = unsafe { &*(engine as *const Engine) };
    string_to_c(eng.call(&command, &args))
}

/// Free a string returned by `spike_call`. Safe to call with NULL.
///
/// # Safety
/// `s` must be NULL or a pointer returned by `spike_call` that has not been freed yet.
#[no_mangle]
pub unsafe extern "C" fn spike_free_string(s: *mut c_char) {
    if !s.is_null() {
        // SAFETY: `s` was created by `CString::into_raw` in `string_to_c`.
        unsafe {
            drop(CString::from_raw(s));
        }
    }
}

/// Close an engine returned by `spike_open`. Safe to call with NULL.
#[no_mangle]
pub extern "C" fn spike_close(engine: *mut SpikeEngine) {
    if !engine.is_null() {
        // SAFETY: `engine` was created by `Box::into_raw` in `spike_open`.
        unsafe {
            drop(Box::from_raw(engine as *mut Engine));
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn open_status_and_close() {
        let dir = std::env::temp_dir().join(format!("spike-ios-test-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();

        let c_dir = CString::new(dir.to_string_lossy().as_ref()).unwrap();
        let eng = spike_open(c_dir.as_ptr());
        assert!(!eng.is_null());

        let cmd = CString::new("app_status").unwrap();
        let args = CString::new("{}").unwrap();
        let res_ptr = spike_call(eng, cmd.as_ptr(), args.as_ptr());
        assert!(!res_ptr.is_null());
        let res = unsafe { CStr::from_ptr(res_ptr) }
            .to_str()
            .unwrap()
            .to_string();
        unsafe { spike_free_string(res_ptr) };

        assert!(
            res.contains(r#""exists":false"#),
            "unexpected response: {res}"
        );
        assert!(
            res.contains(r#""unlocked":false"#),
            "unexpected response: {res}"
        );

        spike_close(eng);
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn ffi_handles_nulls_malformed_json_and_locked_access() {
        // Null engine & null command never panic
        let p1 = spike_call(std::ptr::null_mut(), std::ptr::null(), std::ptr::null());
        let s1 = unsafe { CStr::from_ptr(p1) }.to_str().unwrap().to_string();
        unsafe { spike_free_string(p1) };
        assert!(s1.contains(r#""err""#));

        unsafe { spike_free_string(std::ptr::null_mut()) };
        spike_close(std::ptr::null_mut());

        let dir = std::env::temp_dir().join(format!("spike-ios-sec-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();

        let c_dir = CString::new(dir.to_string_lossy().as_ref()).unwrap();
        let eng = spike_open(c_dir.as_ptr());
        assert!(!eng.is_null());

        // Malformed JSON rejected cleanly
        let cmd = CString::new("overview").unwrap();
        let bad_json = CString::new("{not valid json").unwrap();
        let p2 = spike_call(eng, cmd.as_ptr(), bad_json.as_ptr());
        let s2 = unsafe { CStr::from_ptr(p2) }.to_str().unwrap().to_string();
        unsafe { spike_free_string(p2) };
        assert!(s2.contains(r#""err""#));

        // Locked engine rejects privileged command
        let empty = CString::new("{}").unwrap();
        let p3 = spike_call(eng, cmd.as_ptr(), empty.as_ptr());
        let s3 = unsafe { CStr::from_ptr(p3) }.to_str().unwrap().to_string();
        unsafe { spike_free_string(p3) };
        assert!(s3.contains("locked"), "expected locked error, got: {s3}");

        // Unknown command rejected cleanly
        let unk = CString::new("../../etc/passwd").unwrap();
        let p4 = spike_call(eng, unk.as_ptr(), empty.as_ptr());
        let s4 = unsafe { CStr::from_ptr(p4) }.to_str().unwrap().to_string();
        unsafe { spike_free_string(p4) };
        assert!(s4.contains(r#""err""#));

        spike_close(eng);
        let _ = std::fs::remove_dir_all(&dir);
    }
}
