//! Overlay 7, the recorder pipeline's last stage: ship the recording
//! out the UART. It does not trust RAM - it reads the block back from
//! the SD card (CMD17 at REC_LBA, one DMA SPI_MEM transfer over the
//! scratch area, the DMA's CRC-16 engine checking the card's trailing
//! CRC) so what goes out the UART is what actually landed on the card:
//! recorded by DMA, written by DMA, read back by DMA, and only now, at
//! the very end, does the CPU touch the bytes to turn them into hex,
//! one sample a line. One overlay in memory at a time: the recorder
//! (ovl_shake), the writer (ovl_sdwr) and this shipper share the 1 KB
//! overlay area in turn, handing the data on in the scratch area and on
//! the card. (ovl_ship.c, in Rust.)
#![no_std]
#![no_main]

use rv_ovl::{dma_fill, hex1, r, r8, sd_cmd, w, xfer, RvApi, DMA, DMA_CRC_ON, DMA_SPI_MEM,
             DMA_START, GPIO, OVL_SCRATCH, OVL_SCRATCH_SZ, PIN_SD_CS, REC_CNT, REC_DATA,
             REC_LBA, SPI};

const LOG_MAX: u32 = (OVL_SCRATCH_SZ - 4) / 9;

fn put_hex(api: &RvApi, b: u32) {
    (api.putc)(hex1(b >> 4));
    (api.putc)(hex1(b & 15));
}

#[no_mangle]
#[link_section = ".text.entry"]
pub extern "C" fn ovl_main(api: *const RvApi) -> i32 {
    let api = unsafe { &*api };
    let mut bad = false;

    w(SPI + 0x0C, 3); /* the card's 25 MHz */
    w(GPIO + 0x08, PIN_SD_CS);

    if sd_cmd(17, REC_LBA, 1) != 0 {
        bad = true; /* READ_SINGLE_BLOCK */
    }
    let mut token = false;
    for _ in 0..100 {
        if xfer(0xFF) == 0xFE {
            token = true;
            break; /* data token */
        }
    }
    if !token {
        bad = true;
    }

    w(DMA + 0x04, OVL_SCRATCH); /* back over the scratch */
    w(DMA + 0x08, OVL_SCRATCH_SZ);
    w(DMA + 0x14, 0); /* SD data CRC-16 seeds at 0 */
    w(DMA + 0x0C, DMA_START | dma_fill(0xFF) | DMA_CRC_ON | DMA_SPI_MEM);
    let mut s = r(DMA + 0x10);
    while s & 1 != 0 {
        s = r(DMA + 0x10);
    }
    w(DMA + 0x10, 6);
    if s & 4 != 0 {
        bad = true;
    }

    let mut crc = xfer(0xFF) << 8; /* the card's CRC, high first */
    crc |= xfer(0xFF);
    w(GPIO + 0x04, PIN_SD_CS);
    xfer(0xFF); /* release clocks */
    if r(DMA + 0x14) & 0xFFFF != crc {
        bad = true;
    }

    let mut n = r(REC_CNT); /* as read back from the card */
    if n == 0 || n > LOG_MAX {
        n = 0;
        bad = true;
    }
    for i in 0..n {
        /* the full recording */
        for j in 0..9 {
            put_hex(api, r8(REC_DATA + i * 9 + j) as u32);
        }
        (api.puts)(b"\r\n\0".as_ptr());
    }

    (api.puts)(if bad {
        b"ovl7: fail\r\n\0".as_ptr()
    } else {
        b"ovl7: ship ok\r\n\0".as_ptr()
    });
    bad as i32
}
