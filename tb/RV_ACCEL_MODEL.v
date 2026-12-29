// RV_ACCEL_MODEL
// A 3 axis accelerometer on SPI, the usual register protocol (LIS3DH
// shaped), SPI mode 0, byte framed. The first byte after CS falls is
// the header: READ << 7 | AUTO_INC << 6 | address[5:0]. Data bytes
// follow, from the addressed register, the address stepping when
// AUTO_INC is set. Registers:
//   0x0F WHO_AM_I  0x33
//   0x28..0x2D     OUT_X_L..OUT_Z_H, a fixed sample, little endian:
//                  X +0x0123, Y 0xFF00 (-256), Z +0x4000
// everything else reads 0. Writes are accepted and dropped.
// For the testbench: r_Saw_Who flags a WHO_AM_I read, n_Out_Reads
// counts output register bytes handed out.
`timescale 1ns / 1ps
module RV_ACCEL_MODEL (
    input  i_SCK,
    input  i_CS_N,
    input  i_MOSI,
    output o_MISO
);
    function [7:0] f_Reg(input [5:0] a);
        case (a)
        6'h0F:   f_Reg = 8'h33;              // WHO_AM_I
        6'h28:   f_Reg = 8'h23;              // X = 0x0123
        6'h29:   f_Reg = 8'h01;
        6'h2A:   f_Reg = 8'h00;              // Y = 0xFF00
        6'h2B:   f_Reg = 8'hFF;
        6'h2C:   f_Reg = 8'h00;              // Z = 0x4000
        6'h2D:   f_Reg = 8'h40;
        default: f_Reg = 8'h00;
        endcase
    endfunction

    reg [7:0] r_Tx = 8'hFF, r_Next = 8'hFF;
    reg [6:0] r_Sh;
    reg [2:0] r_Bit = 3'd0;
    reg       r_Hdr = 1'b1, r_Read = 1'b0, r_Inc = 1'b0;
    reg [5:0] r_Addr;

    reg     r_Saw_Who = 1'b0;
    integer n_Out_Reads = 0;

    assign o_MISO = (i_CS_N === 1'b0) ? r_Tx[7] : 1'b1;

    task queue(input [5:0] a);               // next byte out: register a
        begin
            r_Next = r_Read ? f_Reg(a) : 8'hFF;
            if (r_Read && a == 6'h0F)
                r_Saw_Who = 1'b1;
            if (r_Read && a >= 6'h28 && a <= 6'h2D)
                n_Out_Reads = n_Out_Reads + 1;
        end
    endtask

    always @(posedge i_SCK)
        if (i_CS_N === 1'b0) begin
            if (r_Bit == 3'd7) begin
                if (r_Hdr) begin
                    r_Hdr  = 1'b0;
                    r_Read = r_Sh[6];        // header bit 7
                    r_Inc  = r_Sh[5];        // header bit 6
                    r_Addr = {r_Sh[4:0], i_MOSI};
                    queue(r_Addr);
                end else begin
                    if (r_Inc)
                        r_Addr = r_Addr + 6'd1;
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
