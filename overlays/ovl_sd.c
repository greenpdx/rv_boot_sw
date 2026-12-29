/* ovl_sd.c  overlay 3: an SD card in SPI mode on the IO SPI port.
 * The chip select is GPIO pin 4 (layout.h); the RV_SPI divider resets
 * to 400 kHz, the speed SD init asks for. The init is the standard SPI
 * mode entry: 80 clocks with CS high, CMD0, CMD8, then ACMD41 until the
 * card leaves idle. Data then moves at 25 MHz, and never through the
 * CPU: one DMA SPI_MEM transfer clocks FILL 0xFF out while the card's
 * 512 block bytes land in the overlay scratch in data RAM, the DMA's
 * CRC-16 engine summing them on the way. SD data blocks carry the same
 * CRC-16 polynomial the engine computes, only seeded with 0 instead of
 * 0xFFFF, so seeding the CRC register with 0 makes the card's own
 * trailing CRC directly comparable: the hardware checks the block. */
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

#define LBA 9u                               /* the block this test reads */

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
    volatile uint8_t *buf = (volatile uint8_t *)OVL_SCRATCH;
    uint32_t i, s;
    int bad = 0;

    /* wake: at least 74 clocks with CS high, at the 400 kHz reset DIV */
    GPIO_SET = PIN_SD_CS;
    for (i = 0; i < 10; i++)
        xfer(0xFFu);

    GPIO_CLR = PIN_SD_CS;
    if (sd_cmd(0, 0, 0x95u) != 0x01u)        /* GO_IDLE_STATE */
        bad = 1;
    if (sd_cmd(8, 0x1AAu, 0x87u) != 0x01u)   /* SEND_IF_COND, 2.7-3.6 V */
        bad = 1;
    xfer(0xFFu); xfer(0xFFu);                /* the R7 echo */
    if ((xfer(0xFFu) & 0x0Fu) != 0x01u || xfer(0xFFu) != 0xAAu)
        bad = 1;
    for (i = 0; i < 100; i++) {              /* ACMD41 until out of idle */
        sd_cmd(55, 0, 1);
        if (sd_cmd(41, 1u << 30, 1) == 0)    /* HCS: block addressing */
            break;
    }
    if (i == 100)
        bad = 1;

    SPI_DIV = 3;                             /* init done: 25 MHz */

    if (sd_cmd(17, LBA, 1) != 0)             /* READ_SINGLE_BLOCK */
        bad = 1;
    for (i = 0; i < 100 && xfer(0xFFu) != 0xFEu; i++) ;  /* data token */
    if (i == 100)
        bad = 1;

    /* the block itself: hardware end to end */
    DMA_DST  = (uint32_t)buf;
    DMA_LEN  = 512;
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
    if (buf[0] != (uint8_t)LBA || buf[511] != (uint8_t)(LBA ^ 255u))
        bad = 1;

    api->ovl_next(4);                        /* the accelerometer overlay */
    api->puts(bad ? "ovl3: fail\r\n" : "ovl3: sd ok\r\n");
    return bad;
}
