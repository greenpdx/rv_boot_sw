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
- **No Embassy, no HAL.** The big chip's Rust stack does not fit in 2 KB
  and would hide the point. The default build is bare `no_std` Rust
  (`rust/`) — volatile pokes, no `core::fmt`, no reachable panics,
  resident and overlays both, the smallest build of this repo — and the
  whole stack also exists 1:1 in plain C plus one page of assembly
  (`make c`), with the same GNU toolchain as the hardware repo's
  firmware. Either resident runs either language's overlays.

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
rust/                the stack (default build): rv-resident (monitor + os)
                     and rust/ovl/src/bin/, one no_std bin per overlay
monitor/, os/,       the same stack in C, the alternate build
overlays/            (make c); the linker scripts here (monitor/link.ld,
                     overlays/link.ld, 1 KB caps) serve both languages
tools/
  mk_boot_flash.py   resident + directory + overlays -> boot_flash.hex
  run_tb.sh          the board test, against the RV_Boot RTL
tb/
  RV_BOOT_SW_tb.v    the whole board runs the stack; 18 checks
  RV_JTAG_LOAD_tb.v  a blank board gets the image over JTAG, then the same
  RV_SD_MODEL.v      an SD card in SPI mode, real data CRC-16
  RV_ACCEL_MODEL.v   an ADXL355 3 axis accelerometer, with a DRDY pin
