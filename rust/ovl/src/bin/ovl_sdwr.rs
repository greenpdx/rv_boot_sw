//! Overlay 6, the recorder pipeline's second stage: park the recording
//! on the SD card. The card was initialized by ovl_sd, so this is one
//! CMD24 (WRITE_BLOCK) at REC_LBA, and the block itself - the whole
//! scratch area, REC_CNT then the samples, 512 bytes - goes out by one
//! DMA MEM_SPI transfer: memory bytes clock out the IO SPI, nothing
//! passes through the CPU, and the DMA's CRC-16 engine sums them on the
//! way. SD write blocks carry the same polynomial seeded with 0, so the
//! engine's sum, seeded 0, IS the CRC the card wants: the hardware
//! computes the write CRC too. Then the data response token is checked
//! (xxx00101 = accepted) and the busy bytes are waited out. The scratch
//! is left untouched; ovl_ship reads the block back and ships it.
//! (ovl_sdwr.c, in Rust.)
#![no_std]
#![no_main]

use rv_ovl::{r, sd_cmd, w, xfer, RvApi, DMA, DMA_CRC_ON, DMA_MEM_SPI, DMA_START, GPIO,
             OVL_SCRATCH, OVL_SCRATCH_SZ, PIN_SD_CS, REC_LBA, SPI};

#[no_mangle]
#[link_section = ".text.entry"]
pub extern "C" fn ovl_main(api: *const RvApi) -> i32 {
    let api = unsafe { &*api };
    let mut bad = false;

    w(SPI + 0x0C, 3); /* back to the card's 25 MHz */
    w(GPIO + 0x08, PIN_SD_CS);

    if sd_cmd(24, REC_LBA, 1) != 0 {
        bad = true; /* WRITE_BLOCK */
    }
    xfer(0xFF); /* a byte of air */
    xfer(0xFE); /* the data token */

    /* the block itself: hardware end to end, CRC included */
    w(DMA, OVL_SCRATCH);
    w(DMA + 0x08, OVL_SCRATCH_SZ);
    w(DMA + 0x14, 0); /* SD data CRC-16 seeds at 0 */
    w(DMA + 0x0C, DMA_START | DMA_CRC_ON | DMA_MEM_SPI);
    let mut s = r(DMA + 0x10);
    while s & 1 != 0 {
        s = r(DMA + 0x10);
    }
    w(DMA + 0x10, 6);
    if s & 4 != 0 {
        bad = true;
    }

    let crc = r(DMA + 0x14) & 0xFFFF; /* the engine's sum IS the CRC */
    xfer(crc >> 8);
    xfer(crc);

    if xfer(0xFF) & 0x1F != 0x05 {
        bad = true; /* data response: accepted */
    }
    let mut free = false;
    for _ in 0..100 {
        if xfer(0xFF) == 0xFF {
            free = true;
            break; /* busy over */
        }
    }
    if !free {
        bad = true;
    }

    w(GPIO + 0x04, PIN_SD_CS);
    xfer(0xFF); /* release clocks */

    (api.ovl_next)(7); /* ship it out the UART */
    (api.puts)(if bad {
        b"ovl6: fail\r\n\0".as_ptr()
    } else {
        b"ovl6: wr ok\r\n\0".as_ptr()
    });
    bad as i32
}
