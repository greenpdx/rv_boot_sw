// RV_JTAG_LOAD_tb
// The whole OS image arrives over JTAG. The board starts with a BLANK
// flash (all 0xFF, a part fresh from the reel: the boot loader copies
// junk and the core wedges in an illegal-instruction trap loop,
// harmlessly). This bench, driving the real GPIO 12-15 JTAG pins, then
// halts the core, parks it on a spin stub, and writes build/
// boot_flash.hex — the resident, the overlay directory and all eight
// overlays, ~6 KB — into the flash through the 2 KB data SRAM staging
// area, chunk by chunk, two sectors erased, the DMA's CRC-16 checking
// the program pass and a full read-back. The same sequence as RV_Boot's
// tb/RV_JTAG_FLASH_tb.v and tools/openocd/jtag_flash.tcl, on the full
// multi-chunk image.
//
// Then the reset pin is pulsed: the boot loader loads the flash it just
// got, and the bench expects everything RV_BOOT_SW_tb expects of a
// normal boot — the exact 294-character transcript (all eight overlays,
// the recorder pipeline, the SD block trip), the heartbeat, no trap,
// and what the SD card and ADXL355 models saw.
// Prints "PASS <n> checks" or "FAIL ...".
`timescale 1ns / 1ps
`ifndef FLASH_HEX
`define FLASH_HEX "build/boot_flash.hex"   // or -DFLASH_HEX='"..."'
`endif
module RV_JTAG_LOAD_tb;
    localparam P_BIT = 16;                  // clocks per UART bit
    reg r_Clk = 1'b0, r_Rst = 1'b1;
    always #2.5 r_Clk = ~r_Clk;             // 200 MHz

    /* JTAG on GPIO: 12 TCK, 13 TMS, 14 TDI in; 15 TDO out */
    reg  TCK = 1'b0, TMS = 1'b1, TDI = 1'b0;
    wire TDO;

    wire w_Done, w_TX;
    wire [15:0] w_GPIO_Out, w_GPIO_OE;
    wire w_SPI_SCK, w_SPI_MOSI;
    assign TDO = w_GPIO_Out[15];

    /* the IO SPI bus: chip selects are GPIO pins, high until driven */
    wire w_SD_CS  = w_GPIO_OE[4] ? w_GPIO_Out[4] : 1'b1;
    wire w_ACC_CS = w_GPIO_OE[5] ? w_GPIO_Out[5] : 1'b1;
    wire w_SD_MISO, w_ACC_MISO, w_ACC_DRDY;
    wire w_SPI_MISO = !w_SD_CS  ? w_SD_MISO  :
                      !w_ACC_CS ? w_ACC_MISO : 1'b1;

    RV_SYSTEM #(.P_FLASH_INIT("")) dut (    // a blank flash
        .i_Clk(r_Clk), .i_Rst(r_Rst), .o_Boot_Done(w_Done),
        .i_GPIO_In({1'b0, TDI, TMS, TCK, 5'b0, w_ACC_DRDY, 6'b0}),
        .o_GPIO_Out(w_GPIO_Out), .o_GPIO_OE(w_GPIO_OE),
        .i_UART0_RX(1'b1), .i_UART0_CTS_N(1'b0), .o_UART0_TX(w_TX), .o_UART0_RTS_N(),
        .i_UART1_RX(1'b1), .i_UART1_CTS_N(1'b0), .o_UART1_TX(), .o_UART1_RTS_N(),
        .i_SPI_MISO(w_SPI_MISO), .o_SPI_SCK(w_SPI_SCK), .o_SPI_MOSI(w_SPI_MOSI),
        .i_Debug_En(1'b1)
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

    /* ---------- the addresses tools/openocd/jtag_flash.tcl uses ---------- */
    localparam [31:0] A_DATA   = 32'h0001_0000;   // data SRAM, the staging area
    localparam [31:0] A_STUB   = 32'h0000_07FC;   // the spin stub
    localparam [31:0] C_STUB   = 32'h0000_006F;   // jal x0, 0
    localparam [31:0] DMA_SRC  = 32'h1000_4000;
    localparam [31:0] DMA_DST  = 32'h1000_4004;
    localparam [31:0] DMA_LEN  = 32'h1000_4008;
    localparam [31:0] DMA_CTRL = 32'h1000_400C;
    localparam [31:0] DMA_STAT = 32'h1000_4010;
    localparam [31:0] DMA_CRC  = 32'h1000_4014;
    localparam [6:0] A_DATA0 = 7'h04, A_DMCTL = 7'h10, A_DMSTAT = 7'h11;
    localparam [6:0] A_ACS = 7'h16, A_CMD = 7'h17;
    localparam [6:0] A_SBCS = 7'h38, A_SBA = 7'h39, A_SBD = 7'h3C;
    localparam [31:0] SBCS_WR = 32'h0004_0000;              // sbaccess 2
    localparam [31:0] SBCS_RD = 32'h0014_0000;              // + sbreadonaddr
    localparam [31:0] SBCS_WR_INC = 32'h0005_0000;          // + sbautoincrement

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

    /* the boot load of the flashed image: one flash command before done */
    integer n_CS_Boot = 0;
    always @(negedge dut.w_Flash_CS_N) if (!w_Done) n_CS_Boot = n_CS_Boot + 1;

    /* GPIO: heartbeat and the overlay blip (the pins); the trap park code
       is read inside the chip, the pin for its bit 15 carries TDO here */
    integer n_HB = 0, n_Blip = 0;
    always @(w_GPIO_Out[0]) if (!r_Rst) n_HB = n_HB + 1;
    always @(w_GPIO_Out[1]) if (!r_Rst) n_Blip = n_Blip + 1;

    /* UART0 receiver and RV_BOOT_SW_tb's transcript */
    localparam N_TEXT = 294;
    localparam [8*N_TEXT-1:0] c_TEXT = {
        "monitor+os",     8'h0D, 8'h0A,
        "ovl0: hello",    8'h0D, 8'h0A,
        "ovl1: dma ok",   8'h0D, 8'h0A,
        "ovl2: crc ok",   8'h0D, 8'h0A,
        "ovl3: sd ok",    8'h0D, 8'h0A,
        "ovl4: accel ok", 8'h0D, 8'h0A,
        "ovl5: rec ok",   8'h0D, 8'h0A,
        "ovl6: wr ok",    8'h0D, 8'h0A,
        "000100000200000300", 8'h0D, 8'h0A,
        "4321508300000f03a0", 8'h0D, 8'h0A,
        "4421508400000f04a0", 8'h0D, 8'h0A,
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

    /* ---------- JTAG driver, as RV_Boot's RV_JTAG_FLASH_tb ---------- */
    reg tdo_s;
    task clk(input tms, input tdi);
        begin
            TMS = tms; TDI = tdi;
            #30 TCK = 1'b1;
            #30 TCK = 1'b0;
            #1 tdo_s = TDO;
        end
    endtask

    task idle(input integer n);
        integer k;
        begin for (k = 0; k < n; k = k + 1) clk(0, 0); end
    endtask

    task tap_reset;
        integer k;
        begin for (k = 0; k < 6; k = k + 1) clk(1, 0); clk(0, 0); end
    endtask

    task shift_ir(input [4:0] v);
        integer k;
        begin
            clk(1, 0); clk(1, 0); clk(0, 0); clk(0, 0);
            for (k = 0; k < 5; k = k + 1) clk(k == 4, v[k]);
            clk(1, 0); clk(0, 0);
        end
    endtask

    reg [40:0] got;
    task shift_dr(input integer n, input [40:0] v);
        integer k;
        begin
            clk(1, 0); clk(0, 0); clk(0, 0);
            got = 0;
            for (k = 0; k < n; k = k + 1) begin
                got[k] = tdo_s;
                clk(k == n - 1, v[k]);
            end
            clk(1, 0); clk(0, 0);
        end
    endtask

    task dmi_wr(input [6:0] a, input [31:0] d);
        begin
            shift_dr(41, {a, d, 2'd2});
            idle(6);
        end
    endtask

    reg [31:0] v;
    task dmi_rd(input [6:0] a);
        begin
            shift_dr(41, {a, 32'b0, 2'd1});
            idle(6);
            shift_dr(41, 41'b0);
            if (got[1:0] != 2'd0) check(1'b0, "DMI op came back busy");
            v = got[33:2];
            idle(6);
        end
    endtask

    task sb_wr(input [31:0] a, input [31:0] d);
        begin dmi_wr(A_SBCS, SBCS_WR); dmi_wr(A_SBA, a); dmi_wr(A_SBD, d); end
    endtask
    task sb_rd(input [31:0] a);
        begin dmi_wr(A_SBCS, SBCS_RD); dmi_wr(A_SBA, a); dmi_rd(A_SBD); end
    endtask

    task halt_hart;
        integer g;
        begin
            dmi_wr(A_DMCTL, 32'h8000_0001);
            g = 0; v = 0;
            while (!v[9] && g < 100) begin dmi_rd(A_DMSTAT); g = g + 1; end
            if (!v[9]) check(1'b0, "hart did not halt");
            dmi_wr(A_DMCTL, 32'h0000_0001);
        end
    endtask

    task resume_hart;
        integer g;
        begin
            dmi_wr(A_DMCTL, 32'h4000_0001);
            g = 0; v = 0;
            while (!v[17] && g < 100) begin dmi_rd(A_DMSTAT); g = g + 1; end
            if (!v[17]) check(1'b0, "hart did not resume");
        end
    endtask

    task dma_wait_done(input [8*16-1:0] what);
        integer g;
        reg busy;
        begin
            busy = 1'b1; g = 0;
            while (busy && g < 100) begin
                resume_hart;
                idle(400);
                halt_hart;
                sb_rd(DMA_STAT);
                busy = v[0];
                g = g + 1;
            end
            check(!busy && v[1] && !v[2], what);
            sb_wr(DMA_STAT, 32'h6);
        end
    endtask

    function [15:0] crc16(input [15:0] c, input [7:0] b);
        integer k;
        reg [15:0] x;
        begin
            x = c ^ {b, 8'h00};
            for (k = 0; k < 8; k = k + 1)
                x = x[15] ? ((x << 1) ^ 16'h1021) : (x << 1);
            crc16 = x;
        end
    endfunction

    /* ---------- the image: find its length, word padded ---------- */
    reg [7:0] r_Img [0:16383];
    reg [15:0] r_CRC;
    integer n_Len, w, off, n, n_Bad;
    reg [31:0] r_Word;

    initial begin
        for (w = 0; w < 16384; w = w + 1) r_Img[w] = 8'hFF;
        $readmemh(`FLASH_HEX, r_Img);
        n_Len = 0;                           // trailing 0xFF is erased flash
        for (w = 0; w < 16384; w = w + 1) if (r_Img[w] !== 8'hFF) n_Len = w + 1;
        n_Len = (n_Len + 3) & ~3;
        r_CRC = 16'hFFFF;
        for (w = 0; w < n_Len; w = w + 1) r_CRC = crc16(r_CRC, r_Img[w]);
        $display("image: %0d bytes, %0d sectors, CRC %04x",
                 n_Len, (n_Len + 4095) / 4096, r_CRC);

        repeat (5) @(posedge r_Clk);
        r_Rst = 1'b0;

        /* the blank boot: junk loads, the core wedges, nobody cares */
        fork : boot0
            @(posedge w_Done) disable boot0;
            begin repeat (200000) @(posedge r_Clk); disable boot0; end
        join
        check(w_Done, "boot (of the blank flash) never finished");

        /* JTAG: halt the wedged core and park it */
        tap_reset;
        shift_ir(5'h01);
        shift_dr(32, 41'b0);
        check(got[31:0] == 32'h1525_6001, "IDCODE");
        shift_ir(5'h11);                     // DMI from here on
        dmi_wr(A_DMCTL, 32'h0000_0001);      // dmactive
        halt_hart;
        sb_wr(A_STUB, C_STUB);
        dmi_wr(A_DATA0, A_STUB);
        dmi_wr(A_CMD, 32'h0023_07b1);        // dpc = the stub
        dmi_rd(A_ACS);
        check(v[12:8] == 5'd0, "abstractcs: no cmderr, not busy");

        /* erase what the image needs, then stage and program it in
           2 KB chunks, one CRC chained across them */
        sb_wr(DMA_DST, 32'h0);
        sb_wr(DMA_LEN, (n_Len + 4095) / 4096);
        sb_wr(DMA_CTRL, 32'h8000_0005);      // start | ERASE
        dma_wait_done("ERASE");

        sb_wr(DMA_CRC, 32'hFFFF);
        for (off = 0; off < n_Len; off = off + 2048) begin
            n = (n_Len - off < 2048) ? n_Len - off : 2048;
            dmi_wr(A_SBCS, SBCS_WR_INC);
            dmi_wr(A_SBA, A_DATA);
            for (w = off; w < off + n; w = w + 4)
                dmi_wr(A_SBD, {r_Img[w+3], r_Img[w+2], r_Img[w+1], r_Img[w]});
            sb_wr(DMA_SRC, A_DATA);
            sb_wr(DMA_DST, off);
            sb_wr(DMA_LEN, n);
            sb_wr(DMA_CTRL, 32'h8000_0014);  // start | CRC | FLASH_PG
            dma_wait_done("FLASH_PG");
        end
        sb_rd(DMA_CRC);
        check(v[15:0] == r_CRC, "programmed bytes CRC");

        /* verify: read every byte back through the flash pins */
        sb_wr(DMA_CRC, 32'hFFFF);
        for (off = 0; off < n_Len; off = off + 2048) begin
            n = (n_Len - off < 2048) ? n_Len - off : 2048;
            sb_wr(DMA_SRC, off);
            sb_wr(DMA_DST, A_DATA);
            sb_wr(DMA_LEN, n);
            sb_wr(DMA_CTRL, 32'h8000_0012);  // start | CRC | FLASH_RD
            dma_wait_done("FLASH_RD");
        end
        sb_rd(DMA_CRC);
        check(v[15:0] == r_CRC, "read-back CRC");
        dmi_rd(A_SBCS);
        check(v[14:12] == 3'd0 && !v[22], "no sberror, no sbbusyerror");
        check(dut.u_flash.r_Viol == 0, "flash model: no protocol violation");

        /* the reset pin: the loader boots the image it just received,
           and from here on everything RV_BOOT_SW_tb checks must hold */
        n_CS_Boot = 0;
        r_Rst = 1'b1;
        repeat (10) @(posedge r_Clk);
        r_Rst = 1'b0;
        fork : boot1
            @(posedge w_Done) disable boot1;
            begin repeat (200000) @(posedge r_Clk); disable boot1; end
        join
        check(w_Done, "boot of the flashed image never finished");
        check(n_CS_Boot == 1, "the boot load was not exactly one flash command");

        /* code SRAM against the flash */
        n_Bad = 0;
        for (w = 0; w < 512; w = w + 1) begin
            r_Word = {dut.u_flash.r_Mem[4*w+3], dut.u_flash.r_Mem[4*w+2],
                      dut.u_flash.r_Mem[4*w+1], dut.u_flash.r_Mem[4*w]};
            if (dut.u_chip.u_soc.u_code.u_m.mem[w] !== r_Word) n_Bad = n_Bad + 1;
        end
        check(n_Bad == 0, "the code SRAM differs from the flash");

        /* the transcript, then a little more for anything extra */
        n_HB = 0; n_Blip = 0;
        fork : text
            wait (n_Chars >= N_TEXT) disable text;
            begin repeat (3000000) @(posedge r_Clk); disable text; end
        join
        repeat (20 * P_BIT) @(posedge r_Clk);
        check(n_Chars == N_TEXT, "UART0 did not send exactly the transcript length");
        check(r_Text == c_TEXT, "UART0 transcript is wrong");
        $display("UART0: %0d characters", n_Chars);

        /* GPIO: the park code inside the chip (pin 15 carries TDO here) */
        check(dut.u_chip.w_GPIO_Out[15:8] == 8'h0,
              "a trap parked the chip (code on GPIO [15:8])");
        check(n_HB >= 3, "the os heartbeat did not keep flipping GPIO 0");
        check(n_Blip >= 1, "overlay 1 never blipped GPIO 1");

        /* what the SPI devices saw */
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

    initial begin
        #80_000_000;                         // 80 ms and still not done
        $display("FAIL timeout");
        $finish;
    end

endmodule
