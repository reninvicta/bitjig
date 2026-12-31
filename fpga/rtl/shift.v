// SPDX-License-Identifier: AGPL-3.0-or-later
// SPI and JTAG. A half period lasts at least 3 clocks (10 MHz at 60 MHz).
//
// An edge takes 3 clocks to reach the pin and an input takes 2 clocks to come back, so the input is sampled 5 clocks
// after the clock edge is decided. That reads the level one clock after the edge leaves the pin, which also leaves room for
// the level shifters. The target holds its output until the opposite edge, at least 3 clocks after.
`default_nettype none
module spi(
    input wire clk, rst, start, keep_cs,
    input wire [17:0] cfg,               // {CPOL, CPHA, clocks per half bit - 1}
    input wire [15:0] count,
    input wire [7:0] in_data, input wire in_valid, output wire in_ready,
    output reg [7:0] out_data, output reg out_valid, input wire out_ready,
    output reg sck, mosi, output reg cs_n, input wire miso, output wire busy
);
    localparam IDLE = 0, SETUP = 1, LOAD = 2, SHIFT = 3, PUT = 4, HOLD = 5;
    reg [2:0] st; reg [15:0] left, t; reg [7:0] tx, rx; reg [3:0] edges; reg keep; reg [4:0] late;
    wire tick = t == cfg[15:0]; wire cpha = cfg[16], cpol = cfg[17];
    assign in_ready = st == LOAD;
    assign busy = st != IDLE;
    always @(posedge clk) begin
        t <= tick ? 0 : t + 1;
        late <= {late[3:0], st == SHIFT && tick && edges[0] == cpha};
        if (late[4]) rx <= {rx[6:0], miso};
        if (rst) begin late <= 0; st <= IDLE; cs_n <= 1; sck <= 0; mosi <= 0; out_valid <= 0; end
        else case (st)
            IDLE: begin t <= 0; if (cs_n) sck <= cpol; if (start) begin left <= count; keep <= keep_cs; cs_n <= 0; st <= SETUP; end end
            SETUP: if (tick) st <= LOAD;
            LOAD: begin
                t <= 0;
                if (in_valid) begin left <= left - 1; tx <= in_data; edges <= 0; st <= SHIFT; if (!cpha) mosi <= in_data[7]; end
            end
            SHIFT: if (tick) begin
                sck <= ~sck; edges <= edges + 1;
                // CPHA 0 samples on the first edge of each bit, CPHA 1 on the second
                if (edges[0] == cpha) ;          // sampled later, above
                else if (cpha) begin mosi <= tx[7]; tx <= {tx[6:0], 1'b0}; end
                else begin mosi <= tx[6]; tx <= {tx[6:0], 1'b0}; end
                if (edges == 15) st <= PUT;
            end
            PUT: begin
                t <= 0; out_data <= rx; if (late == 0) out_valid <= 1;
                if (out_valid && out_ready) begin out_valid <= 0; st <= left != 0 ? LOAD : HOLD; end
            end
            HOLD: if (tick) begin if (!keep) cs_n <= 1; st <= IDLE; end
            default: st <= IDLE;
        endcase
    end
endmodule

module jtag(
    input wire clk, rst, start,
    input wire [15:0] div,
    input wire [12:0] bits,
    input wire [7:0] in_data, input wire in_valid, output wire in_ready,
    output reg [7:0] out_data, output reg out_valid, input wire out_ready,
    output reg tck, tms, tdi, input wire tdo
);
    localparam IDLE = 0, GET_TMS = 1, GET_TDI = 2, LOW = 3, HIGH = 4, PUT = 5;
    reg [2:0] st; reg [12:0] left; reg [2:0] b; reg [7:0] m, d, r; reg [15:0] t; reg [4:0] late; reg [2:0] rb;
    wire tick = t == div;
    assign in_ready = st == GET_TMS || st == GET_TDI;
    always @(posedge clk) begin
        t <= tick ? 0 : t + 1;
        late <= {late[3:0], st == LOW && tick};
        if (late[4]) begin r[rb] <= tdo; rb <= rb + 1; end
        if (rst) begin late <= 0; st <= IDLE; tck <= 0; tms <= 1; tdi <= 1; out_valid <= 0; end
        else case (st)
            IDLE: if (start) begin left <= bits; st <= GET_TMS; end
            GET_TMS: if (in_valid) begin m <= in_data; st <= GET_TDI; end
            GET_TDI: if (in_valid) begin d <= in_data; b <= 0; rb <= 0; r <= 0; t <= 0; st <= LOW; tms <= m[0]; tdi <= in_data[0]; end
            LOW: if (tick) begin tck <= 1; st <= HIGH; end
            HIGH: if (tick) begin
                tck <= 0; b <= b + 1; left <= left - 1;
                if (left == 1 || b == 7) st <= PUT;
                else begin tms <= m[b + 3'd1]; tdi <= d[b + 3'd1]; st <= LOW; end
            end
            PUT: begin
                out_data <= r; if (late == 0) out_valid <= 1;
                if (out_valid && out_ready) begin out_valid <= 0; st <= left != 0 ? GET_TMS : IDLE; end
            end
            default: st <= IDLE;
        endcase
    end
endmodule
`default_nettype wire
