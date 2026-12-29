//! The RV_Boot resident (monitor + os) ported 1:1 to no_std Rust: an
//! alternate build of the same plan as monitor/monitor.c and os/os.c.
//! Same linker script, same overlay ABI (the repr(C) function pointer
//! table, so the C overlays run unchanged), raw pointer register
//! access, no core::fmt, no reachable panics. 844 bytes of text to the
//! C build's 944 (848 with LTO); it passes the same board test.
//! `make rust-test` from the repo root builds and proves it.
#![no_std]
#![no_main]

use core::arch::global_asm;
use core::ptr::{null, read_volatile, write_volatile};

/* start.S, ported: stack, trap vector, gp, call main. A trap parks with
   0xE0 | mcause on GPIO OUT [15:8]. No .bss clear: every static is
   written before it is read. */
global_asm!(
    r#"
    .section .text.start, "ax"
    .globl _start
_start:
    li      sp, 0x10800
    la      t0, trap_vec
    csrw    mtvec, t0
    csrw    mstatus, zero
    csrw    mie, zero
    .option push
    .option norelax
    la      gp, __global_pointer$
    .option pop
    call    rust_main
1:  wfi
    j       1b

    .balign 4
trap_vec:
    csrr    t0, mcause
    andi    t0, t0, 0xF
    ori     t0, t0, 0xE0
    slli    t0, t0, 8
    li      t1, 0x10000000
    sw      t0, 0(t1)
4:  wfi
    j       4b
"#
);

const GPIO: u32 = 0x1000_0000;
const UART0: u32 = 0x1000_1000;
const DMA: u32 = 0x1000_4000;
const MTIME_LO: u32 = 0x0200_BFF8;

const OVL_BASE: u32 = 0x400;
const OVL_MAX: u32 = 0x400;
const CODE_BYTES: u32 = 0x800;
const FLASH_DIR: u32 = 0x0800;
const DIR_MAGIC: u32 = 0x564F_5652;
const N_OVL_MAX: u32 = 6;

const DMA_START: u32 = 0x8000_0000;
const DMA_CRC_ON: u32 = 0x10;
const DMA_COPY: u32 = 1;
const DMA_FLASH_RD: u32 = 2;
const DMA_ZERO: u32 = 9;

const ERR_MARK: u32 = 0x8000;
const ERR_DIR: i32 = 0x11;
const ERR_OVL: i32 = 0x12;
const ERR_CRC: i32 = 0x13;

const HB_US: u32 = 20;

#[inline(always)]
fn w(a: u32, v: u32) {
    unsafe { write_volatile(a as *mut u32, v) }
}
#[inline(always)]
fn r(a: u32) -> u32 {
    unsafe { read_volatile(a as *const u32) }
}

/* ---- the monitor: resident services ---- */

extern "C" fn putc(c: u8) {
    while r(UART0 + 4) & 1 != 0 {} /* TX full */
    w(UART0, c as u32);
}

extern "C" fn puts(mut s: *const u8) {
    unsafe {
        while *s != 0 {
            putc(*s);
            s = s.add(1);
        }
    }
}

extern "C" fn time_us() -> u32 {
    r(MTIME_LO)
}

fn dma_run(src: u32, dst: u32, len: u32, ctrl: u32) -> i32 {
    w(DMA, src);
    w(DMA + 0x04, dst);
    w(DMA + 0x08, len);
    w(DMA + 0x14, 0xFFFF);
    w(DMA + 0x0C, DMA_START | ctrl);
    let mut s = r(DMA + 0x10);
    while s & 1 != 0 {
        s = r(DMA + 0x10);
    }
    w(DMA + 0x10, 6); /* clear DONE and ERROR */
    if s & 4 != 0 {
        ((s >> 4) & 15) as i32
    } else {
        0
    }
}

extern "C" fn dma_copy(dst: *mut u8, src: *const u8, len: u32) -> i32 {
    dma_run(src as u32, dst as u32, len, DMA_COPY)
}

extern "C" fn dma_zero(dst: *mut u8, len: u32) -> i32 {
    dma_run(0, dst as u32, len, DMA_ZERO)
}

static mut G_NEXT: u32 = 0;

extern "C" fn ovl_next(idx: u32) {
    unsafe { G_NEXT = idx + 1 }
}

/* ---- the overlay directory ---- */

