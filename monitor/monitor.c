/* monitor.c  the resident services: UART0 console, mtime, the DMA
 * driver, and the overlay loader. Every byte that comes off the flash
 * after boot comes through the DMA (mode FLASH_RD), never the CPU, and
 * the DMA's own CRC-16 checks each overlay against the directory.
 * Errors are codes on GPIO, not text (layout.h): the resident fits a
 * kilobyte by saying nothing it does not have to. */
#include "resident.h"

#define REG(a)    (*(volatile uint32_t *)(a))
#define UART_DATA REG(UART0_BASE + 0x00)
#define UART_STAT REG(UART0_BASE + 0x04)
#define DMA_SRC   REG(DMA_BASE + 0x00)
#define DMA_DST   REG(DMA_BASE + 0x04)
#define DMA_LEN   REG(DMA_BASE + 0x08)
#define DMA_CTRL  REG(DMA_BASE + 0x0C)
#define DMA_STAT  REG(DMA_BASE + 0x10)
#define DMA_CRC   REG(DMA_BASE + 0x14)

void uart_putc(char c)
{
    while (UART_STAT & 1u) ;                 /* TX full */
    UART_DATA = (uint32_t)(uint8_t)c;
}

void uart_puts(const char *s)
{
    while (*s)
        uart_putc(*s++);
}

uint32_t time_us(void)
{
    return REG(MTIME_LO);
}

/* One DMA channel 0 transfer, polled. 0 for good, else the channel's
   error code (1 to 15). CRC stays readable after. */
static int dma_run(uint32_t src, uint32_t dst, uint32_t len, uint32_t ctrl)
{
    uint32_t s;
    DMA_SRC = src;
    DMA_DST = dst;
    DMA_LEN = len;
    DMA_CRC = 0xFFFFu;
    DMA_CTRL = DMA_START | ctrl;
    while ((s = DMA_STAT) & 1u) ;            /* BUSY */
    DMA_STAT = 6u;                           /* clear DONE and ERROR */
    return (s & 4u) ? (int)((s >> 4) & 15u) : 0;
}

static int dma_copy(void *dst, const void *src, uint32_t len)
{
    return dma_run((uint32_t)src, (uint32_t)dst, len, DMA_COPY);
}

static int dma_zero(void *dst, uint32_t len)
{
    return dma_run(0, (uint32_t)dst, len, DMA_ZERO);
}

uint32_t g_next;

static void ovl_next(uint32_t idx)
{
    g_next = idx + 1u;
}

/* ---- the overlay directory ---- */

struct dir_ent { uint32_t off, len, crc, id; };
static struct {
    uint32_t magic, count;
    struct dir_ent e[N_OVL_MAX];
} dir;

static const uint32_t *dir_ent(uint32_t idx)
{
    return idx < dir.count ? &dir.e[idx].off : 0;
}

const struct rv_api API = {
    uart_putc, uart_puts, time_us,
    dma_copy, dma_zero, ovl_next, dir_ent,
};

/* ---- the boot check ---- */

/* The SPI loader checked nothing. Read the same first 2 KB of the flash
   again with the DMA, onto the same address: every byte written is the
   byte already there (the snoop refetch sees identical code), and the
   DMA's CRC sums the whole image on the way. The image's last word holds
   the CRC-16 of its first 2,044 bytes (tools/mk_boot_flash.py put it
   there), so the plain boot becomes a checked one. */
int boot_check(void)
{
    int rc = dma_run(0, 0, CODE_BYTES - 4, DMA_FLASH_RD | DMA_CRC_ON);
    if (rc)
        return rc;
    /* the CRC word at code 0x7FC; the empty asm keeps the compiler from
       seeing a constant address near zero and warning about it */
    volatile uint32_t *crc_word;
    __asm__ ("" : "=r"(crc_word) : "0"(CODE_BYTES - 4));
    if ((DMA_CRC & 0xFFFFu) != *crc_word)
        return ERR_CRC;
    return 0;
}

/* ---- the overlay loader ---- */

int dir_load(void)
{
    int rc = dma_run(FLASH_DIR, (uint32_t)&dir, sizeof dir, DMA_FLASH_RD);
    if (rc)
        return rc;
    if (dir.magic != DIR_MAGIC || dir.count > N_OVL_MAX)
        return ERR_DIR;
    return 0;
}

int ovl_run(uint32_t idx)
{
    const uint32_t *e = dir_ent(idx);
    if (!e || e[1] - 4u > OVL_MAX - 4u || (e[1] & 3u))
        return ERR_OVL;
    int rc = dma_run(e[0], OVL_BASE, e[1], DMA_FLASH_RD | DMA_CRC_ON);
    if (rc)
        return rc;
    if ((DMA_CRC & 0xFFFFu) != e[2])
        return ERR_CRC;
    return ((ovl_entry_t)OVL_BASE)(&API);
}
