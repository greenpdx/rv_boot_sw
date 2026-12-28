/* link.ld  the resident image (monitor + os): code and rodata in the
   first 1,280 bytes of the code SRAM (the overlay area starts at 0x500,
   include/layout.h), .bss in the first 768 bytes of the data SRAM. No
   .data: the loader copies nothing, so initialized statics are refused
   here. The stack grows down from 0x1_0800 (start.S). */
OUTPUT_ARCH(riscv)
ENTRY(_start)

MEMORY
{
    CODE (rx) : ORIGIN = 0x00000000, LENGTH = 0x500
    DATA (rw) : ORIGIN = 0x00010000, LENGTH = 0x300
}

SECTIONS
{
    .text : {
        KEEP(*(.text.start))
        *(.text .text.*)
        *(.rodata .rodata.* .srodata .srodata.*)
        . = ALIGN(4);
    } > CODE

    .data : {
        *(.sdata .sdata.* .data .data.*)
    } > DATA

    .bss (NOLOAD) : {
        __bss_start = .;
        *(.sbss .sbss.* .bss .bss.* COMMON)
        . = ALIGN(4);
        __bss_end = .;
    } > DATA

    __global_pointer$ = 0x00010400;

    /DISCARD/ : { *(.riscv.attributes) *(.comment) *(.eh_frame) }
}

ASSERT(SIZEOF(.data) == 0, "the resident image must have no .data: make it const, or zero it and set it in main")
