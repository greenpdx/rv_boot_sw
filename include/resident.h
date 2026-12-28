/* resident.h  what monitor.c gives the os (os.c). Both link into the
   resident image; overlays see none of this, only struct rv_api. */
#ifndef RESIDENT_H
#define RESIDENT_H
#include "layout.h"

void     uart_putc(char c);
void     uart_puts(const char *s);
void     uart_putx(uint32_t v);
uint32_t time_us(void);

/* Re-read the boot image from flash onto itself with the DMA, CRC on,
   and compare with the CRC in the image's last word: the plain SPI
   loader boot, checked after the fact. 0 for good, 0x2x (DMA error x)
   or 0x400 (CRC mismatch). */
int  boot_check(void);

/* Load the overlay directory from flash into RAM with the DMA.
   0 for good, otherwise an error code for uart_putx. */
int  dir_load(void);

/* Load overlay idx with the DMA, check its CRC, run it. Returns the
   overlay's own return value, or an error code 0x1xx (bad index or
   length), 0x2x (DMA error x), 0x300 (CRC mismatch). */
int  ovl_run(uint32_t idx);

/* The overlay the next ovl_step should run, index + 1; 0 is none.
   Set by the API's ovl_next, consumed by the os. */
extern uint32_t g_next;

extern const struct rv_api API;
#endif
