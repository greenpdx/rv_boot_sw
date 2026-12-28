/* layout.h  the RV_Boot memory and flash plan, shared by the resident
 * image (monitor + os), the overlays and tools/mk_boot_flash.py.
 *
 * Code SRAM 0x0000_0000, 2 KB. The SPI loader fills all of it from the
 * first 2 KB of the flash at power-up; only the reset pin loads again.
 *   0x000 to 0x4FF  the resident image: monitor (traps, console, DMA,
 *                   the overlay loader) and the os (the scheduler).
 *                   monitor/link.ld holds it to these 1,280 bytes.
 *   0x500 to 0x7FF  the overlay area, 768 bytes. The monitor loads an
 *                   overlay here with DMA channel 0 (FLASH_RD, CRC on)
 *                   and compares the DMA's CRC-16 with the directory's.
 *                   The DMA write snoops the fetch pipeline (i_Code_Snoop),
 *                   so the core never runs stale overlay bytes.
 * Data SRAM 0x0001_0000, 2 KB
 *   0x1_0000 to 0x1_02FF  resident .bss (the resident has no .data:
 *                         monitor/link.ld refuses one)
 *   0x1_0300 to 0x1_03FF  overlay scratch, 256 bytes. An overlay owns it
 *                         while it runs; overlays carry no .data or .bss
 *                         of their own (overlays/link.ld refuses them).
 *   0x1_0400 to 0x1_07FF  the stack, 1 KB, grows down from 0x1_0800
 * Flash (the simulated RV_SPI_FLASH is 64 KB)
 *   0x0000  the resident image, 2,048 bytes, what RV_SPI_LOADER loads.
 *           Its last word (code address 0x7FC) is the CRC-16 of its
 *           first 2,044 bytes: the loader checks nothing, so the monitor
 *           re-reads these bytes by DMA onto the same address, CRC on,
 *           and compares (boot_check). The rewrite is of identical
 *           bytes, so the running code never changes under the core.
 *   0x0800  overlay directory: magic "RVOV", count, then for each overlay
 *           {flash offset, length, CRC-16, id}, four words each
 *   0x0900  the overlay images, word aligned, CRC-16/CCITT-FALSE each
 *           (the polynomial RV_DMA computes in hardware)
 * There is no update path in this plan: nothing writes or erases flash,
 * the DMA's FLASH_PG and ERASE modes stay unused.
 *
 * An overlay is position-dependent code linked at OVL_BASE. Its entry is
 * its first instruction: int ovl_main(const struct rv_api *api). It
 * returns 0 for good, anything else is printed as an error. It may ask
 * for the next overlay with api->ovl_next(idx) and it runs after this
 * one returns.
 */
#ifndef LAYOUT_H
#define LAYOUT_H

#define RESIDENT_MAX   0x500u              /* monitor + os, 1,280 bytes */
#define OVL_BASE       0x00000500u
#define OVL_MAX        0x300u              /* an overlay, 768 bytes */
#define CODE_BYTES     0x800u

#define DATA_BASE      0x00010000u
#define RES_BSS_MAX    0x300u
#define OVL_SCRATCH    0x00010300u
#define OVL_SCRATCH_SZ 0x100u
#define STACK_TOP      0x00010800u

#define FLASH_DIR      0x0800u             /* overlay directory in flash */
#define FLASH_OVL      0x0900u             /* first overlay image */
#define DIR_MAGIC      0x564F5652u         /* the bytes "RVOV" */
#define N_OVL_MAX      6u

/* devices */
#define GPIO_BASE      0x10000000u  /* OUT +0x00 SET +0x04 CLEAR +0x08
                                       TOGGLE +0x0C DIR +0x10 IN +0x14 */
#define UART0_BASE     0x10001000u  /* DATA +0x00 STATUS +0x04 (0 TX full,
                                       read DATA: [7:0] byte, [31] empty) */
#define UART1_BASE     0x10002000u
#define SPI_BASE       0x10003000u
#define DMA_BASE       0x10004000u  /* CH0 SRC +0x00 DST +0x04 LEN +0x08
                                       CTRL +0x0C STATUS +0x10 CRC +0x14
                                       LEFT +0x18; CH1 at +0x20 */
#define IRQ_BASE       0x10006000u
#define WDT_BASE       0x10007000u
#define MTIME_LO       0x0200BFF8u  /* 1 MHz with the chip's P_TIMER_DIV */

/* DMA CTRL */
#define DMA_START      0x80000000u
#define DMA_CRC_ON     0x10u
#define DMA_COPY       1u
#define DMA_FLASH_RD   2u
#define DMA_ZERO       9u
/* DMA STATUS: 0 BUSY, 1 DONE, 2 ERROR, [7:4] error code */

/* trap park code on GPIO OUT [15:8]: 0xE0 | mcause low bits */
#define TRAP_CODE      0xE0u

#ifndef __ASSEMBLER__
#include <stdint.h>

/* The monitor's services, handed to an overlay's entry as a pointer.
   dma_copy and dma_zero need word aligned addresses and lengths. */
struct rv_api {
    void     (*putc)(char c);
    void     (*puts)(const char *s);
    void     (*putx)(uint32_t v);          /* 8 hex digits */
    int      (*getc)(void);                /* -1 when RX is empty */
    uint32_t (*time_us)(void);
    void     (*sleep_us)(uint32_t us);
    int      (*dma_copy)(void *dst, const void *src, uint32_t len);
    int      (*dma_zero)(void *dst, uint32_t len);
    void     (*ovl_next)(uint32_t idx);    /* run overlay idx after this one */
    uint32_t (*dir_len)(uint32_t idx);     /* overlay idx's loaded length, 0 if none */
    uint32_t (*dir_crc)(uint32_t idx);     /* and its CRC-16 from the directory */
};

typedef int (*ovl_entry_t)(const struct rv_api *api);
#endif
#endif
