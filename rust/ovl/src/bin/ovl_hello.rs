//! Overlay 0: say hello through the monitor's console and chain to
//! overlay 1. The smallest overlay there is. (ovl_hello.c, in Rust.)
#![no_std]
#![no_main]

use rv_ovl::RvApi;

#[no_mangle]
#[link_section = ".text.entry"]
pub extern "C" fn ovl_main(api: *const RvApi) -> i32 {
    let api = unsafe { &*api };
    (api.puts)(b"ovl0: hello\r\n\0".as_ptr());
    (api.ovl_next)(1);
    0
}
