//! Overlay 3: an SD card in SPI mode on the IO SPI port, chip select
//! GPIO pin 4. The standard SPI mode entry - 80 clocks with CS high at
//! the 400 kHz reset divider, CMD0, CMD8, ACMD41 until the card leaves
//! idle - then the 512 byte block moves at 25 MHz and never through the
//! CPU: one DMA SPI_MEM transfer clocks FILL 0xFF out while the block
//! lands in the overlay scratch, the DMA's CRC-16 engine summing it on
//! the way. SD data blocks carry the same polynomial the engine
//! computes, seeded 0 instead of 0xFFFF, so seeding the CRC register
//! with 0 makes the card's trailing CRC directly comparable: the
//! hardware checks the block. (ovl_sd.c, in Rust.)
#![no_std]
#![no_main]

use rv_ovl::{dma_fill, r, r8, w, xfer, RvApi, DMA, DMA_CRC_ON, DMA_SPI_MEM, DMA_START, GPIO,
             OVL_SCRATCH, PIN_SD_CS, SPI};

const LBA: u32 = 9; /* the block this test reads */

/// Send a command frame, return R1 (0xFF when the card never answered).
/// The leading 0xFF gives the card a byte of air after the last reply.
fn sd_cmd(cmd: u32, arg: u32, crc: u32) -> u32 {
    let mut r1 = 0xFF;
    xfer(0xFF);
    xfer(0x40 | cmd);
    xfer(arg >> 24);
    xfer(arg >> 16);
    xfer(arg >> 8);
    xfer(arg);
    xfer(crc);
    for _ in 0..8 {
        r1 = xfer(0xFF);
        if r1 & 0x80 == 0 {
            break;
        }
    }
    r1
}

#[no_mangle]
#[link_section = ".text.entry"]
pub extern "C" fn ovl_main(api: *const RvApi) -> i32 {
    let api = unsafe { &*api };
    let mut bad = false;

    /* wake: at least 74 clocks with CS high, at the 400 kHz reset DIV */
    w(GPIO + 0x04, PIN_SD_CS);
    for _ in 0..10 {
        xfer(0xFF);
    }

    w(GPIO + 0x08, PIN_SD_CS);
    if sd_cmd(0, 0, 0x95) != 0x01 {
        bad = true; /* GO_IDLE_STATE */
    }
    if sd_cmd(8, 0x1AA, 0x87) != 0x01 {
        bad = true; /* SEND_IF_COND, 2.7-3.6 V */
    }
    xfer(0xFF);
    xfer(0xFF); /* the R7 echo */
    if xfer(0xFF) & 0x0F != 0x01 || xfer(0xFF) != 0xAA {
        bad = true;
    }
    let mut out_of_idle = false;
    for _ in 0..100 {
        /* ACMD41 until out of idle; HCS: block addressing */
        sd_cmd(55, 0, 1);
        if sd_cmd(41, 1 << 30, 1) == 0 {
            out_of_idle = true;
            break;
        }
    }
    if !out_of_idle {
        bad = true;
    }

    w(SPI + 0x0C, 3); /* init done: 25 MHz */

    if sd_cmd(17, LBA, 1) != 0 {
        bad = true; /* READ_SINGLE_BLOCK */
    }
    let mut token = false;
    for _ in 0..100 {
        if xfer(0xFF) == 0xFE {
            token = true;
            break;
        }
    }
    if !token {
        bad = true;
    }

    /* the block itself: hardware end to end */
    w(DMA + 0x04, OVL_SCRATCH);
    w(DMA + 0x08, 512);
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
    if r8(OVL_SCRATCH) != LBA as u8 || r8(OVL_SCRATCH + 511) != (LBA ^ 255) as u8 {
        bad = true;
    }

    (api.ovl_next)(4); /* the accelerometer overlay */
    (api.puts)(if bad {
        b"ovl3: fail\r\n\0".as_ptr()
    } else {
        b"ovl3: sd ok\r\n\0".as_ptr()
    });
    bad as i32
}
