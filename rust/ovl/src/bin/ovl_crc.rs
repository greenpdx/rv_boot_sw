//! Overlay 2: the Xicrc instruction. The chip decodes one custom
//! instruction (rtl/RV_DECODE.v, custom-0):
//!
//!     crc rd, rs1, rs2    rd = CRC-16/CCITT-FALSE in rs1[15:0]
//!                         updated with the byte in rs2[7:0]
//!
//! encoded funct7 0, funct3 0, opcode 0x0B. Two checks: the published
//! check string "123456789" must give 0x29B1, and the overlay sums its
//! own loaded image - this very code, read back from the overlay area -
//! and must get its directory entry's CRC, the value the DMA's CRC
//! engine checked as it loaded it. (ovl_crc.c, in Rust.)
#![no_std]
#![no_main]

use core::arch::asm;
use rv_ovl::{r8, RvApi, OVL_BASE};

const SELF: u32 = 2; /* this overlay's index */

#[inline(always)]
fn crc_byte(crc: u32, b: u32) -> u32 {
    let out;
    unsafe {
        asm!(".insn r 0x0B, 0, 0, {rd}, {rs1}, {rs2}",
             rd = lateout(reg) out, rs1 = in(reg) crc, rs2 = in(reg) b,
             options(pure, nomem, nostack));
    }
    out
}

#[no_mangle]
#[link_section = ".text.entry"]
pub extern "C" fn ovl_main(api: *const RvApi) -> i32 {
    let api = unsafe { &*api };
    let mut bad = false;

    let mut crc = 0xFFFF;
    for b in b"123456789" {
        crc = crc_byte(crc, *b as u32);
    }
    if crc != 0x29B1 {
        bad = true;
    }

    let e = (api.dir_ent)(SELF); /* {off, len, crc, id} */
    if e.is_null() {
        bad = true;
    } else {
        let (len, want) = unsafe { (*e.add(1), *e.add(2)) };
        crc = 0xFFFF;
        for i in 0..len {
            crc = crc_byte(crc, r8(OVL_BASE + i) as u32);
        }
        if crc != want {
            bad = true;
        }
    }

    (api.ovl_next)(3); /* the SD card overlay */
    if bad {
        (api.puts)(b"ovl2: fail\r\n\0".as_ptr());
        return 1;
    }
    (api.puts)(b"ovl2: crc ok\r\n\0".as_ptr());
    0
}
