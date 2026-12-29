/* ovl_shake.c  overlay 5, the first stage of the recorder pipeline,
 * the triggered-burst edition: the recording runs with the core asleep.
 * The ADXL355's DRDY pin is wired to the DMA's burst trigger (GPIO 6),
 * so the sensor itself clocks the sampling: at each conversion the DMA
 * runs one framed burst - chip select forced low, the read command,
 * nine data bytes straight to the log - and the core executes nothing.
 * This overlay arms the channel (N_SMP bursts, DST walking REC_DATA),
 * sleeps in WFI on the DMA interrupt - mstatus.MIE stays 0, so no trap
 * is taken and no handler exists, WFI wakes on pending alone - and
 * wakes once, when the whole recording is parked. One manual sample is
 * read first: DRDY may already be high, and it only makes a new edge
 * after a read clears it. Hands the log on (REC_CNT, REC_DATA -
 * layout.h, the pipeline's contract) and chains to ovl_sdwr: one
 * overlay in memory at a time, the data handed on in RAM. */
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
#define DMA_CNT   REG(DMA_BASE + 0x1C)
#define IRQ_EN    REG(IRQ_BASE + 0x04)

#define N_SMP    8u                          /* conversions to record */
#define RD(a)    ((uint32_t)(a) << 1 | 1u)   /* ADXL355 read, increments */
#define MIE_MEIE (1u << 11)

static uint32_t xfer(uint32_t b)
{
    SPI_DATA = b;
    while (SPI_STAT & 1u) ;                  /* BUSY */
    return SPI_DATA & 0xFFu;
}

__attribute__((section(".text.entry")))
int ovl_main(const struct rv_api *api)
{
    uint32_t s, bad = 0;

    api->dma_zero((void *)OVL_SCRATCH, OVL_SCRATCH_SZ);
    SPI_DIV = 9;                             /* 10 MHz, the part's limit */

    /* the manual sample that clears a held DRDY; its bytes land where
       burst 1 lands next, so nothing stale survives */
    GPIO_CLR = PIN_ACC_CS;
    xfer(RD(0x08u));                         /* XDATA3, and it increments */
    DMA_DST  = REC_DATA;
    DMA_LEN  = 9;
    DMA_CTRL = DMA_START | DMA_FILL(0xFF) | DMA_SPI_MEM;
    while ((s = DMA_STAT) & 1u) ;
    DMA_STAT = 6u;
    GPIO_SET = PIN_ACC_CS;
    if (s & 4u)
        bad = 1;

    /* arm N_SMP bursts, one per DRDY edge, and sleep through them */
    if (!bad) {
        DMA_DST = REC_DATA;
        DMA_LEN = 9;
        DMA_CNT = N_SMP;
        IRQ_EN  = IRQ_LINE_DMA;
        __asm__ volatile ("csrs mie, %0" :: "r"(MIE_MEIE));
        DMA_CTRL = DMA_START | DMA_BURST | DMA_TRG | DMA_IRQ_ON
                 | DMA_CMD(RD(0x08u)) | DMA_FILL(0xFF) | DMA_SPI_MEM;
        while (!((s = DMA_STAT) & 6u))
            __asm__ volatile ("wfi");
        __asm__ volatile ("csrc mie, %0" :: "r"(MIE_MEIE));
        IRQ_EN   = 0;
        DMA_STAT = 6u;                       /* DONE off, the IRQ with it */
        if (s & 4u)
            bad = 1;
    }

    *(volatile uint32_t *)REC_CNT = bad ? 0 : N_SMP;   /* the hand-off */

    api->ovl_next(6);                        /* park it on the SD card */
    api->puts(bad ? "ovl5: fail\r\n" : "ovl5: rec ok\r\n");
    return (int)bad;
}
