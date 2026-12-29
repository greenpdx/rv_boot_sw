/* layout.h  the RV_Boot memory and flash plan, shared by the resident
 * image (monitor + os), the overlays and tools/mk_boot_flash.py.
 *
 * Code SRAM 0x0000_0000, 2 KB. The SPI loader fills all of it from the
 * first 2 KB of the flash at power-up; only the reset pin loads again.
 *   0x000 to 0x3FF  the resident image: monitor (traps, console, DMA,
 *                   the overlay loader) and the os (the scheduler).
 *                   monitor/link.ld holds it to this kilobyte.
 *   0x400 to 0x7FF  the overlay area, 1 KB. The monitor loads an
 *                   overlay here with DMA channel 0 (FLASH_RD, CRC on)
 *                   and compares the DMA's CRC-16 with the directory's.
 *                   The DMA write snoops the fetch pipeline (i_Code_Snoop),
 *                   so the core never runs stale overlay bytes.
 * Data SRAM 0x0001_0000, 2 KB
 *   0x1_0000 to 0x1_02FF  resident .bss (the resident has no .data:
 *                         monitor/link.ld refuses one)
 *   0x1_0300 to 0x1_04FF  overlay scratch, 512 bytes - a whole SD card
 *                         block fits. An overlay owns it while it runs;
 *                         overlays carry no .data or .bss of their own
 *                         (overlays/link.ld refuses them).
 *   0x1_0500 to 0x1_07FF  the stack, 768 bytes, grows down from 0x1_0800
 * Flash (the simulated RV_SPI_FLASH is 64 KB)
 *   0x0000  the resident image, 2,048 bytes, what RV_SPI_LOADER loads.
 *           Its last word (code address 0x7FC) is the CRC-16 of its
 *           first 2,044 bytes: the loader checks nothing, so the monitor
 *           re-reads these bytes by DMA onto the same address, CRC on,
 *           and compares (boot_check). The rewrite is of identical
 *           bytes, so the running code never changes under the core.
 *           The word sits in the overlay area, which is fine: it is
 *           only read during boot_check, before any overlay loads.
 *   0x0800  overlay directory: magic "RVOV", count, then for each overlay
 *           {flash offset, length, CRC-16, id}, four words each
 *   0x0900  the overlay images, word aligned, CRC-16/CCITT-FALSE each
 *           (the polynomial RV_DMA computes in hardware)
 * There is no update path in this plan: nothing writes or erases flash,
 * the DMA's FLASH_PG and ERASE modes stay unused.
 *
 * An overlay is position-dependent code linked at OVL_BASE. Its entry is
 * its first instruction: int ovl_main(const struct rv_api *api). It
 * returns 0 for good. It may ask for the next overlay with
 * api->ovl_next(idx) and it runs after this one returns.
 *
 * Errors are codes on GPIO, never text. On OUT [15:8], with bit 15 set:
 *   boot or overlay trouble, ERR_MARK | code << 8, the code one of
 *   1 to 15 (a DMA error code), ERR_DIR, ERR_OVL, ERR_CRC, or an
 *   overlay's own nonzero return. Fatal before the first overlay
 *   (written to OUT, then parked), noted and survived after (set into
 *   OUT, so the heartbeat goes on).
 *   A trap parks with TRAP_CODE | mcause's low bits on OUT [15:8]. */
#ifndef LAYOUT_H
#define LAYOUT_H

#define RESIDENT_MAX   0x400u              /* monitor + os, 1 KB */
#define OVL_BASE       0x00000400u
#define OVL_MAX        0x400u              /* an overlay, 1 KB */
#define CODE_BYTES     0x800u

#define DATA_BASE      0x00010000u
#define RES_BSS_MAX    0x300u
#define OVL_SCRATCH    0x00010300u
#define OVL_SCRATCH_SZ 0x200u
#define STACK_TOP      0x00010800u

/* The recording, overlays 5..7's contract in the scratch area: only one
   overlay is in memory at a time, so a pipeline hands data on in RAM
   (and, between ovl6 and ovl7, on the SD card at REC_LBA). */
#define REC_CNT        OVL_SCRATCH          /* word: samples recorded */
#define REC_DATA       (OVL_SCRATCH + 4u)   /* 9 bytes a sample */
#define REC_LBA        10u                  /* the block ovl6 writes */

#define FLASH_DIR      0x0800u             /* overlay directory in flash */
#define FLASH_OVL      0x0900u             /* first overlay image */
#define DIR_MAGIC      0x564F5652u         /* the bytes "RVOV" */
#define N_OVL_MAX      8u

