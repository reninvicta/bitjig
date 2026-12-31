// SPDX-License-Identifier: AGPL-3.0-or-later
// I2C controller that runs a list of {step, data} pairs. Waits while the target holds SCL low, up to 25 ms.
`default_nettype none
module i2c #(parameter LIMIT = 1_500_000) (
    input wire clk, rst, start,
    input wire [15:0] div,               // clocks per quarter bit - 1
    input wire [14:0] steps,
    input wire [7:0] in_data, input wire in_valid, output wire in_ready,
    output reg [7:0] out_data, output reg out_valid, input wire out_ready,
    output reg scl_low, sda_low, input wire scl, sda
);
    localparam GET_STEP = 0, GET_DATA = 1, RUN = 2, PUT = 3, RESULT = 4, IDLE = 5;
    reg [2:0] st; reg [14:0] left; reg [7:0] step, data; reg [7:0] result;
    reg [3:0] nbit; reg [1:0] q; reg [15:0] t; reg [21:0] w; reg [8:0] sh;
    assign in_ready = st == GET_STEP || st == GET_DATA;
    wire tick = t == div;
    wire txbit = sh[8];

    always @(posedge clk) begin
        if (rst) begin st <= IDLE; scl_low <= 0; sda_low <= 0; out_valid <= 0; result <= 0; end
        else case (st)
            IDLE: if (start) begin st <= GET_STEP; left <= steps; result <= 0; end
            GET_STEP: if (in_valid) begin step <= in_data; st <= GET_DATA; end
            GET_DATA: if (in_valid) begin
                data <= in_data; left <= left - 1; q <= 0; t <= 0; w <= 0; nbit <= 0;
                // 9 bits: data then the target's ACK, or 8 released bits then our own answer
                sh <= step == 2 ? {in_data, 1'b1} : {8'hFF, in_data[0]};
                if (step > 3 || (result != 0 && step != 1)) begin out_data <= 8'hFF; out_valid <= 1; st <= PUT; end
                else st <= RUN;
            end
            RUN: begin
                // q: 0 set SDA while SCL is low, 1 let SCL rise and wait for it, 2 SCL high, 3 end of high
                t <= tick ? 0 : t + 1;
                if (step >= 2) begin
                    if (q == 0) begin scl_low <= 1; if (t == (div >> 1)) sda_low <= !txbit; end
                    if (q == 1) scl_low <= 0;
                    if (q == 1 && !scl) begin t <= 0; w <= w + 1; end       // clock stretching
                    else if (tick) begin
                        q <= q + 1;
                        if (q == 2) begin
                            sh <= {sh[7:0], sda};
                            if (step == 2 && nbit < 8 && txbit && !sda) begin result <= 2; sda_low <= 0; scl_low <= 0; out_data <= 8'hFF; out_valid <= 1; st <= PUT; end
                        end
                        if (q == 3) begin
                            scl_low <= 1; nbit <= nbit + 1;
                            if (nbit == 8) begin
                                out_data <= step == 2 ? sh[0] : sh[8:1]; out_valid <= 1; st <= PUT;
                                if (step == 2 && sh[0]) result <= 3;
                            end
                        end
                    end
                end else if (step == 0) begin                               // start: SDA falls while SCL is high
                    if (q == 0) sda_low <= 0;
                    if (q == 1) scl_low <= 0;
                    if (q == 1 && !scl) begin t <= 0; w <= w + 1; end
                    else if (tick) begin
                        q <= q + 1;
                        if (q == 1 && !sda) begin result <= 2; out_data <= 8'hFF; out_valid <= 1; st <= PUT; end
                        else if (q == 1) sda_low <= 1;
                        if (q == 3) begin scl_low <= 1; out_data <= 0; out_valid <= 1; st <= PUT; end
                    end
                end else begin                                              // stop: SDA rises while SCL is high
                    if (q == 0) begin scl_low <= result != 2 && result != 1; if (t == (div >> 1)) sda_low <= result != 2; end
                    if (q == 1) scl_low <= 0;
                    if (q == 1 && !scl) begin t <= 0; w <= w + 1; end
                    else if (tick) begin
                        q <= q + 1;
                        if (q == 2) sda_low <= 0;
                        if (q == 3) begin out_data <= 0; out_valid <= 1; st <= PUT; end
                    end
                end
                if (w == LIMIT) begin result <= 1; scl_low <= 0; sda_low <= 0; out_data <= 8'hFF; out_valid <= 1; st <= PUT; end
            end
            PUT: if (out_ready) begin
                out_valid <= 0;
                if (left != 0) st <= GET_STEP; else st <= RESULT;
            end
            RESULT: begin
                out_data <= result; out_valid <= 1;
                if (out_valid && out_ready) begin out_valid <= 0; st <= IDLE; end
            end
            default: st <= IDLE;
        endcase
    end
endmodule
`default_nettype wire