```

## The memory plan

Code SRAM, 2 KB, all of it loaded from flash by RV_SPI_LOADER at power-up:

| | |
|---|---|
| 0x000 – 0x3FF | the resident image (monitor + os); `monitor/link.ld` refuses more |
| 0x400 – 0x7FF | the overlay area |

Data SRAM, 2 KB: resident `.bss` (no `.data` — the linker refuses one, so
nothing needs copying at start), a 512-byte overlay scratch area at
0x1_0300 — a whole SD card block fits — and the stack down from 0x1_0800.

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

The eight demo overlays: `ovl_hello` prints and chains; `ovl_dma` runs a
DMA copy-and-zero self check in the scratch area; `ovl_crc` exercises the
chip's Xicrc custom instruction (`crc rd, rs1, rs2`, custom-0, emitted
with `.insn` — only the byte form is decoded) against the published
check value ("123456789" gives 0x29B1), then sums **its own loaded
image** with the instruction and compares with its directory entry — the
same CRC the DMA's engine checked as it loaded it, so the instruction,
the DMA hardware and the build tool all have to agree.

The rest drive the IO SPI port (slot 3 — its own pins, not the
flash bus; chip selects are GPIO 4 and 5, held high from boot).
`ovl_sd` talks to an SD card in SPI mode: the standard init at the
RV_SPI's 400 kHz reset divider (74+ wake clocks, CMD0, CMD8, ACMD41),
then 25 MHz, CMD17, and the 512-byte block comes into data RAM by **one
DMA SPI_MEM transfer** — FILL 0xFF clocks out, the bytes land in the
scratch area, and the DMA's CRC-16 engine sums them. SD data blocks use
the same CCITT polynomial seeded with 0 instead of 0xFFFF, so seeding
the engine with 0 makes the card's trailing CRC directly comparable:
the hardware checks the block, the CPU never touches a data byte.
`ovl_accel` reads an ADXL355 3 axis accelerometer (command byte
`address << 1 | read`, always auto-incrementing, 10 MHz limit so the
divider drops first): the three ID registers (0xAD, 0x1D, 0xED — PARTID
is 355 in octal), a POWER_CTL write to leave standby (the part resets
into it and reads zero data until then), then one sample — nine bytes,
XDATA3..ZDATA1, 20 bits left justified per axis — again by DMA SPI_MEM
into the scratch area.
The last three are the app on top, a recorder **pipeline** — one
overlay in memory at a time, each stage DMA'd into the same 1 KB area
when the one before chains to it, handing the data on in the scratch
area and on the card (`REC_CNT`, `REC_DATA`, `REC_LBA` in `layout.h`):

- `ovl_shake` records the ADXL355 **with the core asleep** (this
  branch): the part's DRDY pin, on GPIO 6, is the DMA's burst trigger,
  so each conversion fires one framed hardware burst — chip select
  forced low, the read command, nine data bytes straight to the log —
  and the sensor clocks its own recording. The overlay reads one manual
  sample (DRDY only makes a new edge after a read clears it), arms the
  channel for eight bursts, and sleeps in WFI on the DMA interrupt;
  `mstatus.MIE` stays 0, so WFI wakes on pending alone and the stack
  still has no trap handler. The core executes nothing per sample and
  wakes once, when the whole recording is parked.
- `ovl_sdwr` parks the recording on the SD card: one CMD24, and the
  512-byte block goes out by **one DMA MEM_SPI transfer** — and since
  the engine's CRC-16, seeded 0, is exactly the SD data CRC, the sum it
  kept while the block clocked out is sent as the block's write CRC.
  The hardware computes the write CRC too; the card checks it.
- `ovl_ship` ships the recording out the UART — but it does not trust
  RAM: it reads the block back from the card (CMD17, DMA SPI_MEM, the
  engine checking the card's trailing CRC), so what goes out as hex,
  one sample a line, is what actually landed on the card. Recorded by
  DMA, written by DMA, read back by DMA; the CPU first touches the
  bytes to turn them into hex.

The testbench's accelerometer model acts out a scripted motion (quiet,
five shake samples, quiet) and a DRDY pin — a conversion every 20 µs
raises it, a data read clears it, like the real part — its SD card
model stores the written block (after checking the write CRC) and
serves it back, and the transcript check proves the shipped dump is
exactly the eight recorded conversions.

This branch (`dma-trig-burst`) needs the RV_Boot branch of the same
name: the DMA's triggered SPI_MEM bursts (CTRL bits BURST, TRG and CMD,
the per-channel CNT register, the CS force onto GPIO 5 and the trigger
from GPIO 6) are new RTL, prototyped there for a v2 of the chip. The
signed-off die does not have them.

## Build and test

The default build is the Rust stack. It needs a nightly Rust toolchain
with `rust-src` — the chip is RV32IMA **without the C extension**, Rust
has no built-in `riscv32ima` target (the nearest, `riscv32imac`, emits
compressed instructions this chip traps on), so `core` is built from
source against `rust/riscv32ima.json`. You also need the RISC-V GNU
toolchain (`riscv64-unknown-elf-` for objcopy, and for the C build),
Python 3, and Icarus Verilog for the board test — without one on the
PATH, `make test` ships the testbench, the flash image and the RTL into
a docker container that has it (`CONTAINER`, `librelane_server` by
default) and runs there.

```sh
rustup toolchain install nightly -c rust-src
make                 # build/boot_flash.hex, the Rust stack
make test            # run it on the RV_Boot RTL (RTL_TREE=... to point elsewhere)
make jtag-test       # the same, but a blank board gets the image over JTAG
make c && make c-test  # the same stack in C (build/boot_flash_c.hex)
make c-jtag-test     # the C image over JTAG
make size            # where the bytes went, both languages
```

The chip is RV32IMA_Zicsr_Zicntr_Zba_Zbb_Zbs plus the Xicrc CRC
instruction; set `MARCH` smaller for an older GNU toolchain.

The board test boots the flash image on `RV_SYSTEM` with an SD card
model and an accelerometer model on the IO SPI bus, and checks the boot
load, the code SRAM against the flash, the exact UART transcript, that
no trap parked the chip, the heartbeat, overlay 1's GPIO blip, and what
the SPI devices saw (the wake clocks, the init commands, exactly two
block reads and one block write whose CRC matched; the ADXL355's IDs
read, measurement mode on, exactly the 90 sample bytes of ovl4's one
sample plus ovl5's nine, and a DRDY rise behind every triggered burst).
`make jtag-test` runs the same board from a **blank flash**: the bench
plays debugger on the JTAG pins (GPIO 12-15), halts the wedged core,
writes the whole ~6 KB image into the flash through the 2 KB data SRAM
— two sectors erased, three staged chunks, the DMA's CRC-16 checking
the program pass and a full read-back — pulses reset, and then expects
everything above of the boot; it is the full-image proof of RV_Boot's
`tools/openocd/jtag_flash.tcl`. The transcript either way:

```
monitor+os
ovl0: hello
ovl1: dma ok
ovl2: crc ok
ovl3: sd ok
ovl4: accel ok
ovl5: rec ok
ovl6: wr ok
000100000200000300
4321508300000f03a0
4421508400000f04a0
4521508500000f05a0
4621508600000f06a0
4721508700000f07a0
000100000200000300
000100000200000300
ovl7: ship ok
os: idle
```

(No live ticks from ovl5 any more: during the recording the core is in
WFI, and the dump brackets the five-sample shake with the quiet
conversions around it.)

The SD model computes the real data CRC-16 as its block goes out; make
it lie by one bit and the run fails three checks (`ovl3: fail`, the
error code on GPIO) — the hardware CRC compare is doing real work.

Today the resident image uses 844 of its 1,024 bytes; the eight
overlays use 76, 324, 252, 816, 516, 392, 504 and 724 of 1,024 each
(arming the hardware and sleeping is less code than the polling
recorder: ovl_shake dropped from 600 to 392).
Getting the resident under a kilobyte meant letting errors be GPIO
codes instead of printed text, and trimming the API to what the
overlays use.

## The two languages

The stack exists twice, 1:1. The default build is the `no_std` Rust in
`rust/` — the resident (`rv-resident`) and one bin per overlay in
`rust/ovl/src/bin/`. The same stack in C lives in `monitor/`, `os/` and
`overlays/` (`make c`). Both use the same linker scripts (the 1 KB caps
and the no-`.data` ASSERTs included) and the same `repr(C)`
function-pointer API, so the two languages mix freely: either resident
runs either language's overlays unchanged. Measured with this repo's
flags:

| resident (monitor + os) | text | bss |
|---|---|---|
| C, `-Os` | 944 | 108 |
| C, `-Os -flto` | 848 | 108 |
| Rust, `opt-level="z"`, LTO | 844 | 108 |

| overlay | C | Rust |
|---|---|---|
| ovl_hello | 76 | 76 |
| ovl_dma | 304 | 324 |
| ovl_crc | 300 | 252 |
| ovl_sd | 844 | 816 |
| ovl_accel | 536 | 516 |
| ovl_shake | 420 | 392 |
| ovl_sdwr | 496 | 504 |
| ovl_ship | 676 | 724 |

`-flto` is already in the Rust column (`lto = true`); adding it to the C
overlays changes nothing — each overlay is a single translation unit,
so LTO has nothing to merge. It only pays on the three-file resident,
where it takes C from 944 to 848, four bytes behind Rust's fat-LTO 844.
All code together: Rust 4,448 bytes, C 4,596 (4,500 with the LTO'd
resident) — the default stack is also the smallest build of this repo.
Per overlay it goes both ways: Rust wins ovl_crc, ovl_sd, ovl_accel and
ovl_shake (the CSR/WFI inline asm costs it nothing), ties hello, and
loses the other three by 8 to 48 bytes.

Both are written at the same altitude — volatile pokes, nul-terminated
strings, no `core::fmt`, no reachable panics (`panic =
"immediate-abort"` keeps the formatting machinery out even in
principle) — so Rust costs nothing here but the nightly toolchain the
build section describes. `make c-test` runs the same 18-check board
test on the C image — either way the monitor loads, CRC-checks and runs
the eight overlays: SD card, ADXL355, the three-stage recorder pipeline
and the `Xicrc` instruction (via `.insn` inline asm) included.

## License

Apache-2.0, like the hardware.
