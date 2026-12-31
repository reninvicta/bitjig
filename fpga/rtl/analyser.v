// SPDX-License-Identifier: AGPL-3.0-or-later
// 16-channel logic analyser. Samples go round a memory until the trigger, then the rest of the capture is taken.
`default_nettype none
module analyser #(parameter BITS = 15) (
    input wire clk, rst,
    input wire [15:0] pins,
    input wire [2:0] cmd,                // {trigger now, stop, arm}
    input wire [31:0] div, level, edges,
    input wire [BITS:0] length, pre,
    output wire [2:0] state, output reg [BITS:0] count,
    input wire read_start, input wire [BITS-1:0] read_from,
    output wire [7:0] out_data, output wire out_valid, input wire out_ready
);
    localparam IDLE = 0, FILL = 1, WAIT = 2, TAKE = 3, DONE = 4;
    reg [2:0] st; assign state = st;
    reg [15:0] mem [0:(1<<BITS)-1];
    reg [BITS-1:0] wp, first;
    reg [BITS:0] have, left, keep;        // samples stored, samples still to take, samples before the trigger
    reg [31:0] t; reg [15:0] now, last; reg tick, seen, force_;
    wire [15:0] rose = now & ~last, fell = ~now & last;
    wire hit = force_ || (((now ^ level[31:16]) & level[15:0]) == 0 && (edges == 0 || (seen && ((rose & edges[15:0]) | (fell & edges[31:16])) != 0)));
    wire active = st == FILL || st == WAIT || st == TAKE;

    always @(posedge clk) begin
        tick <= 0;
        if (!active) t <= 0;
        else if (t == div) begin t <= 0; tick <= 1; now <= pins; last <= now; end
        else t <= t + 1;
        if (tick && active) begin mem[wp] <= now; wp <= wp + 1; seen <= 1; if (!have[BITS]) have <= have + 1; end
        if (rst) begin st <= IDLE; count <= 0; force_ <= 0; end
        else if (cmd[0]) begin
            wp <= 0; have <= 0; seen <= 0; force_ <= 0; count <= 0; t <= 0; tick <= 0;
            keep <= pre < length ? pre : length - 1; st <= FILL;
        end else begin
            if (cmd[2]) force_ <= 1;
            if (cmd[1] && active) begin
                st <= DONE; count <= have > length ? length : have; first <= wp - (have > length ? length : have);
            end else case (st)
                FILL: if (have >= keep) st <= WAIT;
                WAIT: if (tick && hit) begin left <= length - keep - 1; st <= length - keep == 1 ? DONE : TAKE; if (length - keep == 1) finish; end
                TAKE: if (tick) begin left <= left - 1; if (left == 1) begin st <= DONE; finish; end end
                default: ;
            endcase
        end
    end
    // wp still points at the sample being stored in this clock, so the capture ends just after it
    task finish; begin count <= length; first <= wp + 1 - length[BITS-1:0]; end endtask

    // read back, low byte first
    reg [BITS-1:0] rp; reg [15:0] word; reg [1:0] rs; reg half;
    assign out_valid = rs == 3; assign out_data = half ? word[15:8] : word[7:0];
    always @(posedge clk) begin
        word <= mem[rp];
        if (rst) rs <= 0;
        else if (read_start) begin rp <= first + read_from; rs <= 1; half <= 0; end
        else case (rs)
            1: rs <= 2;
            2: rs <= 3;
            3: if (out_ready) begin half <= ~half; if (half) begin rp <= rp + 1; rs <= 1; end end
            default: ;
        endcase
    end
endmodule
`default_nettype wire
