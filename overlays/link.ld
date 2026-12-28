/* link.ld  an overlay: code and rodata only, linked at the overlay area
   (include/layout.h). Its entry is its first instruction, so ovl_main
   goes in .text.entry. No .data or .bss: an overlay owns the scratch
   area at OVL_SCRATCH and the stack, nothing is loaded or zeroed for it. */
OUTPUT_ARCH(riscv)
ENTRY(ovl_main)

MEMORY
{
    OVL (rx) : ORIGIN = 0x00000500, LENGTH = 0x300
}

SECTIONS
{
    .text : {
        KEEP(*(.text.entry))
        *(.text .text.*)
        *(.rodata .rodata.* .srodata .srodata.*)
        . = ALIGN(4);
    } > OVL

    .databss : {
        *(.sdata .sdata.* .data .data.*)
        *(.sbss .sbss.* .bss .bss.* COMMON)
    } > OVL

    /DISCARD/ : { *(.riscv.attributes) *(.comment) *(.eh_frame) }
}

ASSERT(SIZEOF(.databss) == 0, "an overlay must have no .data or .bss: use the scratch area and the stack")
ASSERT(ovl_main == ORIGIN(OVL), "ovl_main must be the overlay's first instruction")
ASSERT(SIZEOF(.text) <= LENGTH(OVL), "the overlay does not fit its area")
