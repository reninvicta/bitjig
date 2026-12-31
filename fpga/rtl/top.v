// SPDX-License-Identifier: AGPL-3.0-or-later
// Pins only. Names match the schematic and constraints/bitjig.lpf.
`default_nettype none
module top(
    input  wire CLK25,
    input  wire ULPI_CLK, ULPI_DIR, ULPI_NXT, output wire ULPI_STP, ULPI_nRST, inout wire [7:0] ULPI_D,
    output wire [7:0] A_DIR, B_DIR, inout wire [7:0] A_IO, B_IO,
    inout  wire A_SCL, A_SDA, B_SCL, B_SDA,
    output wire A_EN, A_SW, A_nRESET, B_EN, B_SW, B_nRESET, input wire A_nFAULT, B_nFAULT,
    input  wire MCU_SCK, MCU_D0, MCU_nCS, output wire MCU_IRQ, MCU_D1, MCU_D2,
    output wire HR_nCS, HR_nRST, HR_CK_P, HR_CK_N, FL_nCS,
    output wire CLK_OUT0, CLK_OUT1, TRIG_OUT, output wire [3:0] PWR_TRIG
);
    wire [7:0] ulpi_o; wire ulpi_oe;
    assign ULPI_D = ulpi_oe ? ulpi_o : 8'bz;
    wire [15:0] oe, out;
    wire [1:0] scl_low, sda_low;
    genvar g;
    generate for (g = 0; g < 8; g = g + 1) begin : io
        assign A_IO[g] = oe[g] ? out[g] : 1'bz;
        assign B_IO[g] = oe[8 + g] ? out[8 + g] : 1'bz;
    end endgenerate
    assign A_SCL = scl_low[0] ? 1'b0 : 1'bz;
    assign A_SDA = sda_low[0] ? 1'b0 : 1'bz;
    assign B_SCL = scl_low[1] ? 1'b0 : 1'bz;
    assign B_SDA = sda_low[1] ? 1'b0 : 1'bz;
    wire usb_on;
    system system(.clk25(CLK25), .ulpi_clk(ULPI_CLK), .ulpi_dir(ULPI_DIR), .ulpi_nxt(ULPI_NXT), .ulpi_stp(ULPI_STP), .ulpi_rst_n(ULPI_nRST),
        .ulpi_data_oe(ulpi_oe), .ulpi_data_o(ulpi_o), .ulpi_data_i(ULPI_D),
        .pin_dir({B_DIR, A_DIR}), .pin_oe(oe), .pin_out(out), .pin_in({B_IO, A_IO}),
        .aux_scl_low(scl_low), .aux_sda_low(sda_low), .aux_scl({B_SCL, A_SCL}), .aux_sda({B_SDA, A_SDA}),
        .power({B_nRESET, A_nRESET, B_SW, B_EN, A_SW, A_EN}), .fault_n({B_nFAULT, A_nFAULT}), .mcu_sck(MCU_SCK), .mcu_mosi(MCU_D0), .mcu_cs_n(MCU_nCS), .configured(usb_on));
    // status for the ESP32's screen
    assign MCU_IRQ = usb_on;
    assign MCU_D1 = A_SW;
    assign MCU_D2 = B_SW;
    // not used yet: capture memory, configuration flash and the auxiliary connector stay off
    assign HR_nCS = 1, HR_nRST = 0, HR_CK_P = 0, HR_CK_N = 1, FL_nCS = 1;
    assign CLK_OUT0 = 0, CLK_OUT1 = 0, TRIG_OUT = 0, PWR_TRIG = 0;
endmodule
`default_nettype wire
