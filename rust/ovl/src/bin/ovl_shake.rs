//! Overlay 5: the shake recorder. Listen to the ADXL355; when a shake
//! starts (|X| over a threshold), record it - and the recording is the
//! SPI access itself: every sample is one DMA SPI_MEM transfer, and
//! while the shake lasts its destination is the log cursor, so the
//! part's bytes land in the recording without ever passing through the
//! CPU. While shaking, the only UART traffic is one tick ('#') per
//! sample kept; when the motion quiets down, the full recording goes
//! out UART as hex, one sample a line. The testbench model acts the
//! motion out: two quiet samples, five shake samples, quiet again
//! (ovl_accel consumed sample 0 before this overlay runs).
//! (ovl_shake.c, in Rust.)
#![no_std]
#![no_main]

use rv_ovl::{dma_fill, r, r8, w, xfer, RvApi, DMA, DMA_SPI_MEM, DMA_START, GPIO, OVL_SCRATCH,
             PIN_ACC_CS, SPI};

const TH: i32 = 0x10000; /* |X| above this is a shake */
const MAX_SMP: u32 = 32; /* give up, motion or not */
const LOG_MAX: u32 = 0x200 / 9; /* 56 samples fit the scratch */

/// 3 bytes, 20 bits left justified, MSB first, to a signed sample.
fn axis(p: u32) -> i32 {
    let v = (r8(p) as u32) << 12 | (r8(p + 1) as u32) << 4 | (r8(p + 2) as u32) >> 4;
    ((v << 12) as i32) >> 12
}

/// One sample, XDATA3..ZDATA1, nine bytes by DMA straight to dst.
fn sample(dst: u32) -> u32 {
    w(GPIO + 0x08, PIN_ACC_CS);
    xfer(0x08 << 1 | 1); /* XDATA3, and it increments */
    w(DMA + 0x04, dst);
    w(DMA + 0x08, 9);
    w(DMA + 0x0C, DMA_START | dma_fill(0xFF) | DMA_SPI_MEM);
    let mut s = r(DMA + 0x10);
    while s & 1 != 0 {
        s = r(DMA + 0x10);
    }
    w(DMA + 0x10, 6);
    w(GPIO + 0x04, PIN_ACC_CS);
    s & 4 /* ERROR */
}

fn hex1(n: u32) -> u8 {
    if n < 10 {
        b'0' + n as u8
    } else {
        b'a' + (n - 10) as u8
    }
}

fn put_hex(api: &RvApi, b: u32) {
    (api.putc)(hex1(b >> 4));
    (api.putc)(hex1(b & 15));
}

#[no_mangle]
#[link_section = ".text.entry"]
pub extern "C" fn ovl_main(api: *const RvApi) -> i32 {
    let api = unsafe { &*api };
    let mut n = 0u32;
    let mut bad = false;
    let mut rec = false;
    let mut gave_up = true;

    w(SPI + 0x0C, 9); /* 10 MHz, the part's limit */
    (api.puts)(b"ovl5:\0".as_ptr());

    for _ in 0..MAX_SMP {
        let at = OVL_SCRATCH + n * 9;
        if sample(at) != 0 {
            bad = true;
            gave_up = false;
            break;
        }
        let mut x = axis(at);
        if x < 0 {
            x = -x;
        }
        if x > TH {
            /* shaking: keep it, tick */
            rec = true;
            if n < LOG_MAX - 1 {
                n += 1;
            }
            (api.putc)(b'#');
        } else if rec {
            gave_up = false;
            break; /* the shake ended */
        }
    }
    (api.puts)(b"\r\n\0".as_ptr());
    if gave_up || n == 0 {
        bad = true;
    }

    for i in 0..n {
        /* the full recording, after */
        for j in 0..9 {
            put_hex(api, r8(OVL_SCRATCH + i * 9 + j) as u32);
        }
        (api.puts)(b"\r\n\0".as_ptr());
    }

    (api.puts)(if bad {
        b"ovl5: fail\r\n\0".as_ptr()
    } else {
        b"ovl5: rec ok\r\n\0".as_ptr()
    });
    bad as i32
}
