# Build the stack. Rust is the default language.
#   make          build/boot_flash.hex: the Rust resident + overlays
#   make test     run it on the RV_Boot RTL (RTL_TREE=... to point elsewhere)
#   make jtag-test the same, but the image arrives over the JTAG pins
#   make c        build/boot_flash_c.hex: the same stack in C
#   make c-test   run that one (and c-jtag-test for its JTAG arrival)
#   make size     where the bytes went, both languages
# The default build needs a nightly Rust toolchain with rust-src: there
# is no built-in riscv32ima target, so core is built from source for
# rust/riscv32ima.json. The GNU RISC-V toolchain is needed either way
# (objcopy; the C build and its CC). Set CROSS for another prefix. The
# chip is RV32IMA_Zicsr_Zicntr_Zba_Zbb_Zbs(_Xicrc); set MARCH smaller
# for an older toolchain that lacks the bitmanip names.
CROSS ?= riscv64-unknown-elf-
MARCH ?= rv32ima_zicsr_zicntr_zba_zbb_zbs
CC      = $(CROSS)gcc -march=$(MARCH) -mabi=ilp32
OBJCOPY = $(CROSS)objcopy
OBJDUMP = $(CROSS)objdump
CFLAGS  = -Os -std=c11 -Wall -Wextra -ffreestanding -fno-builtin -nostdlib -Iinclude

RUST_REL   = rust/target/riscv32ima/release
RUST_NAMES = hello dma crc sd accel shake sdwr ship
RUST_OVLS  = $(RUST_NAMES:%=build/ovl_%_rs.bin)

all: build/boot_flash.hex

build:
	mkdir -p build

rust: | build
	cd rust && cargo +nightly build --release --workspace
	$(OBJCOPY) -O binary $(RUST_REL)/rv-resident build/resident_rust.bin
	for n in $(RUST_NAMES); do \
	    $(OBJCOPY) -O binary $(RUST_REL)/ovl_$$n build/ovl_$${n}_rs.bin; done

build/boot_flash.hex: rust tools/mk_boot_flash.py
	python3 tools/mk_boot_flash.py -o $@ build/resident_rust.bin $(RUST_OVLS)

test: all
	sh tools/run_tb.sh

# the same image, but the board starts with a BLANK flash and gets it
# over the JTAG pins (RV_Boot's tools/openocd/jtag_flash.tcl sequence),
# then boots it and must pass the whole board test
jtag-test: all
	TB=tb/RV_JTAG_LOAD_tb.v sh tools/run_tb.sh

# ---- the same stack in C (monitor/, os/, overlays/), the alternate
# build. Same linker scripts, same overlay ABI, same board test; the
# two stacks mix freely (either resident runs either language's
# overlays).
OVLS = build/ovl_hello.bin build/ovl_dma.bin build/ovl_crc.bin \
       build/ovl_sd.bin build/ovl_accel.bin build/ovl_shake.bin \
       build/ovl_sdwr.bin build/ovl_ship.bin

build/resident.elf: monitor/start.S monitor/monitor.c os/os.c monitor/link.ld include/*.h | build
	$(CC) $(CFLAGS) -T monitor/link.ld -o $@ monitor/start.S monitor/monitor.c os/os.c

build/ovl_%.elf: overlays/ovl_%.c overlays/link.ld include/layout.h | build
	$(CC) $(CFLAGS) -T overlays/link.ld -o $@ $<

build/%.bin: build/%.elf
	$(OBJCOPY) -O binary $< $@

build/%.lst: build/%.elf
	$(OBJDUMP) -d $< > $@

build/boot_flash_c.hex: build/resident.bin $(OVLS) tools/mk_boot_flash.py
	python3 tools/mk_boot_flash.py -o $@ build/resident.bin $(OVLS)

c: build/boot_flash_c.hex

c-test: c
	FLASH_HEX=build/boot_flash_c.hex sh tools/run_tb.sh

c-jtag-test: c
	FLASH_HEX=build/boot_flash_c.hex TB=tb/RV_JTAG_LOAD_tb.v sh tools/run_tb.sh

size: rust build/resident.elf $(OVLS:.bin=.elf)
	$(CROSS)size $(RUST_REL)/rv-resident $(RUST_NAMES:%=$(RUST_REL)/ovl_%)
	$(CROSS)size build/resident.elf $(OVLS:.bin=.elf)

clean:
	rm -rf build

.PHONY: all test jtag-test rust c c-test c-jtag-test size clean
