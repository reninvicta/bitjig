// SPDX-License-Identifier: AGPL-3.0-or-later
// USB core + bitjig core + reset sequencing. No tristate pins here, so it can be simulated as it is.
`default_nettype none
module system #(parameter MS = 25_000) (    // CLK25 clocks per millisecond
    input  wire clk25,
    input  wire ulpi_clk, ulpi_dir, ulpi_nxt,
    output wire ulpi_stp, ulpi_rst_n, ulpi_data_oe,
    output wire [7:0] ulpi_data_o, input wire [7:0] ulpi_data_i,
    output wire [15:0] pin_dir, pin_oe, pin_out, input wire [15:0] pin_in,
    output wire [1:0] aux_scl_low, aux_sda_low, input wire [1:0] aux_scl, aux_sda,
    output wire [5:0] power, input wire [1:0] fault_n,
    input  wire mcu_sck, mcu_mosi, mcu_cs_n,
    output wire configured
);
    // Hold the PHY in reset for 1 ms, then give it 3 ms to start its clock and settle.
    reg [16:0] t = 0;
    reg phy_run = 0, link_run = 0;
    always @(posedge clk25) begin
        if (t != 4 * MS) t <= t + 1;
        if (t == MS) phy_run <= 1;
        if (t == 4 * MS) link_run <= 1;
    end
    assign ulpi_rst_n = phy_run;
    reg [2:0] rs = 3'b111;
    always @(posedge ulpi_clk) rs <= {rs[1:0], !link_run};

    wire [7:0] rx_data, tx_data;
    wire rx_valid, rx_ready, tx_valid, tx_last, tx_ready;
    usb_core usb(.clk(ulpi_clk), .rst(rs[2]), .ulpi_data_i(ulpi_data_i), .ulpi_data_o(ulpi_data_o), .ulpi_data_oe(ulpi_data_oe),
        .ulpi_dir(ulpi_dir), .ulpi_nxt(ulpi_nxt), .ulpi_stp(ulpi_stp),
        .rx_data(rx_data), .rx_valid(rx_valid), .rx_ready(rx_ready), .tx_data(tx_data), .tx_valid(tx_valid), .tx_last(tx_last), .tx_ready(tx_ready),
        .configured(configured), .high_speed());
    wire [31:0] mon_ports, mon_battery;
    monitor monitor(.clk(ulpi_clk), .rst(rs[2]), .sck(mcu_sck), .mosi(mcu_mosi), .cs_n(mcu_cs_n), .ports(mon_ports), .battery(mon_battery));
    bitjig_core core(.clk(ulpi_clk), .usb_reset(!configured),
        .rx_data(rx_data), .rx_valid(rx_valid), .rx_ready(rx_ready), .tx_data(tx_data), .tx_valid(tx_valid), .tx_last(tx_last), .tx_ready(tx_ready),
        .pin_dir(pin_dir), .pin_oe(pin_oe), .pin_out(pin_out), .pin_in(pin_in),
        .aux_scl_low(aux_scl_low), .aux_sda_low(aux_sda_low), .aux_scl(aux_scl), .aux_sda(aux_sda),
        .power(power), .fault_n(fault_n), .mon_ports(mon_ports), .mon_battery(mon_battery), .safe_clk(clk25));
endmodule
`default_nettype wire
