/* ovl_accel.c  overlay 4: an ADXL355 3 axis accelerometer on the IO
 * SPI port, chip select GPIO pin 5 (layout.h). The ADXL355 command byte
 * is address << 1 | R/W (1 = read), and the address steps on every byte
 * after it. Three reads and a write:
 *   - the ID registers 0x00..0x02, which must answer 0xAD, 0x1D, 0xED
 *     (DEVID_AD, DEVID_MST, PARTID - 0xED is 355 in octal);
 *   - POWER_CTL (0x2D) written 0: the part resets into standby and
 *     reads all zero data until measurement mode is on;
 *   - one sample, XDATA3..ZDATA1 (0x08..0x10), nine bytes by DMA
 *     SPI_MEM into the overlay scratch, not through the CPU. Each axis
 *     is 20 bits left justified in 3 bytes, MSB first.
 * The ADXL355 tops out at 10 MHz, so the divider is set for that first.
 * The testbench model answers X +0x01234, Y -256, Z +0x40000. */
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

static uint32_t xfer(uint32_t b)
{
    SPI_DATA = b;
    while (SPI_STAT & 1u) ;                  /* BUSY */
    return SPI_DATA & 0xFFu;
}

/* 3 bytes, 20 bits left justified, MSB first, to a signed sample */
static int32_t axis(const volatile uint8_t *p)
{
    uint32_t v = (uint32_t)p[0] << 12 | (uint32_t)p[1] << 4 | p[2] >> 4;
    return (int32_t)(v << 12) >> 12;
}

__attribute__((section(".text.entry")))
int ovl_main(const struct rv_api *api)
{
    volatile uint8_t *s = (volatile uint8_t *)OVL_SCRATCH;
    uint32_t r;
    int bad = 0;

    SPI_DIV = 9;                             /* 10 MHz, the part's limit */

    GPIO_CLR = PIN_ACC_CS;                   /* who is there: the 3 IDs */
    xfer(0x00u << 1 | 1u);
    uint32_t ad  = xfer(0xFFu);
    uint32_t mst = xfer(0xFFu);
    uint32_t prt = xfer(0xFFu);
    GPIO_SET = PIN_ACC_CS;
    if (ad != 0xADu || mst != 0x1Du || prt != 0xEDu)
        bad = 1;

    GPIO_CLR = PIN_ACC_CS;                   /* POWER_CTL: leave standby */
    xfer(0x2Du << 1);
    xfer(0x00u);
    GPIO_SET = PIN_ACC_CS;

    GPIO_CLR = PIN_ACC_CS;                   /* one sample, all three axes */
    xfer(0x08u << 1 | 1u);                   /* XDATA3, and it increments */
    DMA_DST  = (uint32_t)s;
    DMA_LEN  = 9;
    DMA_CTRL = DMA_START | DMA_FILL(0xFF) | DMA_SPI_MEM;
    while ((r = DMA_STAT) & 1u) ;
    DMA_STAT = 6u;
    GPIO_SET = PIN_ACC_CS;
    if (r & 4u)
        bad = 1;

    if (axis(s) != 0x01234 || axis(s + 3) != -256 || axis(s + 6) != 0x40000)
        bad = 1;

    api->ovl_next(5);                        /* the shake recorder */
    api->puts(bad ? "ovl4: fail\r\n" : "ovl4: accel ok\r\n");
    return bad;
}
