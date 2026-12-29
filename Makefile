# Build the stack with the GNU RISC-V toolchain.
#   make          build/boot_flash.hex: resident image + the overlays
#   make test     run it on the RV_Boot RTL (RTL_TREE=... to point elsewhere)
#   make size     where the bytes went
# Set CROSS for another toolchain prefix. The chip is
# RV32IMA_Zicsr_Zicntr_Zba_Zbb_Zbs(_Xicrc); set MARCH smaller for an
# older toolchain that lacks the bitmanip names.
CROSS ?= riscv64-unknown-elf-
MARCH ?= rv32ima_zicsr_zicntr_zba_zbb_zbs
CC      = $(CROSS)gcc -march=$(MARCH) -mabi=ilp32
OBJCOPY = $(CROSS)objcopy
OBJDUMP = $(CROSS)objdump
CFLAGS  = -Os -std=c11 -Wall -Wextra -ffreestanding -fno-builtin -nostdlib -Iinclude

OVLS = build/ovl_hello.bin build/ovl_dma.bin build/ovl_crc.bin \
       build/ovl_sd.bin build/ovl_accel.bin

all: build/boot_flash.hex

build:
	mkdir -p build

build/resident.elf: monitor/start.S monitor/monitor.c os/os.c monitor/link.ld include/*.h | build
	$(CC) $(CFLAGS) -T monitor/link.ld -o $@ monitor/start.S monitor/monitor.c os/os.c

build/ovl_%.elf: overlays/ovl_%.c overlays/link.ld include/layout.h | build
	$(CC) $(CFLAGS) -T overlays/link.ld -o $@ $<

build/%.bin: build/%.elf
	$(OBJCOPY) -O binary $< $@

build/%.lst: build/%.elf
	$(OBJDUMP) -d $< > $@

build/boot_flash.hex: build/resident.bin $(OVLS) tools/mk_boot_flash.py
	python3 tools/mk_boot_flash.py -o $@ build/resident.bin $(OVLS)

test: all
	sh tools/run_tb.sh

# ---- the alternate resident, in Rust (rust/). Needs a nightly
# toolchain with rust-src: there is no built-in riscv32ima target, so
# core is built from source for rust/riscv32ima.json. Same linker
# script, same overlay ABI, same board test.
RUST_ELF = rust/target/riscv32ima/release/rv-resident

rust: | build
	cd rust && cargo +nightly build --release
	$(OBJCOPY) -O binary $(RUST_ELF) build/resident_rust.bin

build/boot_flash_rust.hex: rust $(OVLS) tools/mk_boot_flash.py
	python3 tools/mk_boot_flash.py -o $@ build/resident_rust.bin $(OVLS)

rust-test: build/boot_flash_rust.hex
	FLASH_HEX=build/boot_flash_rust.hex sh tools/run_tb.sh

size: build/resident.elf $(OVLS:.bin=.elf)
	$(CROSS)size $^

clean:
	rm -rf build

.PHONY: all test rust rust-test size clean
