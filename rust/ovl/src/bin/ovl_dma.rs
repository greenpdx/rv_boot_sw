//! Overlay 1: prove the DMA from inside an overlay. Fill the scratch
//! area, copy its first half over its second half with DMA COPY, check,
//! zero the first half with DMA ZERO, check, blip GPIO 1. The overlay
//! that ran this very code arrived by the same DMA. (ovl_dma.c, in Rust.)
#![no_std]
#![no_main]

use core::ptr::{read_volatile, write_volatile};
use rv_ovl::{w, RvApi, GPIO, OVL_SCRATCH};

const WORDS: usize = 16;

#[no_mangle]
#[link_section = ".text.entry"]
pub extern "C" fn ovl_main(api: *const RvApi) -> i32 {
    let api = unsafe { &*api };
    let s = OVL_SCRATCH as *mut u32;
    let mut bad = 0;

    unsafe {
        for i in 0..WORDS {
            write_volatile(s.add(i), 0x5AA5_0000 + i as u32);
        }

        bad |= (api.dma_copy)(s.add(WORDS).cast(), s.cast_const().cast(), (WORDS * 4) as u32);
        for i in 0..WORDS {
            if read_volatile(s.add(WORDS + i)) != 0x5AA5_0000 + i as u32 {
                bad = 1;
            }
        }

        bad |= (api.dma_zero)(s.cast(), (WORDS * 4) as u32);
        for i in 0..WORDS {
            if read_volatile(s.add(i)) != 0 {
                bad = 1;
            }
        }
    }

    w(GPIO + 0x0C, 2); /* TOGGLE pin 1 */

    if bad != 0 {
        (api.puts)(b"ovl1: fail\r\n\0".as_ptr());
        return 1;
    }
    (api.puts)(b"ovl1: dma ok\r\n\0".as_ptr());
    (api.ovl_next)(2);
    0
}
