// SPDX-License-Identifier: AGPL-3.0-or-later
// UART with 2 KiB of buffer each way. 8 data bits, optional parity, 1 or 2 stop bits.
`default_nettype none
module uart(
    input wire clk, rst, enable,
    input wire [18:0] cfg,               // {two stop, odd, parity, divider - 1}
    input wire [7:0] tx_data, input wire tx_put, output wire [11:0] tx_level,
    output wire [7:0] rx_data, output wire rx_valid, input wire rx_take, output wire [11:0] rx_level,
    input wire clear_lost, clear_frame, output reg lost, frame,
    output reg txd, input wire rxd
);
    wire [15:0] div = cfg[15:0];
    wire flush = rst | !enable;

    // transmit
    wire [7:0] td; wire tv; reg tt;
    fifo txf(.clk(clk), .rst(flush), .in_data(tx_data), .in_valid(tx_put), .in_ready(), .out_data(td), .out_valid(tv), .out_ready(tt), .level(tx_level));
    reg [15:0] tc; reg [11:0] ts; reg [3:0] tn;
    always @(posedge clk) begin
        tt <= 0;
        if (flush) begin tn <= 0; txd <= 1; tc <= 0; end
        else if (tn == 0) begin
            txd <= 1;
            if (tv && !tt) begin
                // start, data, optional parity, stop bits
                ts <= {2'b11, cfg[16] ? ^td ^ cfg[17] : 1'b1, td, 1'b0};
                tn <= 4'd10 + cfg[16] + cfg[18]; tt <= 1; tc <= 0;
            end
        end else if (tc == 0) begin txd <= ts[0]; ts <= {1'b1, ts[11:1]}; tc <= tc + 1; if (div == 0) tc <= 0; end
        else if (tc == div) begin tc <= 0; tn <= tn - 1; end
        else tc <= tc + 1;
    end

    // receive: sample the middle of each bit
    reg [15:0] rc; reg [3:0] rn; reg [8:0] rs; reg busy, put; reg [7:0] pd; reg old;
    wire room; wire [3:0] nbits = cfg[16] ? 9 : 8;
    fifo rxf(.clk(clk), .rst(flush), .in_data(pd), .in_valid(put), .in_ready(room), .out_data(rx_data), .out_valid(rx_valid), .out_ready(rx_take), .level(rx_level));
    always @(posedge clk) begin
        put <= 0; old <= rxd;
        if (put && !room) lost <= 1; else if (clear_lost) lost <= 0;
        if (clear_frame) frame <= 0;
        if (rst) begin lost <= 0; frame <= 0; end
        if (flush) busy <= 0;
        else if (!busy) begin if (old && !rxd) begin busy <= 1; rc <= {1'b0, div[15:1]}; rn <= 0; end end
        else if (rc != 0) rc <= rc - 1;
        else begin
            rc <= div; rn <= rn + 1;
            if (rn == 0) begin if (rxd) busy <= 0; end                     // a glitch, not a start bit
            else if (rn <= nbits) rs <= {rxd, rs[8:1]};
            else begin
                busy <= 0;
                if (!rxd || (cfg[16] && (^rs ^ cfg[17]))) frame <= 1;
                else begin pd <= cfg[16] ? rs[7:0] : rs[8:1]; put <= 1; end
            end
        end
    end
endmodule
`default_nettype wire
