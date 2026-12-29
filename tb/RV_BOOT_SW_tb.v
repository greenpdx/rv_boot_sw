// RV_BOOT_SW_tb
// The whole board (RV_SYSTEM from the RV_Boot repo) runs the real stack,
// with an SD card model and a 3 axis accelerometer model on the IO SPI
// bus, chip selects on GPIO 4 and 5. The flash holds build/boot_flash.hex
// (resident image, overlay directory, eight overlays). Checks that
//   1. the boot load happens once, with the core held in reset;
//   2. the code SRAM holds the first 2 KB of the flash word for word;
//   3. UART0 prints exactly the expected transcript: the resident banner,
//      overlay 0, overlay 1 (whose DMA copy and zero passed), overlay 2
//      (whose Xicrc instruction checks matched), overlay 3 (SD init and a
//      DMA block read whose hardware CRC matched the card's), overlay 4
//      (the ADXL355 sample, by DMA), then the recorder pipeline, one
//      overlay in memory at a time: overlay 5 (the recorder: the
//      ADXL355's DRDY pin, GPIO 6, triggers one framed DMA burst per
//      conversion while the core sleeps in WFI - the sensor clocks its
//      own recording), overlay 6 (the recording written to the SD card
//      by one DMA MEM_SPI transfer, the engine's CRC sum sent as the
//      block's write CRC), overlay 7 (the block read back from the card
//      by DMA and shipped out the UART as hex - the model's scripted
//      motion, exactly), then idle;
//   4. no trap parked the chip (GPIO OUT [15:8] stays 0), the os
//      heartbeat kept flipping GPIO 0, and overlay 1 blipped GPIO 1;
//   5. the SD card saw 74+ wake clocks, CMD0, CMD8, ACMD41, exactly two
//      block reads and one block write whose CRC matched, and the
//      ADXL355 had its IDs read, was put in measurement mode, handed
//      out exactly the 90 sample bytes of the scripted motion, and
//      raised DRDY for every conversion the DMA recorded.
// Prints "PASS <n> checks" or "FAIL ...".
`timescale 1ns / 1ps
`ifndef FLASH_HEX
`define FLASH_HEX "build/boot_flash.hex"   // or -DFLASH_HEX='"..."'
`endif
module RV_BOOT_SW_tb;
    localparam P_BIT = 16;                  // clocks per UART bit
    reg r_Clk = 1'b0, r_Rst = 1'b1;
    always #2.5 r_Clk = ~r_Clk;             // 200 MHz

    wire w_Done, w_TX;
    wire [15:0] w_GPIO_Out, w_GPIO_OE;
    wire w_SPI_SCK, w_SPI_MOSI;

    /* the IO SPI bus: chip selects are GPIO pins, high until driven */
    wire w_SD_CS  = w_GPIO_OE[4] ? w_GPIO_Out[4] : 1'b1;
    wire w_ACC_CS = w_GPIO_OE[5] ? w_GPIO_Out[5] : 1'b1;
    wire w_SD_MISO, w_ACC_MISO, w_ACC_DRDY;
    wire w_SPI_MISO = !w_SD_CS  ? w_SD_MISO  :
                      !w_ACC_CS ? w_ACC_MISO : 1'b1;

    RV_SYSTEM #(.P_FLASH_INIT(`FLASH_HEX)) dut (
        .i_Clk(r_Clk), .i_Rst(r_Rst), .o_Boot_Done(w_Done),
        .i_GPIO_In({9'b0, w_ACC_DRDY, 6'b0}),   // DRDY on GPIO 6, the DMA's trigger
        .o_GPIO_Out(w_GPIO_Out), .o_GPIO_OE(w_GPIO_OE),
        .i_UART0_RX(1'b1), .i_UART0_CTS_N(1'b0), .o_UART0_TX(w_TX), .o_UART0_RTS_N(),
        .i_UART1_RX(1'b1), .i_UART1_CTS_N(1'b0), .o_UART1_TX(), .o_UART1_RTS_N(),
        .i_SPI_MISO(w_SPI_MISO), .o_SPI_SCK(w_SPI_SCK), .o_SPI_MOSI(w_SPI_MOSI),
        .i_Debug_En(1'b0)
    );

    RV_SD_MODEL u_sd (
        .i_SCK(w_SPI_SCK), .i_CS_N(w_SD_CS), .i_MOSI(w_SPI_MOSI), .o_MISO(w_SD_MISO)
    );
    RV_ACCEL_MODEL u_accel (
        .i_Clk(r_Clk), .i_SCK(w_SPI_SCK), .i_CS_N(w_ACC_CS), .i_MOSI(w_SPI_MOSI),
        .o_MISO(w_ACC_MISO), .o_DRDY(w_ACC_DRDY)
    );
    defparam dut.u_chip.u_soc.P_BOOT_DELAY = 20'd10;
    defparam dut.u_chip.u_soc.P_UART_DIV   = P_BIT - 1;

    integer n_Checks = 0, n_Fail = 0;
    task check(input ok, input [8*64-1:0] what);
        begin
            n_Checks = n_Checks + 1;
            if (!ok) begin
                n_Fail = n_Fail + 1;
                $display("FAIL: %0s", what);
            end
        end
    endtask

    /* 1. the boot load: one flash command before o_Boot_Done */
    integer n_CS_Boot = 0;
    always @(negedge dut.w_Flash_CS_N) if (!w_Done) n_CS_Boot = n_CS_Boot + 1;
    reg r_Core_Ran_Early = 1'b0;
    always @(posedge r_Clk)
        if (!w_Done && !r_Rst && dut.u_chip.u_soc.u_core.w_MEM_Valid) r_Core_Ran_Early <= 1'b1;

    /* 4. GPIO: heartbeat and the overlay blip; the trap park code */
    integer n_HB = 0, n_Blip = 0;
    always @(w_GPIO_Out[0]) if (!r_Rst) n_HB = n_HB + 1;
    always @(w_GPIO_Out[1]) if (!r_Rst) n_Blip = n_Blip + 1;

    /* 3. UART0 receiver */
    localparam N_TEXT = 294;
    localparam [8*N_TEXT-1:0] c_TEXT = {
        "monitor+os",     8'h0D, 8'h0A,
        "ovl0: hello",    8'h0D, 8'h0A,
        "ovl1: dma ok",   8'h0D, 8'h0A,
        "ovl2: crc ok",   8'h0D, 8'h0A,
        "ovl3: sd ok",    8'h0D, 8'h0A,
        "ovl4: accel ok", 8'h0D, 8'h0A,
        "ovl5: rec ok",   8'h0D, 8'h0A,  // recorded in its sleep: DRDY
        "ovl6: wr ok",    8'h0D, 8'h0A,  // clocked the DMA, not the core
        "000100000200000300", 8'h0D, 8'h0A,  // read back from the card:
        "4321508300000f03a0", 8'h0D, 8'h0A,  // quiet, the five-sample
        "4421508400000f04a0", 8'h0D, 8'h0A,  // shake, quiet again
        "4521508500000f05a0", 8'h0D, 8'h0A,
        "4621508600000f06a0", 8'h0D, 8'h0A,
        "4721508700000f07a0", 8'h0D, 8'h0A,
        "000100000200000300", 8'h0D, 8'h0A,
        "000100000200000300", 8'h0D, 8'h0A,
        "ovl7: ship ok",  8'h0D, 8'h0A,
        "os: idle",       8'h0D, 8'h0A };
    reg [8*N_TEXT-1:0] r_Text = 0;
    integer n_Chars = 0, i;
    reg [7:0] r_Ch;
    initial begin
        @(negedge r_Rst);
        forever begin
            @(negedge w_TX);
            repeat (P_BIT + P_BIT / 2) @(posedge r_Clk);
            for (i = 0; i < 8; i = i + 1) begin
                r_Ch[i] = w_TX;
                repeat (P_BIT) @(posedge r_Clk);
            end
            r_Text  = {r_Text[8*(N_TEXT-1)-1:0], r_Ch};
            n_Chars = n_Chars + 1;
        end
    end

    reg [31:0] r_Word;
    integer w, n_Bad;

    initial begin
        repeat (5) @(posedge r_Clk);
        r_Rst = 1'b0;

        fork : boot
            @(posedge w_Done) disable boot;
            begin repeat (200000) @(posedge r_Clk); disable boot; end
        join
        check(w_Done, "o_Boot_Done never went high");
        check(n_CS_Boot == 1, "the boot load was not exactly one flash command");
        check(!r_Core_Ran_Early, "the core ran before boot was done");

        /* 2. code SRAM against the flash */
        n_Bad = 0;
        for (w = 0; w < 512; w = w + 1) begin
            r_Word = {dut.u_flash.r_Mem[4*w+3], dut.u_flash.r_Mem[4*w+2],
                      dut.u_flash.r_Mem[4*w+1], dut.u_flash.r_Mem[4*w]};
            if (dut.u_chip.u_soc.u_code.u_m.mem[w] !== r_Word) begin
                if (n_Bad < 4) $display("  word %0d: SRAM %h flash %h", w,
                                        dut.u_chip.u_soc.u_code.u_m.mem[w], r_Word);
                n_Bad = n_Bad + 1;
            end
        end
        check(n_Bad == 0, "the code SRAM differs from the flash");

        /* 3. the transcript, then a little more for anything extra.
           The SD init runs at the 400 kHz reset divider: slow. */
        fork : text
            wait (n_Chars >= N_TEXT) disable text;
            begin repeat (3000000) @(posedge r_Clk); disable text; end
        join
        repeat (20 * P_BIT) @(posedge r_Clk);
        check(n_Chars == N_TEXT, "UART0 did not send exactly the transcript length");
        check(r_Text == c_TEXT, "UART0 transcript is wrong");
        $display("UART0: %0d characters", n_Chars);

        /* 4. GPIO */
        check(w_GPIO_Out[15:8] == 8'h0, "a trap parked the chip (code on GPIO [15:8])");
        check(n_HB >= 3, "the os heartbeat did not keep flipping GPIO 0");
        check(n_Blip >= 1, "overlay 1 never blipped GPIO 1");

        /* 5. what the SPI devices saw */
        check(u_sd.n_Pre_Clocks >= 74, "the SD card got fewer than 74 wake clocks");
        check(u_sd.r_Saw_CMD0 && u_sd.r_Saw_CMD8 && u_sd.r_Saw_ACMD41,
              "the SD init (CMD0, CMD8, ACMD41) did not all run");
        check(u_sd.n_Block_Reads == 2,
              "not exactly two SD block reads (ovl3's and ovl7's)");
        check(u_sd.n_Block_Writes == 1, "not exactly one SD block write");
        check(u_sd.r_WCRC_OK, "the written block's CRC did not match");
        check(u_accel.r_Saw_ID, "the ADXL355 ID registers were never read");
        check(u_accel.r_Power == 8'h00, "the ADXL355 was never put in measurement mode");
        check(u_accel.n_Data_Reads == 90,
              "not exactly 90 ADXL355 sample bytes (ovl4's one + ovl5's nine)");
        check(u_accel.n_DRDY >= 9,
              "too few DRDY rises for the eight triggered bursts");

        if (n_Fail == 0) $display("PASS %0d checks", n_Checks);
        else             $display("FAIL %0d of %0d checks", n_Fail, n_Checks);
        $finish;
    end
endmodule
