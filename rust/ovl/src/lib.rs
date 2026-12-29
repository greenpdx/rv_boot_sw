//! What every overlay shares: the monitor's API table (repr(C), the
//! other half of include/layout.h's struct rv_api), raw register
//! access, the IO SPI byte transfer, and the panic handler. An overlay
//! may own no .data or .bss (overlays/link.ld asserts it), so nothing
//! here is a static: scratch lives at OVL_SCRATCH, as in C.
#![no_std]

use core::ptr::{read_volatile, write_volatile};

/* include/layout.h, the parts an overlay touches */
pub const GPIO: u32 = 0x1000_0000;
pub const SPI: u32 = 0x1000_3000;
pub const DMA: u32 = 0x1000_4000;

pub const OVL_BASE: u32 = 0x400;
pub const OVL_SCRATCH: u32 = 0x1_0300;

pub const DMA_START: u32 = 0x8000_0000;
pub const DMA_CRC_ON: u32 = 0x10;
pub const DMA_SPI_MEM: u32 = 7;
/// A CTRL write always latches FILL from bits [15:8]: say 0xFF out loud.
pub const fn dma_fill(b: u32) -> u32 {
    b << 8
}

pub const PIN_SD_CS: u32 = 1 << 4;
pub const PIN_ACC_CS: u32 = 1 << 5;

#[inline(always)]
pub fn w(a: u32, v: u32) {
    unsafe { write_volatile(a as *mut u32, v) }
}
#[inline(always)]
pub fn r(a: u32) -> u32 {
    unsafe { read_volatile(a as *const u32) }
}
#[inline(always)]
pub fn r8(a: u32) -> u8 {
    unsafe { read_volatile(a as *const u8) }
}

/// One byte out, one byte in, on the IO SPI port (RV_SPI: a DATA write
/// starts, STATUS bit 0 is BUSY, a DATA read gives the reply).
pub fn xfer(b: u32) -> u32 {
    w(SPI, b);
    while r(SPI + 4) & 1 != 0 {}
    r(SPI) & 0xFF
}

#[repr(C)]
pub struct RvApi {
    pub putc: extern "C" fn(u8),
    pub puts: extern "C" fn(*const u8),
    pub time_us: extern "C" fn() -> u32,
    pub dma_copy: extern "C" fn(*mut u8, *const u8, u32) -> i32,
    pub dma_zero: extern "C" fn(*mut u8, u32) -> i32,
    pub ovl_next: extern "C" fn(u32),
    pub dir_ent: extern "C" fn(u32) -> *const u32,
}

#[panic_handler]
fn panic(_: &core::panic::PanicInfo) -> ! {
    loop {}
}
