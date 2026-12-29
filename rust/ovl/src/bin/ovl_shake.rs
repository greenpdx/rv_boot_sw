//! Overlay 5, the first stage of the recorder pipeline: listen to the
//! ADXL355 and, when a shake starts (|X| over a threshold), record it -
//! and the recording is the SPI access itself: every sample is one DMA
//! SPI_MEM transfer, and while the shake lasts its destination is the
//! log cursor, so the part's bytes land in the recording without ever
//! passing through the CPU. While shaking, the only UART traffic is one
//! tick ('#') per sample kept. When the motion quiets down the overlay
//! leaves the recording in the scratch area (REC_CNT, REC_DATA - the
//! pipeline's contract) and chains to ovl_sdwr, which parks it on the
//! SD card: one overlay in memory at a time, the data handed on in RAM.
//! (ovl_shake.c, in Rust.)
#![no_std]
#![no_main]

use rv_ovl::{dma_fill, r, r8, w, w8, xfer, RvApi, DMA, DMA_SPI_MEM, DMA_START, GPIO,
             OVL_SCRATCH, OVL_SCRATCH_SZ, PIN_ACC_CS, REC_CNT, REC_DATA, SPI};

const TH: i32 = 0x10000; /* |X| above this is a shake */
const MAX_SMP: u32 = 32; /* give up, motion or not */
const LOG_MAX: u32 = (OVL_SCRATCH_SZ - 4) / 9; /* 56 samples after REC_CNT */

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

#[no_mangle]
#[link_section = ".text.entry"]
pub extern "C" fn ovl_main(api: *const RvApi) -> i32 {
    let api = unsafe { &*api };
    let mut n = 0u32;
    let mut bad = false;
    let mut rec = false;
    let mut gave_up = true;

    (api.dma_zero)(OVL_SCRATCH as *mut u8, OVL_SCRATCH_SZ);
    w(SPI + 0x0C, 9); /* 10 MHz, the part's limit */
    (api.puts)(b"ovl5:\0".as_ptr());

    for _ in 0..MAX_SMP {
        let at = REC_DATA + n * 9;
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

    for j in 0..9 {
        w8(REC_DATA + n * 9 + j, 0); /* the sample that ended it */
    }
    w(REC_CNT, n); /* the hand-off */

    (api.ovl_next)(6); /* park it on the SD card */
    (api.puts)(if bad {
        b"ovl5: fail\r\n\0".as_ptr()
    } else {
        b"ovl5: rec ok\r\n\0".as_ptr()
    });
    bad as i32
}
