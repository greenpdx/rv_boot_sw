# rv_boot_sw

Everything that runs **on** RV_Boot — the small RISC-V microcontroller in
[RV_Boot](https://github.com/greenpdx/RV_Boot). The hardware repo holds the
RTL; this one holds the code the chip executes.

It is the little sibling of
[rv_system_sw](https://github.com/greenpdx/rv_system_sw), rethought for a
chip with **2 KB of code SRAM and 2 KB of data SRAM**. The same three ideas
survive — a monitor, an os, and overlays — and everything else was left
behind on purpose:

- **No update code.** Nothing here writes or erases flash; the DMA's
  program and erase modes stay unused. Put a new flash in, that is the
  update path.
- **No secure boot, no U mode.** RV_Boot is Machine mode only and its SPI
  loader checks nothing, so there are no signatures, version floors, boot
  records or PMP fences to carry.
- **No Rust, no Embassy.** The big chip's HAL does not fit in 2 KB and
  would hide the point. This is plain C and one page of assembly, built
  with the same GNU toolchain as the hardware repo's firmware.

What is here instead, optimized for this RTL:

- **The monitor** — the resident services: start-up, the UART0 console,
  `mtime`, the DMA driver and the overlay loader. Anything that goes
  wrong is a code on GPIO [15:8], never text (the big chip's status-code
  idea, shrunk): a trap parks with `0xE0 | mcause`, a boot or overlay
  error raises bit 15 with the code beside it (`layout.h` names them).
- **The os** — a cooperative scheduler in one loop: a heartbeat on GPIO 0
  and the overlay runner. Overlays run to completion and chain by asking
  for the next one.
- **Overlays, by DMA only.** The chip's code SRAM is five times too small
  for interesting programs, but the DMA reads flash into memory while the
  core runs, and a code-SRAM write snoops the fetch pipeline. So code past
  the resident kilobyte lives in flash as overlays, and the monitor
  pulls each one into the kilobyte overlay area with DMA channel 0
  (`FLASH_RD`, CRC on). The CPU never touches a flash byte after boot, and
  the DMA's own CRC-16 hardware checks every overlay against the
  directory as a free side effect of the copy. The plain boot gets the
  same treatment: the monitor re-reads the boot image by DMA **onto the
  same address** — every byte written is the byte already there, so the
  running code never changes under the core — and compares the CRC that
  came out with the one in the image's last word (`boot_check`). The
  checkless SPI loader ends up checked after the fact.

## Layout

```
include/layout.h     the memory and flash plan, the API an overlay gets
monitor/             start.S, monitor.c, link.ld (resident, 1 KB cap)
os/                  os.c, the scheduler
overlays/            ovl_hello.c, ovl_dma.c, ovl_crc.c, link.ld (1 KB cap each)
tools/
  mk_boot_flash.py   resident + directory + overlays -> boot_flash.hex
  run_tb.sh          the board test, against the RV_Boot RTL
tb/RV_BOOT_SW_tb.v   the whole board runs the stack; 9 checks
```

## The memory plan

Code SRAM, 2 KB, all of it loaded from flash by RV_SPI_LOADER at power-up:

| | |
|---|---|
| 0x000 – 0x3FF | the resident image (monitor + os); `monitor/link.ld` refuses more |
| 0x400 – 0x7FF | the overlay area |

Data SRAM, 2 KB: resident `.bss` (no `.data` — the linker refuses one, so
nothing needs copying at start), a 256-byte overlay scratch area at
0x1_0300, and the stack down from 0x1_0800.

Flash: the resident 2 KB at 0, the overlay directory at 0x800 (magic
`RVOV`, count, then offset/length/CRC-16/id per overlay), the overlays
from 0x900. `tools/mk_boot_flash.py` builds it and computes the same
CRC-16/CCITT-FALSE the DMA keeps in hardware.

## An overlay

Position-dependent code linked at 0x400, entry first:

```c
__attribute__((section(".text.entry")))
int ovl_main(const struct rv_api *api)
{
    api->puts("hello\r\n");
    api->ovl_next(1);        /* run overlay 1 after this one returns */
    return 0;                /* anything else is printed as an error */
}
```

`struct rv_api` (in `layout.h`) is the monitor handing the overlay its
console, `mtime`, the DMA (`dma_copy`, `dma_zero` — word aligned), and a
view of the overlay directory (`dir_ent`). Overlays have no
`.data` or `.bss` (the linker refuses them); they own the scratch area
and the stack while they run.

The three demo overlays: `ovl_hello` prints and chains; `ovl_dma` runs a
DMA copy-and-zero self check in the scratch area; `ovl_crc` exercises the
chip's Xicrc custom instruction (`crc rd, rs1, rs2`, custom-0, emitted
with `.insn` — only the byte form is decoded) against the published
check value ("123456789" gives 0x29B1), then sums **its own loaded
image** with the instruction and compares with its directory entry — the
same CRC the DMA's engine checked as it loaded it, so the instruction,
the DMA hardware and the build tool all have to agree.

## Build and test

You need the RISC-V GNU toolchain (`riscv64-unknown-elf-gcc`), Python 3,
and Icarus Verilog for the board test — without one on the PATH,
`make test` ships the testbench, the flash image and the RTL into a
docker container that has it (`CONTAINER`, `librelane_server` by
default) and runs there. The chip is
RV32IMA_Zicsr_Zicntr_Zba_Zbb_Zbs (plus the Xicrc CRC instruction, unused
here); set `MARCH` smaller for an older toolchain.

```sh
make                 # build/boot_flash.hex
make test            # run it on the RV_Boot RTL (RTL_TREE=... to point elsewhere)
make size            # where the bytes went
```

The board test boots the flash image on `RV_SYSTEM`, and checks the boot
load, the code SRAM against the flash, the exact UART transcript, that
no trap parked the chip, the heartbeat, and overlay 1's GPIO blip:

```
monitor+os
ovl0: hello
ovl1: dma ok
ovl2: crc ok
os: idle
```

Today the resident image uses 940 of its 1,024 bytes; the three
overlays use 76, 304 and 272 of 1,024 each. Getting the resident under a
kilobyte meant letting errors be GPIO codes instead of printed text, and
trimming the API to what the overlays use.

## License

Apache-2.0, like the hardware.
