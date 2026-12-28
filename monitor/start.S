/* start.S  entry of the resident image. The SPI loader has already put
 * these 2 KB into the code SRAM; the core starts at 0. Set up the stack,
 * the trap vector and gp, clear .bss, run main. A trap parks the chip
 * with 0xE0 | mcause on GPIO OUT [15:8], the same idea as the big chip's
 * monitor status codes: a watchdog or the debugger gets it out. */
#include "layout.h"

    .section .text.start, "ax"
    .globl _start
_start:
    li      sp, STACK_TOP
    la      t0, trap_vec
    csrw    mtvec, t0
    csrw    mstatus, zero
    csrw    mie, zero
    .option push
    .option norelax
    la      gp, __global_pointer$
    .option pop
    /* no .bss clear: every resident static is written before it is read
       (dir whole by the DMA in dir_load, g_next in main) */
    call    main
1:  wfi                             /* main never returns; just in case */
    j       1b

    .balign 4
trap_vec:
    csrr    t0, mcause
    andi    t0, t0, 0xF
    ori     t0, t0, TRAP_CODE
    slli    t0, t0, 8
    li      t1, GPIO_BASE
    sw      t0, 0(t1)               /* OUT [15:8] = 0xE0 | cause, parked */
4:  wfi
    j       4b
