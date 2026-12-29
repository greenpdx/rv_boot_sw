/* ovl_ship.c  overlay 7, the recorder pipeline's last stage: ship the
 * recording out the UART. It does not trust RAM - it reads the block
 * back from the SD card (CMD17 at REC_LBA, one DMA SPI_MEM transfer
 * over the scratch area, the DMA's CRC-16 engine checking the card's
 * trailing CRC) so what goes out the UART is what actually landed on
 * the card: recorded by DMA, written by DMA, read back by DMA, and only
 * now, at the very end, does the CPU touch the bytes to turn them into
 * hex, one sample a line. One overlay in memory at a time: the recorder
 * (ovl_shake), the writer (ovl_sdwr) and this shipper share the 1 KB
 * overlay area in turn, handing the data on in the scratch area and on
 * the card. */
#include "layout.h"

#define REG(a)    (*(volatile uint32_t *)(a))
#define SPI_DATA  REG(SPI_BASE + 0x00)
#define SPI_STAT  REG(SPI_BASE + 0x04)
#define SPI_DIV   REG(SPI_BASE + 0x0C)
#define GPIO_SET  REG(GPIO_BASE + 0x04)
#define GPIO_CLR  REG(GPIO_BASE + 0x08)
#define DMA_DST   REG(DMA_BASE + 0x04)
#define DMA_LEN   REG(DMA_BASE + 0x08)
#define DMA_CTRL  REG(DMA_BASE + 0x0C)
#define DMA_STAT  REG(DMA_BASE + 0x10)
#define DMA_CRC   REG(DMA_BASE + 0x14)

#define LOG_MAX  ((OVL_SCRATCH_SZ - 4u) / 9u)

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

static void put_hex(const struct rv_api *api, uint32_t b)
{
    uint32_t n;
    n = b >> 4;  api->putc((char)(n < 10 ? '0' + n : 'a' + n - 10));
    n = b & 15u; api->putc((char)(n < 10 ? '0' + n : 'a' + n - 10));
}

__attribute__((section(".text.entry")))
int ovl_main(const struct rv_api *api)
{
    const volatile uint8_t *log = (const volatile uint8_t *)REC_DATA;
    uint32_t i, j, s, n;
    int bad = 0;

    SPI_DIV = 3;                             /* the card's 25 MHz */
    GPIO_CLR = PIN_SD_CS;

    if (sd_cmd(17, REC_LBA, 1) != 0)         /* READ_SINGLE_BLOCK */
        bad = 1;
    for (i = 0; i < 100 && xfer(0xFFu) != 0xFEu; i++) ;  /* data token */
    if (i == 100)
        bad = 1;

    DMA_DST  = OVL_SCRATCH;                  /* back over the scratch */
    DMA_LEN  = OVL_SCRATCH_SZ;
    DMA_CRC  = 0;                            /* SD data CRC-16 seeds at 0 */
    DMA_CTRL = DMA_START | DMA_FILL(0xFF) | DMA_CRC_ON | DMA_SPI_MEM;
    while ((s = DMA_STAT) & 1u) ;
    DMA_STAT = 6u;
    if (s & 4u)
        bad = 1;

    uint32_t crc = xfer(0xFFu) << 8;         /* the card's CRC, high first */
    crc |= xfer(0xFFu);
    GPIO_SET = PIN_SD_CS;
    xfer(0xFFu);                             /* release clocks */
    if ((DMA_CRC & 0xFFFFu) != crc)
        bad = 1;

    n = *(volatile uint32_t *)REC_CNT;       /* as read back from the card */
    if (n == 0 || n > LOG_MAX) {
        n = 0;
        bad = 1;
    }
    for (i = 0; i < n; i++) {                /* the full recording */
        for (j = 0; j < 9; j++)
            put_hex(api, log[i * 9u + j]);
        api->puts("\r\n");
    }

    api->puts(bad ? "ovl7: fail\r\n" : "ovl7: ship ok\r\n");
    return bad;
}
