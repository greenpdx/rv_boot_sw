// RV_ACCEL_MODEL
// An ADXL355 3 axis accelerometer on SPI, enough of one for ovl_accel.c.
// SPI mode 0, byte framed. The first byte after CS falls is the command:
// register address in [7:1], R/W in [0] with 1 = read. The address
// steps on every following byte, reads and writes alike (the ADXL355
// always auto increments). Registers:
//   0x00 DEVID_AD 0xAD   0x01 DEVID_MST 0x1D   0x02 PARTID 0xED
//        (0xED is 355 in octal - Analog Devices' joke, kept)
//   0x08..0x10 XDATA3..ZDATA1, 20 bit left justified, 3 bytes an axis,
//        MSB first. The part acts out a scripted motion, one sample per
//        full XDATA3..ZDATA1 read: sample 0 is the classic ovl_accel
//        triple (X +0x01234, Y -256, Z +0x40000), samples 1..2 are
//        quiet (tiny values), samples 3..7 are a shake (X far over
//        0x10000, varying), then quiet again - the sequence ovl_shake
//        records. All zeros until measurement mode is on: the part
//        resets into standby, like the real one.
//   0x2D POWER_CTL, bit 0 standby, resets to 0x01. Writable.
// everything else reads 0, writes elsewhere are accepted and dropped.
// o_DRDY acts the DRDY pin out: in measurement mode a conversion every
// P_ODR_CLKS of i_Clk raises it, and it stays high until the data
// registers are read, like the real part - so it only makes a new edge
// after a read clears it. The chip's DMA takes it as the burst trigger.
// For the testbench: r_Saw_ID flags a DEVID_AD read, n_Data_Reads
// counts data register bytes handed out, r_Power shows POWER_CTL,
// n_DRDY counts the DRDY rises.
`timescale 1ns / 1ps
module RV_ACCEL_MODEL #(
    parameter P_ODR_CLKS = 4096              // clocks a conversion takes
) (
    input  i_Clk,
    input  i_SCK,
    input  i_CS_N,
    input  i_MOSI,
    output o_MISO,
    output o_DRDY
);
    reg [7:0] r_Power  = 8'h01;              // standby out of reset
    reg [7:0] r_Sample = 8'd0;               // which sample of the motion

    /* the conversion clock: DRDY up at each tick, down when the data
       registers are read (r_Sample moved) */
    reg        r_DRDY = 1'b0;
    reg [7:0]  r_Sample_Seen = 8'd0;
    reg [15:0] r_Odr = 16'd0;
    integer    n_DRDY = 0;
    assign o_DRDY = r_DRDY;

    always @(posedge i_Clk) begin
        if (r_Power[0]) begin                // standby: no conversions
            r_Odr  <= 16'd0;
            r_DRDY <= 1'b0;
            r_Sample_Seen <= r_Sample;
        end
        else if (r_Sample != r_Sample_Seen) begin
            r_Sample_Seen <= r_Sample;       // a read took the data
            r_DRDY        <= 1'b0;
        end
        else if (r_Odr == P_ODR_CLKS - 1) begin
            r_Odr <= 16'd0;
            if (!r_DRDY) n_DRDY = n_DRDY + 1;
            r_DRDY <= 1'b1;
        end
        else
            r_Odr <= r_Odr + 16'd1;
    end

    /* the scripted motion: data register a at sample s */
    function [7:0] f_Data(input [7:0] s, input [6:0] a);
        begin
            if (s == 8'd0)                   // the ovl_accel triple
                case (a)
                7'h08:   f_Data = 8'h01;     // X = 0x01234
                7'h09:   f_Data = 8'h23;
                7'h0A:   f_Data = 8'h40;
                7'h0B:   f_Data = 8'hFF;     // Y = 0xFFF00 (-256)
                7'h0C:   f_Data = 8'hF0;
                7'h0D:   f_Data = 8'h00;
                7'h0E:   f_Data = 8'h40;     // Z = 0x40000
                7'h0F:   f_Data = 8'h00;
                default: f_Data = 8'h00;
                endcase
            else if (s >= 8'd3 && s <= 8'd7) // the shake: X huge, varying
                case (a)
                7'h08:   f_Data = 8'h40 | s; // X = 0x4s215
                7'h09:   f_Data = 8'h21;
                7'h0A:   f_Data = 8'h50;
                7'h0B:   f_Data = 8'h80 | s; // Y = -(something big)
                7'h0C:   f_Data = 8'h00;
                7'h0D:   f_Data = 8'h00;
                7'h0E:   f_Data = 8'h0F;     // Z = 0x0F0sA
                7'h0F:   f_Data = s;
                default: f_Data = 8'hA0;     // 7'h10
                endcase
            else                             // quiet: X 16, Y 32, Z 48
                case (a)
                7'h09:   f_Data = 8'h01;
                7'h0C:   f_Data = 8'h02;
                7'h0F:   f_Data = 8'h03;
                default: f_Data = 8'h00;
                endcase
        end
    endfunction

    function [7:0] f_Reg(input [6:0] a);
        begin
            case (a)
            7'h00:   f_Reg = 8'hAD;          // DEVID_AD
            7'h01:   f_Reg = 8'h1D;          // DEVID_MST
            7'h02:   f_Reg = 8'hED;          // PARTID
            7'h2D:   f_Reg = r_Power;
            default: f_Reg = (a >= 7'h08 && a <= 7'h10)
                             ? f_Data(r_Sample, a) : 8'h00;
            endcase
            if (a >= 7'h08 && a <= 7'h10 && r_Power[0])
                f_Reg = 8'h00;               // no data in standby
        end
    endfunction

    reg [7:0] r_Tx = 8'hFF, r_Next = 8'hFF;
    reg [6:0] r_Sh;
    reg [2:0] r_Bit = 3'd0;
    reg       r_Hdr = 1'b1, r_Read = 1'b0;
    reg [6:0] r_Addr;
    reg [7:0] t_B;

    reg     r_Saw_ID = 1'b0;
    integer n_Data_Reads = 0;

    assign o_MISO = (i_CS_N === 1'b0) ? r_Tx[7] : 1'b1;

    task queue(input [6:0] a);               // next byte out: register a
        begin
            r_Next = r_Read ? f_Reg(a) : 8'hFF;
            if (r_Read && a == 7'h00)
                r_Saw_ID = 1'b1;
            if (r_Read && a >= 7'h08 && a <= 7'h10)
                n_Data_Reads = n_Data_Reads + 1;
            if (r_Read && a == 7'h10)        // ZDATA1 out: next sample
                r_Sample = r_Sample + 8'd1;
        end
    endtask

    always @(posedge i_SCK)
        if (i_CS_N === 1'b0) begin
            if (r_Bit == 3'd7) begin
                t_B = {r_Sh, i_MOSI};
                if (r_Hdr) begin
                    r_Hdr  = 1'b0;
                    r_Addr = t_B[7:1];
                    r_Read = t_B[0];
                    queue(r_Addr);
                end else begin
                    if (!r_Read && r_Addr == 7'h2D)
                        r_Power = t_B;
                    r_Addr = r_Addr + 7'd1;  // always auto increments
                    queue(r_Addr);
                end
                r_Bit <= 3'd0;
            end else begin
                r_Sh  <= {r_Sh[5:0], i_MOSI};
                r_Bit <= r_Bit + 3'd1;
            end
        end

    always @(negedge i_SCK)
        if (i_CS_N === 1'b0)
            r_Tx <= (r_Bit == 3'd0) ? r_Next : {r_Tx[6:0], 1'b1};

    always @(negedge i_CS_N) begin
        r_Bit  <= 3'd0;
        r_Tx   <= 8'hFF;
        r_Next <= 8'hFF;
        r_Hdr   = 1'b1;
    end
endmodule
