// SPDX-License-Identifier: AGPL-3.0-or-later
// Receives the ESP32's measurements over SPI (mode 0, up to 5 MHz): converter voltages, battery and adapter state.
// Frame: A5, port A mV (2), port B mV (2), battery mV (2), charge %, flags, sum of the first 9 bytes. Low bytes first.
// The values read as 0 if no good frame has arrived for 1 s.
`default_nettype none
module monitor #(parameter CLOCK_HZ = 60_000_000) (
    input  wire clk, rst,
    input  wire sck, mosi, cs_n,
    output wire [31:0] ports, battery          // battery = {valid, flags[6:0], charge, mV}
);
    reg [2:0] sck_s, cs_s; reg [1:0] mo_s;
    always @(posedge clk) begin sck_s <= {sck_s[1:0], sck}; cs_s <= {cs_s[1:0], cs_n}; mo_s <= {mo_s[0], mosi}; end
    reg [79:0] sh; reg [6:0] bits; reg [7:0] sum;
    reg [63:0] values; reg valid = 0; reg [26:0] age;
    always @(posedge clk) begin
        if (rst) begin valid <= 0; age <= 0; bits <= 0; sum <= 0; end
        else begin
            if (age == CLOCK_HZ) valid <= 0; else age <= age + 1;
            if (cs_s[1]) begin
                bits <= 0; sum <= 0;
                if (!cs_s[2] && bits == 80 && sh[79:72] == 8'hA5 && sum == sh[7:0]) begin values <= sh[71:8]; valid <= 1; age <= 0; end
            end else if (sck_s[2:1] == 2'b01 && bits != 127) begin
                sh <= {sh[78:0], mo_s[1]}; bits <= bits + 1;
                if (bits[2:0] == 7 && bits < 72) sum <= sum + {sh[6:0], mo_s[1]};
            end
        end
    end
    // values, first byte on top: A low, A high, B low, B high, battery low, battery high, charge, flags
    assign ports   = valid ? {values[39:32], values[47:40], values[55:48], values[63:56]} : 32'd0;
    assign battery = valid ? {1'b1, values[6:0], values[15:8], values[23:16], values[31:24]} : 32'd0;
endmodule
`default_nettype wire