#[repr(C)]
struct Dir {
    magic: u32,
    count: u32,
    e: [[u32; 4]; N_OVL_MAX as usize],
}
static mut DIR: Dir = Dir {
    magic: 0,
    count: 0,
    e: [[0; 4]; N_OVL_MAX as usize],
};

extern "C" fn dir_ent(idx: u32) -> *const u32 {
    unsafe {
        if idx < (*&raw const DIR).count {
            (&raw const DIR.e).cast::<u32>().add(idx as usize * 4)
        } else {
            null()
        }
    }
}

#[repr(C)]
struct RvApi {
    putc: extern "C" fn(u8),
    puts: extern "C" fn(*const u8),
    time_us: extern "C" fn() -> u32,
    dma_copy: extern "C" fn(*mut u8, *const u8, u32) -> i32,
    dma_zero: extern "C" fn(*mut u8, u32) -> i32,
    ovl_next: extern "C" fn(u32),
    dir_ent: extern "C" fn(u32) -> *const u32,
}

static API: RvApi = RvApi {
    putc,
    puts,
    time_us,
    dma_copy,
    dma_zero,
    ovl_next,
    dir_ent,
};

/* ---- the boot check ---- */

fn boot_check() -> i32 {
    let rc = dma_run(0, 0, CODE_BYTES - 4, DMA_FLASH_RD | DMA_CRC_ON);
    if rc != 0 {
        return rc;
    }
    let crc_word = r(CODE_BYTES - 4);
    if r(DMA + 0x14) & 0xFFFF != crc_word {
        return ERR_CRC;
    }
    0
}

/* ---- the overlay loader ---- */

fn dir_load() -> i32 {
    let rc = dma_run(
        FLASH_DIR,
        &raw mut DIR as u32,
        core::mem::size_of::<Dir>() as u32,
        DMA_FLASH_RD,
    );
    if rc != 0 {
        return rc;
    }
    unsafe {
        if (*&raw const DIR).magic != DIR_MAGIC || (*&raw const DIR).count > N_OVL_MAX {
            return ERR_DIR;
        }
    }
    0
}

fn ovl_run(idx: u32) -> i32 {
    let e = dir_ent(idx);
    if e.is_null() {
        return ERR_OVL;
    }
    let (off, len, crc) = unsafe { (*e, *e.add(1), *e.add(2)) };
    if len.wrapping_sub(4) > OVL_MAX - 4 || len & 3 != 0 {
        return ERR_OVL;
    }
    let rc = dma_run(off, OVL_BASE, len, DMA_FLASH_RD | DMA_CRC_ON);
    if rc != 0 {
        return rc;
    }
    if r(DMA + 0x14) & 0xFFFF != crc {
        return ERR_CRC;
    }
    let entry: extern "C" fn(*const RvApi) -> i32 =
        unsafe { core::mem::transmute(OVL_BASE as usize) };
    entry(&API)
}

/* ---- the os: a cooperative scheduler in one loop ---- */

#[no_mangle]
extern "C" fn rust_main() -> ! {
    w(GPIO, 0x30); /* chip selects high */
    w(GPIO + 0x10, 0x33); /* 0 and 1, and the selects */

    puts(b"monitor+os\r\n\0".as_ptr());

    let mut rc = boot_check();
    if rc == 0 {
        rc = dir_load();
    }
    if rc != 0 {
        w(GPIO, ERR_MARK | (rc as u32) << 8);
        loop {}
    }

    unsafe { G_NEXT = 1 } /* overlay 0 first */
    let mut hb_due = time_us().wrapping_add(HB_US);
    let mut idle_said = false;

    loop {
        if time_us().wrapping_sub(hb_due) as i32 >= 0 {
            hb_due = hb_due.wrapping_add(HB_US);
            w(GPIO + 0x0C, 1); /* TOGGLE pin 0 */
        }
        let next = unsafe { G_NEXT };
        if next != 0 {
            unsafe { G_NEXT = 0 }
            let rc = ovl_run(next - 1);
            if rc != 0 {
                w(GPIO + 0x04, ERR_MARK | (rc as u32) << 8);
            }
        } else if !idle_said {
            idle_said = true;
            puts(b"os: idle\r\n\0".as_ptr());
        }
    }
}

#[panic_handler]
fn panic(_: &core::panic::PanicInfo) -> ! {
    loop {}
}
