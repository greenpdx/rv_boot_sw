/* ovl_sdwr.c  overlay 6, the recorder pipeline's second stage: park the
 * recording on the SD card. The card was initialized by ovl_sd, so this
 * is one CMD24 (WRITE_BLOCK) at REC_LBA, and the block itself - the
 * whole scratch area, REC_CNT then the samples, 512 bytes - goes out by
 * one DMA MEM_SPI transfer: memory bytes clock out the IO SPI, nothing
 * passes through the CPU, and the DMA's CRC-16 engine sums them on the
 * way. SD write blocks carry the same polynomial seeded with 0, so the
 * engine's sum, seeded 0, IS the CRC the card wants: the hardware
 * computes the write CRC too. Then the data response token is checked
 * (xxx00101 = accepted) and the busy bytes are waited out. The scratch
 * is left untouched; ovl_ship reads the block back and ships it. */
#include "layout.h"

#define REG(a)    (*(volatile uint32_t *)(a))
#define SPI_DATA  REG(SPI_BASE + 0x00)
#define SPI_STAT  REG(SPI_BASE + 0x04)
#define SPI_DIV   REG(SPI_BASE + 0x0C)
#define GPIO_SET  REG(GPIO_BASE + 0x04)
#define GPIO_CLR  REG(GPIO_BASE + 0x08)
#define DMA_SRC   REG(DMA_BASE + 0x00)
#define DMA_LEN   REG(DMA_BASE + 0x08)
#define DMA_CTRL  REG(DMA_BASE + 0x0C)
#define DMA_STAT  REG(DMA_BASE + 0x10)
#define DMA_CRC   REG(DMA_BASE + 0x14)

static uint32_t xfer(uint32_t b)
{
    SPI_DATA = b;
    while (SPI_STAT & 1u) ;                  /* BUSY */
    return SPI_DATA & 0xFFu;
}

/* Send a command frame, return R1 (0xFF when the card never answered).
   The leading 0xFF gives the card a byte of air after the last reply. */
static uint32_t sd_cmd(uint32_t cmd, uint32_t arg, uint32_t crc)
{
    uint32_t r = 0xFFu;
    xfer(0xFFu);
    xfer(0x40u | cmd);
    xfer(arg >> 24); xfer(arg >> 16); xfer(arg >> 8); xfer(arg);
    xfer(crc);
    for (uint32_t i = 0; i < 8 && ((r = xfer(0xFFu)) & 0x80u); i++) ;
    return r;
}

__attribute__((section(".text.entry")))
int ovl_main(const struct rv_api *api)
{
    uint32_t i, s, crc;
    int bad = 0;

    SPI_DIV = 3;                             /* back to the card's 25 MHz */
    GPIO_CLR = PIN_SD_CS;

    if (sd_cmd(24, REC_LBA, 1) != 0)         /* WRITE_BLOCK */
        bad = 1;
    xfer(0xFFu);                             /* a byte of air */
    xfer(0xFEu);                             /* the data token */

    /* the block itself: hardware end to end, CRC included */
    DMA_SRC  = OVL_SCRATCH;
    DMA_LEN  = OVL_SCRATCH_SZ;
    DMA_CRC  = 0;                            /* SD data CRC-16 seeds at 0 */
    DMA_CTRL = DMA_START | DMA_CRC_ON | DMA_MEM_SPI;
    while ((s = DMA_STAT) & 1u) ;
    DMA_STAT = 6u;
    if (s & 4u)
        bad = 1;

    crc = DMA_CRC & 0xFFFFu;                 /* the engine's sum IS the CRC */
    xfer(crc >> 8);
    xfer(crc);

    if ((xfer(0xFFu) & 0x1Fu) != 0x05u)      /* data response: accepted */
        bad = 1;
    for (i = 0; i < 100 && xfer(0xFFu) != 0xFFu; i++) ;  /* busy */
    if (i == 100)
        bad = 1;

    GPIO_SET = PIN_SD_CS;
    xfer(0xFFu);                             /* release clocks */

    api->ovl_next(7);                        /* ship it out the UART */
    api->puts(bad ? "ovl6: fail\r\n" : "ovl6: wr ok\r\n");
    return bad;
}
