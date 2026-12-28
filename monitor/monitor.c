/* monitor.c  the resident services: UART0 console, mtime, the DMA
 * driver, and the overlay loader. Every byte that comes off the flash
 * after boot comes through the DMA (mode FLASH_RD), never the CPU, and
 * the DMA's own CRC-16 checks each overlay against the directory. */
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

void uart_putx(uint32_t v)
{
    for (int i = 28; i >= 0; i -= 4) {
        uint32_t d = (v >> i) & 15u;
        uart_putc((char)(d < 10 ? '0' + d : 'a' + d - 10));
    }
}

static int uart_getc(void)
{
    uint32_t v = UART_DATA;                  /* the read pops RX */
    return (v & 0x80000000u) ? -1 : (int)(v & 0xFFu);
}

uint32_t time_us(void)
{
    return REG(MTIME_LO);
}

static void sleep_us(uint32_t us)
{
    uint32_t t0 = time_us();
    while (time_us() - t0 < us) ;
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

static uint32_t dir_len(uint32_t idx);
static uint32_t dir_crc(uint32_t idx);

const struct rv_api API = {
    uart_putc, uart_puts, uart_putx, uart_getc,
    time_us, sleep_us, dma_copy, dma_zero, ovl_next,
    dir_len, dir_crc,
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
        return 0x20 | rc;
    /* the CRC word at code 0x7FC; the empty asm keeps the compiler from
       seeing a constant address near zero and warning about it */
    volatile uint32_t *crc_word;
    __asm__ ("" : "=r"(crc_word) : "0"(CODE_BYTES - 4));
    if ((DMA_CRC & 0xFFFFu) != *crc_word)
        return 0x400;
    return 0;
}

/* ---- the overlay directory and loader ---- */

struct dir_ent { uint32_t off, len, crc, id; };
static struct {
    uint32_t magic, count;
    struct dir_ent e[N_OVL_MAX];
} dir;

static uint32_t dir_len(uint32_t idx)
{
    return idx < dir.count ? dir.e[idx].len : 0;
}

static uint32_t dir_crc(uint32_t idx)
{
    return idx < dir.count ? dir.e[idx].crc : 0;
}

int dir_load(void)
{
    int rc = dma_run(FLASH_DIR, (uint32_t)&dir, sizeof dir, DMA_FLASH_RD);
    if (rc)
        return 0x20 | rc;
    if (dir.magic != DIR_MAGIC)
        return 0x100;
    if (dir.count > N_OVL_MAX)
        return 0x101;
    return 0;
}

int ovl_run(uint32_t idx)
{
    if (idx >= dir.count)
        return 0x102;
    const struct dir_ent *e = &dir.e[idx];
    if (e->len > OVL_MAX || (e->len & 3u) || e->len == 0)
        return 0x103;
    int rc = dma_run(e->off, OVL_BASE, e->len, DMA_FLASH_RD | DMA_CRC_ON);
    if (rc)
        return 0x20 | rc;
    if ((DMA_CRC & 0xFFFFu) != e->crc)
        return 0x300;
    return ((ovl_entry_t)OVL_BASE)(&API);
}
