//! Overlay 4: an ADXL355 3 axis accelerometer on the IO SPI port, chip
//! select GPIO pin 5. The ADXL355 command byte is address << 1 | R/W
//! (1 = read), and the address steps on every byte after it. Three
//! reads and a write:
//!   - the ID registers 0x00..0x02, which must answer 0xAD, 0x1D, 0xED
//!     (DEVID_AD, DEVID_MST, PARTID - 0xED is 355 in octal);
//!   - POWER_CTL (0x2D) written 0: the part resets into standby and
//!     reads all zero data until measurement mode is on;
//!   - one sample, XDATA3..ZDATA1 (0x08..0x10), nine bytes by DMA
//!     SPI_MEM into the overlay scratch, not through the CPU. Each axis
//!     is 20 bits left justified in 3 bytes, MSB first.
//! The ADXL355 tops out at 10 MHz, so the divider is set for that
//! first. The testbench model answers X +0x01234, Y -256, Z +0x40000.
//! (ovl_accel.c, in Rust.)
#![no_std]
#![no_main]

use rv_ovl::{dma_fill, r, r8, w, xfer, RvApi, DMA, DMA_SPI_MEM, DMA_START, GPIO, OVL_SCRATCH,
             PIN_ACC_CS, SPI};

/// 3 bytes, 20 bits left justified, MSB first, to a signed sample.
fn axis(p: u32) -> i32 {
    let v = (r8(p) as u32) << 12 | (r8(p + 1) as u32) << 4 | (r8(p + 2) as u32) >> 4;
    ((v << 12) as i32) >> 12
}

#[no_mangle]
#[link_section = ".text.entry"]
pub extern "C" fn ovl_main(api: *const RvApi) -> i32 {
    let api = unsafe { &*api };
    let mut bad = false;

    w(SPI + 0x0C, 9); /* 10 MHz, the part's limit */

    w(GPIO + 0x08, PIN_ACC_CS); /* who is there: the 3 IDs */
    xfer(0x00 << 1 | 1);
    let ad = xfer(0xFF);
    let mst = xfer(0xFF);
    let prt = xfer(0xFF);
    w(GPIO + 0x04, PIN_ACC_CS);
    if ad != 0xAD || mst != 0x1D || prt != 0xED {
        bad = true;
    }

    w(GPIO + 0x08, PIN_ACC_CS); /* POWER_CTL: leave standby */
    xfer(0x2D << 1);
    xfer(0x00);
    w(GPIO + 0x04, PIN_ACC_CS);

    w(GPIO + 0x08, PIN_ACC_CS); /* one sample, all three axes */
    xfer(0x08 << 1 | 1); /* XDATA3, and it increments */
    w(DMA + 0x04, OVL_SCRATCH);
    w(DMA + 0x08, 9);
    w(DMA + 0x0C, DMA_START | dma_fill(0xFF) | DMA_SPI_MEM);
    let mut s = r(DMA + 0x10);
    while s & 1 != 0 {
        s = r(DMA + 0x10);
    }
    w(DMA + 0x10, 6);
    w(GPIO + 0x04, PIN_ACC_CS);
    if s & 4 != 0 {
        bad = true;
    }

    if axis(OVL_SCRATCH) != 0x01234
        || axis(OVL_SCRATCH + 3) != -256
        || axis(OVL_SCRATCH + 6) != 0x40000
    {
        bad = true;
    }

    (api.ovl_next)(5); /* the shake recorder */
    (api.puts)(if bad {
        b"ovl4: fail\r\n\0".as_ptr()
    } else {
        b"ovl4: accel ok\r\n\0".as_ptr()
    });
    bad as i32
}
