/* ovl_accel.c  overlay 4: a 3 axis accelerometer on the IO SPI port,
 * chip select GPIO pin 5 (layout.h). The register protocol is the usual
 * one (LIS3DH shaped): the first byte is READ << 7 | AUTO_INC << 6 |
 * address, then data bytes. Two reads: WHO_AM_I (0x0F, answers 0x33),
 * and the six output registers OUT_X_L to OUT_Z_H (0x28, auto
 * increment) - and the six sample bytes come by DMA SPI_MEM into the
 * overlay scratch, not through the CPU, like everything on this chip.
 * The testbench model answers X +0x0123, Y -256, Z +0x4000. */
#include "layout.h"

#define REG(a)    (*(volatile uint32_t *)(a))
#define SPI_DATA  REG(SPI_BASE + 0x00)
#define SPI_STAT  REG(SPI_BASE + 0x04)
#define GPIO_SET  REG(GPIO_BASE + 0x04)
#define GPIO_CLR  REG(GPIO_BASE + 0x08)
#define DMA_DST   REG(DMA_BASE + 0x04)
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

__attribute__((section(".text.entry")))
int ovl_main(const struct rv_api *api)
{
    volatile uint8_t *s = (volatile uint8_t *)OVL_SCRATCH;
    uint32_t r;
    int bad = 0;

    GPIO_CLR = PIN_ACC_CS;                   /* who is there */
    xfer(0x80u | 0x0Fu);                     /* read WHO_AM_I */
    uint32_t who = xfer(0xFFu);
    GPIO_SET = PIN_ACC_CS;
    if (who != 0x33u)
        bad = 1;

    GPIO_CLR = PIN_ACC_CS;                   /* one sample, all three axes */
    xfer(0x80u | 0x40u | 0x28u);             /* read, auto inc, OUT_X_L */
    DMA_DST  = (uint32_t)s;
    DMA_LEN  = 6;
    DMA_CTRL = DMA_START | DMA_FILL(0xFF) | DMA_SPI_MEM;
    while ((r = DMA_STAT) & 1u) ;
    DMA_STAT = 6u;
    GPIO_SET = PIN_ACC_CS;
    if (r & 4u)
        bad = 1;

    int16_t x = (int16_t)(s[0] | (uint32_t)s[1] << 8);
    int16_t y = (int16_t)(s[2] | (uint32_t)s[3] << 8);
    int16_t z = (int16_t)(s[4] | (uint32_t)s[5] << 8);
    if (x != 0x0123 || y != -256 || z != 0x4000)
        bad = 1;

    api->puts(bad ? "ovl4: fail\r\n" : "ovl4: accel ok\r\n");
    return bad;
}
