// RV_SD_MODEL
// An SD card in SPI mode, enough of one for the driver in ovl_sd.c:
// SPI mode 0, byte framed, commands answered after one Ncr byte of 0xFF.
//   CMD0   R1 0x01 (idle)
//   CMD8   R1 0x01 + the R7 echo 00 00 01 <arg low byte>
//   CMD55  R1 0x01
//   ACMD41 R1 0x01 the first time (busy), 0x00 after - two loop turns
//   CMD17  R1 0x00, a gap byte, the 0xFE token, 512 data bytes, CRC-16
//   CMD24  R1 0x00, then the card waits for the host's 0xFE token, 512
//          data bytes and CRC-16; it checks the CRC (same polynomial,
//          seed 0), answers the data response (0x05 accepted, 0x0B CRC
//          error), holds two busy bytes of 0x00, stores the block and
//          remembers its address
//   anything else R1 0x04 (illegal command)
// Block content read back is the stored block when the address matches
// the last write; otherwise deterministic: byte i of the block at arg A
// is A[7:0] ^ i[7:0]. The trailing CRC-16 is the real SD data CRC
// (CCITT polynomial 0x1021, init 0), computed as the bytes go out, so
// the driver's hardware CRC check is against an honestly computed sum.
// Command CRCs are not checked, like a real card in SPI mode.
//
// For the testbench: n_Pre_Clocks counts SCK rising edges seen with CS
// high before the first select (the spec asks for 74), r_Saw_* flag the
// init commands, n_Block_Reads counts CMD17s, n_Block_Writes counts
// completed CMD24s and r_WCRC_OK says the written CRC matched.
`timescale 1ns / 1ps
module RV_SD_MODEL (
    input  i_SCK,
    input  i_CS_N,
    input  i_MOSI,
    output o_MISO
);
    /* CRC-16, polynomial 0x1021, one byte */
    function [15:0] f_Crc(input [15:0] c, input [7:0] b);
        integer k;
        reg [15:0] t;
        begin
            t = c ^ {b, 8'h00};
            for (k = 0; k < 8; k = k + 1)
                t = t[15] ? (t << 1) ^ 16'h1021 : t << 1;
            f_Crc = t;
        end
    endfunction

    function [7:0] f_Data(input [31:0] a, input [31:0] i);
        f_Data = a[7:0] ^ i[7:0];
    endfunction

    /* ---------- the byte engine, mode 0 ---------- */
    reg [7:0] r_Tx = 8'hFF;      // shifting out, MSB on MISO
    reg [7:0] r_Next = 8'hFF;    // the byte after this one
    reg [6:0] r_Sh;              // MOSI bits so far
    reg [2:0] r_Bit = 3'd0;
    assign o_MISO = (i_CS_N === 1'b0) ? r_Tx[7] : 1'b1;

    /* ---------- the card ---------- */
    localparam S_IDLE = 0, S_CMD = 1, S_RESP = 2, S_GAP = 3,
               S_DATA = 4, S_CRC = 5, S_WTOKEN = 6, S_WDATA = 7,
               S_WCRC = 8, S_BUSY = 9;
    integer    r_State = S_IDLE;
    reg [47:0] r_Cmd;
    integer    r_CmdCnt, r_RespN, r_RespLen, r_DatI, r_CrcI, r_BusyN;
    reg [7:0]  r_Resp [0:7];
    reg [31:0] r_Arg;
    reg [15:0] r_Crc;
    reg        r_Do_Data = 1'b0, r_Do_Write = 1'b0, r_Ready = 1'b0;

    /* the one block the card stores */
    reg [7:0]  r_Blk [0:511];
    reg [31:0] r_WLBA;
    reg        r_Has_Blk = 1'b0;

    /* observation for the testbench */
    integer n_Pre_Clocks = 0, n_Block_Reads = 0, n_Block_Writes = 0;
    reg r_Saw_CMD0 = 1'b0, r_Saw_CMD8 = 1'b0, r_Saw_ACMD41 = 1'b0;
    reg r_WCRC_OK = 1'b0;
    reg r_Ever_Sel = 1'b0;

    task do_cmd(input [5:0] op, input [31:0] arg);
        begin
            r_Arg      = arg;
            r_Do_Data  = 1'b0;
            r_Do_Write = 1'b0;
            r_RespLen  = 1;
            case (op)
            6'd0:  begin r_Resp[0] = 8'h01; r_Saw_CMD0 = 1'b1; r_Ready = 1'b0; end
            6'd8:  begin
                r_Resp[0] = 8'h01;
                r_Resp[1] = 8'h00; r_Resp[2] = 8'h00;
                r_Resp[3] = 8'h01; r_Resp[4] = arg[7:0];
                r_RespLen = 5;
                r_Saw_CMD8 = 1'b1;
            end
            6'd55: r_Resp[0] = 8'h01;
            6'd41: if (r_Ready) begin
                       r_Resp[0] = 8'h00; r_Saw_ACMD41 = 1'b1;
                   end else begin
                       r_Resp[0] = 8'h01; r_Ready = 1'b1;
                   end
            6'd17: begin
                r_Resp[0] = 8'h00;
                r_Do_Data = 1'b1;
                n_Block_Reads = n_Block_Reads + 1;
            end
            6'd24: begin
                r_Resp[0]  = 8'h00;
                r_Do_Write = 1'b1;
            end
            default: r_Resp[0] = 8'h04;      // illegal command
            endcase
        end
    endtask

    task idle_byte(input [7:0] b);           // watch for a command start
        if (b[7:6] == 2'b01) begin
            r_Cmd    = {40'h0, b};
            r_CmdCnt = 1;
            r_State  = S_CMD;
        end
    endtask

    task process(input [7:0] b);             // b done; pick the next out
        begin
            r_Next = 8'hFF;
            case (r_State)
            S_CMD: begin
                r_Cmd    = {r_Cmd[39:0], b};
                r_CmdCnt = r_CmdCnt + 1;
                if (r_CmdCnt == 6) begin     // this slot is the Ncr 0xFF
                    do_cmd(r_Cmd[45:40], r_Cmd[39:8]);
                    r_State = S_RESP;
                    r_RespN = 0;
                end
            end
            S_RESP:
                if (r_RespN < r_RespLen) begin
                    r_Next  = r_Resp[r_RespN];
                    r_RespN = r_RespN + 1;
                end else if (r_Do_Data) begin
                    r_State = S_GAP;         // one byte of air, then data
                end else if (r_Do_Write) begin
                    r_State = S_WTOKEN;      // the host's token comes next
                end else begin
                    r_State = S_IDLE;
                    idle_byte(b);
                end
            S_GAP: begin
                r_Next  = 8'hFE;             // the data token
                r_State = S_DATA;
                r_DatI  = 0;
                r_Crc   = 16'h0000;          // SD data CRC seeds at 0
            end
            S_DATA: begin
                r_Next = (r_Has_Blk && r_Arg == r_WLBA)
                         ? r_Blk[r_DatI] : f_Data(r_Arg, r_DatI);
                r_Crc  = f_Crc(r_Crc, r_Next);
                r_DatI = r_DatI + 1;
                if (r_DatI == 512) begin
                    r_State = S_CRC;
                    r_CrcI  = 0;
                end
            end
            S_CRC: begin
                r_Next = r_CrcI == 0 ? r_Crc[15:8] : r_Crc[7:0];
                r_CrcI = r_CrcI + 1;
                if (r_CrcI == 2)
                    r_State = S_IDLE;
            end
            S_WTOKEN:                        // 0xFF filler until the token
                if (b == 8'hFE) begin
                    r_State = S_WDATA;
                    r_DatI  = 0;
                    r_Crc   = 16'h0000;      // SD data CRC seeds at 0
                end
            S_WDATA: begin
                r_Blk[r_DatI] = b;
                r_Crc  = f_Crc(r_Crc, b);
                r_DatI = r_DatI + 1;
                if (r_DatI == 512) begin
                    r_State = S_WCRC;
                    r_CrcI  = 0;
                end
            end
            S_WCRC: begin
                r_CrcI = r_CrcI + 1;
                if (r_CrcI == 1)
                    r_WCRC_OK = (b == r_Crc[15:8]);
                else begin
                    r_WCRC_OK = r_WCRC_OK && (b == r_Crc[7:0]);
                    r_Next    = r_WCRC_OK ? 8'h05 : 8'h0B;  // data response
                    r_WLBA    = r_Arg;
                    r_Has_Blk = 1'b1;
                    n_Block_Writes = n_Block_Writes + 1;
                    r_State = S_BUSY;
                    r_BusyN = 0;
                end
            end
            S_BUSY:                          // two busy bytes, then free
                if (r_BusyN < 2) begin
                    r_Next  = 8'h00;
                    r_BusyN = r_BusyN + 1;
                end else
                    r_State = S_IDLE;
            default: idle_byte(b);
            endcase
        end
    endtask

    always @(posedge i_SCK)
        if (i_CS_N === 1'b0) begin
            r_Ever_Sel <= 1'b1;
            if (r_Bit == 3'd7) begin
                process({r_Sh, i_MOSI});
                r_Bit <= 3'd0;
            end else begin
                r_Sh  <= {r_Sh[5:0], i_MOSI};
                r_Bit <= r_Bit + 3'd1;
            end
        end else if (!r_Ever_Sel)
            n_Pre_Clocks = n_Pre_Clocks + 1;

    always @(negedge i_SCK)
        if (i_CS_N === 1'b0)
            r_Tx <= (r_Bit == 3'd0) ? r_Next : {r_Tx[6:0], 1'b1};

    always @(negedge i_CS_N) begin
        r_Bit  <= 3'd0;
        r_Tx   <= 8'hFF;
        r_Next <= 8'hFF;
    end
endmodule
