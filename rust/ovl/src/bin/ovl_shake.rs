//! Overlay 5, the first stage of the recorder pipeline, the
//! triggered-burst edition: the recording runs with the core asleep.
//! The ADXL355's DRDY pin is wired to the DMA's burst trigger (GPIO 6),
//! so the sensor itself clocks the sampling: at each conversion the DMA
//! runs one framed burst - chip select forced low, the read command,
//! nine data bytes straight to the log - and the core executes nothing.
//! This overlay arms the channel (N_SMP bursts, DST walking REC_DATA),
//! sleeps in WFI on the DMA interrupt - mstatus.MIE stays 0, so no trap
//! is taken and no handler exists, WFI wakes on pending alone - and
//! wakes once, when the whole recording is parked. One manual sample is
//! read first: DRDY may already be high, and it only makes a new edge
//! after a read clears it. Hands the log on (REC_CNT, REC_DATA) and
//! chains to ovl_sdwr: one overlay in memory at a time, the data handed
//! on in RAM. (ovl_shake.c, in Rust.)
#![no_std]
#![no_main]

use core::arch::asm;
use rv_ovl::{dma_cmd, dma_fill, r, w, xfer, RvApi, DMA, DMA_BURST, DMA_IRQ_ON, DMA_SPI_MEM,
             DMA_START, DMA_TRG, GPIO, IRQ_CTRL, IRQ_LINE_DMA, OVL_SCRATCH, OVL_SCRATCH_SZ,
             PIN_ACC_CS, REC_CNT, REC_DATA, SPI};

const N_SMP: u32 = 8; /* conversions to record */
const RD_XDATA3: u32 = 0x08 << 1 | 1; /* ADXL355 read, increments */
const MIE_MEIE: u32 = 1 << 11;

#[no_mangle]
#[link_section = ".text.entry"]
pub extern "C" fn ovl_main(api: *const RvApi) -> i32 {
    let api = unsafe { &*api };
    let mut bad = false;

    (api.dma_zero)(OVL_SCRATCH as *mut u8, OVL_SCRATCH_SZ);
    w(SPI + 0x0C, 9); /* 10 MHz, the part's limit */

    /* the manual sample that clears a held DRDY; its bytes land where
       burst 1 lands next, so nothing stale survives */
    w(GPIO + 0x08, PIN_ACC_CS);
    xfer(RD_XDATA3); /* XDATA3, and it increments */
    w(DMA + 0x04, REC_DATA);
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

    /* arm N_SMP bursts, one per DRDY edge, and sleep through them */
    if !bad {
        w(DMA + 0x04, REC_DATA);
        w(DMA + 0x08, 9);
        w(DMA + 0x1C, N_SMP);
        w(IRQ_CTRL + 0x04, IRQ_LINE_DMA);
        unsafe { asm!("csrs mie, {0}", in(reg) MIE_MEIE, options(nomem, nostack)) };
        w(DMA + 0x0C, DMA_START | DMA_BURST | DMA_TRG | DMA_IRQ_ON
                    | dma_cmd(RD_XDATA3) | dma_fill(0xFF) | DMA_SPI_MEM);
        s = r(DMA + 0x10);
        while s & 6 == 0 {
            unsafe { asm!("wfi", options(nomem, nostack)) };
            s = r(DMA + 0x10);
        }
        unsafe { asm!("csrc mie, {0}", in(reg) MIE_MEIE, options(nomem, nostack)) };
        w(IRQ_CTRL + 0x04, 0);
        w(DMA + 0x10, 6); /* DONE off, the IRQ with it */
        if s & 4 != 0 {
            bad = true;
        }
    }

    w(REC_CNT, if bad { 0 } else { N_SMP }); /* the hand-off */

    (api.ovl_next)(6); /* park it on the SD card */
    (api.puts)(if bad {
        b"ovl5: fail\r\n\0".as_ptr()
    } else {
        b"ovl5: rec ok\r\n\0".as_ptr()
    });
    bad as i32
}