/* devices */
#define GPIO_BASE      0x10000000u  /* OUT +0x00 SET +0x04 CLEAR +0x08
                                       TOGGLE +0x0C DIR +0x10 IN +0x14 */
#define UART0_BASE     0x10001000u  /* DATA +0x00 STATUS +0x04 (0 TX full,
                                       read DATA: [7:0] byte, [31] empty) */
#define UART1_BASE     0x10002000u
#define SPI_BASE       0x10003000u  /* the IO SPI (not the flash): DATA
                                       +0x00 (write starts a byte), STATUS
                                       +0x04 (0 BUSY 1 DONE), CTRL +0x08
                                       (0 CPHA 1 CPOL), DIV +0x0C. Resets
                                       to 400 kHz for SD card init. Chip
                                       selects are GPIO pins (below). */
#define DMA_BASE       0x10004000u  /* CH0 SRC +0x00 DST +0x04 LEN +0x08
                                       CTRL +0x0C STATUS +0x10 CRC +0x14
                                       LEFT +0x18 CNT +0x1C; CH1 at +0x20 */
#define IRQ_BASE       0x10006000u /* PENDING +0x00 ENABLE +0x04; the DMA
                                       is line 4. mie.MEIE + wfi sleeps on
                                       it with no trap handler: WFI wakes
                                       on pending while mstatus.MIE is 0 */
#define IRQ_LINE_DMA   (1u << 4)
#define WDT_BASE       0x10007000u
#define MTIME_LO       0x0200BFF8u  /* 1 MHz with the chip's P_TIMER_DIV */

/* DMA CTRL */
#define DMA_START      0x80000000u
#define DMA_CRC_ON     0x10u
#define DMA_IRQ_ON     0x20u
#define DMA_TRG        0x40u        /* each burst waits for the trigger pin */
#define DMA_BURST      0x80u        /* SPI_MEM as CNT framed bursts: CS
                                       forced low, CMD out, LEN bytes in */
#define DMA_FILL(b)    ((uint32_t)(b) << 8) /* the byte MEM_SPI's reads
                                       drop and SPI_MEM clocks out. A CTRL
                                       write always sets it: 0 if unsaid. */
#define DMA_CMD(b)     ((uint32_t)(b) << 16) /* the byte a burst leads with */
#define DMA_COPY       1u
#define DMA_FLASH_RD   2u
#define DMA_MEM_SPI    6u           /* memory out the IO SPI */
#define DMA_SPI_MEM    7u           /* FILL out the IO SPI, reads to memory */
#define DMA_ZERO       9u
/* DMA STATUS: 0 BUSY, 1 DONE, 2 ERROR, [7:4] error code */

/* GPIO pins: 0 the os heartbeat, 1 overlay 1's blip, and the IO SPI
   chip selects, active low, held high from boot. The chip's DMA forces
   pin 5 low during a burst (P_DMA_CS_PIN) and takes pin 6, the
   ADXL355's DRDY, as the burst trigger (P_DMA_TRIG_PIN). */
#define PIN_SD_CS      (1u << 4)
#define PIN_ACC_CS     (1u << 5)
#define PIN_ACC_DRDY   (1u << 6)    /* input: the burst trigger */
#define GPIO_DIR_BITS  0x33u

/* error codes on GPIO OUT (see the plan above) */
#define ERR_MARK       0x8000u
#define ERR_DIR        0x11               /* directory magic or count */
#define ERR_OVL        0x12               /* overlay index or length */
#define ERR_CRC        0x13               /* boot or overlay CRC mismatch */
#define TRAP_CODE      0xE0u              /* | mcause, on OUT [15:8] */

#ifndef __ASSEMBLER__
#include <stdint.h>

/* The monitor's services, handed to an overlay's entry as a pointer.
   dma_copy and dma_zero need word aligned addresses and lengths.
   dir_ent gives a read-only view of overlay idx's directory entry,
   {flash offset, length, CRC-16, id}, or 0 when there is none. */
struct rv_api {
    void     (*putc)(char c);
    void     (*puts)(const char *s);
    uint32_t (*time_us)(void);
    int      (*dma_copy)(void *dst, const void *src, uint32_t len);
    int      (*dma_zero)(void *dst, uint32_t len);
    void     (*ovl_next)(uint32_t idx);    /* run overlay idx after this one */
    const uint32_t *(*dir_ent)(uint32_t idx);
};

typedef int (*ovl_entry_t)(const struct rv_api *api);
#endif
#endif
