/* os.c  the os: a cooperative scheduler in one loop. Two jobs share the
 * chip: a heartbeat that flips GPIO 0 every HB_US, and the overlay
 * runner, which runs whatever overlay was asked for last (at boot,
 * overlay 0) and lets overlays chain with api->ovl_next. Overlays run to
 * completion between ticks: cooperative, like everything this small.
 * An error is a code on GPIO [15:8] with bit 15 set (layout.h), fatal
 * before the first overlay, noted and survived after. */
#include "resident.h"

#define HB_US 20u

#define REG(a) (*(volatile uint32_t *)(a))

void main(void);

void main(void)
{
    REG(GPIO_BASE + 0x00) = PIN_SD_CS | PIN_ACC_CS;  /* chip selects high */
    REG(GPIO_BASE + 0x10) = GPIO_DIR_BITS;   /* 0 and 1, and the selects */

    uart_puts("monitor+os\r\n");

    int rc = boot_check();
    if (!rc)
        rc = dir_load();
    if (rc) {
        REG(GPIO_BASE + 0x00) = ERR_MARK | (uint32_t)rc << 8;
        for (;;) ;
    }

    g_next = 1;                               /* overlay 0 first */
    uint32_t hb_due = time_us() + HB_US;
    uint32_t idle_said = 0;

    for (;;) {
        if ((int32_t)(time_us() - hb_due) >= 0) {
            hb_due += HB_US;
            REG(GPIO_BASE + 0x0C) = 1u;       /* TOGGLE pin 0 */
        }
        if (g_next) {
            uint32_t idx = g_next - 1u;
            g_next = 0;
            rc = ovl_run(idx);
            if (rc)
                REG(GPIO_BASE + 0x04) = ERR_MARK | (uint32_t)rc << 8;
        } else if (!idle_said) {
            idle_said = 1;
            uart_puts("os: idle\r\n");
        }
    }
}
