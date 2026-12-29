// RV_ACCEL_MODEL
// An ADXL355 3 axis accelerometer on SPI, enough of one for ovl_accel.c.
// SPI mode 0, byte framed. The first byte after CS falls is the command:
// register address in [7:1], R/W in [0] with 1 = read. The address
// steps on every following byte, reads and writes alike (the ADXL355
// always auto increments). Registers:
//   0x00 DEVID_AD 0xAD   0x01 DEVID_MST 0x1D   0x02 PARTID 0xED
//        (0xED is 355 in octal - Analog Devices' joke, kept)
//   0x08..0x10 XDATA3..ZDATA1, a fixed sample, 20 bit left justified,
//        3 bytes an axis, MSB first: X +0x01234, Y -256 (0xFFF00),
//        Z +0x40000. All zeros until measurement mode is on: the part
//        resets into standby, like the real one.
//   0x2D POWER_CTL, bit 0 standby, resets to 0x01. Writable.
// everything else reads 0, writes elsewhere are accepted and dropped.
// For the testbench: r_Saw_ID flags a DEVID_AD read, n_Data_Reads
// counts data register bytes handed out, r_Power shows POWER_CTL.
`timescale 1ns / 1ps
module RV_ACCEL_MODEL (
    input  i_SCK,
    input  i_CS_N,
    input  i_MOSI,
    output o_MISO
);
    reg [7:0] r_Power = 8'h01;               // standby out of reset

    function [7:0] f_Reg(input [6:0] a);
        begin
            case (a)
            7'h00:   f_Reg = 8'hAD;          // DEVID_AD
            7'h01:   f_Reg = 8'h1D;          // DEVID_MST
            7'h02:   f_Reg = 8'hED;          // PARTID
            7'h08:   f_Reg = 8'h01;          // X = 0x01234
            7'h09:   f_Reg = 8'h23;
            7'h0A:   f_Reg = 8'h40;
            7'h0B:   f_Reg = 8'hFF;          // Y = 0xFFF00 (-256)
            7'h0C:   f_Reg = 8'hF0;
            7'h0D:   f_Reg = 8'h00;
            7'h0E:   f_Reg = 8'h40;          // Z = 0x40000
            7'h0F:   f_Reg = 8'h00;
            7'h10:   f_Reg = 8'h00;
            7'h2D:   f_Reg = r_Power;
            default: f_Reg = 8'h00;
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
