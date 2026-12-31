// SPDX-License-Identifier: AGPL-3.0-or-later
// Command decoder, registers and port pins. See docs/PROTOCOL.md.
//
// Everything here runs from clk (60 MHz, from the USB PHY) except the safety timer, which has its own clock.
`default_nettype none
module bitjig_core #(
    parameter CLOCK_HZ = 60_000_000,
    parameter LA_BITS  = 15,             // 32768 samples
    parameter STRETCH_CYCLES = CLOCK_HZ / 40, // longest an I2C target may hold the clock: 25 ms
    parameter SAFE_CYCLES = 75_000_000   // 3 s of safe_clk
) (
    input  wire        clk,
    input  wire        usb_reset,        // not configured: hold everything off
    // command bytes from the host, reply bytes to the host
    input  wire [7:0]  rx_data,
    input  wire        rx_valid,
    output wire        rx_ready,
    output wire [7:0]  tx_data,
    output wire        tx_valid,
    output wire        tx_last,
    input  wire        tx_ready,
    // port pins: dir turns the level shifter, oe turns on the FPGA output
    output wire [15:0] pin_dir,
    output wire [15:0] pin_oe,
    output wire [15:0] pin_out,
    input  wire [15:0] pin_in,
    // each port's internal I2C bus: 1 pulls the line low
    output wire [1:0]  aux_scl_low,
    output wire [1:0]  aux_sda_low,
    input  wire [1:0]  aux_scl,
    input  wire [1:0]  aux_sda,
    output wire [5:0]  power,
    input  wire [1:0]  fault_n,
    input  wire [31:0] mon_ports, mon_battery,   // the ESP32's measurements
    input  wire        safe_clk
);
    localparam VERSION = 32'h0000_0100;
    localparam OP_REG_READ = 8'h01, OP_REG_WRITE = 8'h02, OP_UART_TX = 8'h10, OP_UART_RX = 8'h11,
               OP_I2C = 8'h20, OP_SPI = 8'h30, OP_JTAG = 8'h40, OP_LA_READ = 8'h50;
    localparam OK = 0, BAD_OP = 1, BAD_ARG = 2, NO_ROOM = 3, SWITCHED_OFF = 4;

    // ------------------------------------------------------------ safety timer
    // cmd_done flips after every complete command. If it stops flipping, off goes high and everything is let go,
    // even if clk itself has stopped.
    reg cmd_done = 0;
    wire off;
    safety_timer #(.CYCLES(SAFE_CYCLES)) safety(.clk(safe_clk), .toggle(cmd_done), .off(off));
    reg [1:0] off_s = 2'b11;
    always @(posedge clk) off_s <= {off_s[0], off};
    wire rst = usb_reset | off_s[1];

    // ------------------------------------------------------------ command header
    localparam S_HEAD = 0, S_CHECK = 1, S_REPLY = 2, S_RUN = 3, S_DRAIN = 4, S_LOST = 5;
    reg [2:0]  state = S_HEAD;
    reg [2:0]  n;                         // header byte counter
    reg [7:0]  op;
    reg [15:0] len, left;                 // payload length, payload bytes still to come
    reg [31:0] arg;
    reg [15:0] rlen, rleft;               // reply length, reply bytes still to go
    reg [7:0]  status;

    wire        run = state == S_RUN;
    wire        pay_valid = run && rx_valid && left != 0;
    wire        pay_take;                 // the active engine accepts a payload byte
    wire [7:0]  out_data;                 // the active engine's reply byte
    wire        out_valid;
    wire        fifo_ready;
    wire        out_take = run && out_valid && fifo_ready && rleft != 0;

    // ------------------------------------------------------------ registers
    reg [5:0]  r_power;
    reg [7:0]  r_mode /* verilator public_flat_rd */;
    reg [15:0] r_gdir, r_gout;
    reg [18:0] r_uart;
    reg [15:0] r_i2c;
    reg [17:0] r_spi, r_jtag;
    reg [31:0] r_la_div, r_la_level, r_la_edge;
    reg [LA_BITS:0] r_la_len, r_la_pre;
    reg [2:0]  la_cmd;
    reg        tripped = 0, clear_trip, clear_lost, clear_frame;
    wire [2:0] la_state;
    wire [LA_BITS:0] la_count;
    wire [11:0] urx_level, utx_level;
    wire       uart_lost, uart_frame;
    reg [15:0] pin_s0, pins;
    reg [1:0]  fault_s0, fault_s;
    always @(posedge clk) begin
        pin_s0 <= pin_in;  pins <= pin_s0;
        fault_s0 <= ~fault_n; fault_s <= fault_s0;
    end

    reg [31:0] rdata;
    always @(posedge clk)
        case (arg[7:0])
            8'h00: rdata <= 32'hB17A_0001;
            8'h04: rdata <= VERSION;
            8'h08: rdata <= CLOCK_HZ;
            8'h0C: rdata <= 1 << LA_BITS;
            8'h10: rdata <= {uart_frame, uart_lost, tripped, mon_battery[26], fault_s};
            8'h20: rdata <= r_power;
            8'h24: rdata <= r_mode;
            8'h28: rdata <= r_gdir;
            8'h2C: rdata <= r_gout;
            8'h30: rdata <= pins;
            8'h34: rdata <= mon_ports;
            8'h38: rdata <= mon_battery;
            8'h40: rdata <= r_uart;
            8'h44: rdata <= {4'b0, utx_level, 4'b0, urx_level};
            8'h48: rdata <= r_i2c;
            8'h4C: rdata <= r_spi;
            8'h50: rdata <= r_jtag;
            8'h60: rdata <= la_state;
            8'h64: rdata <= r_la_div;
            8'h68: rdata <= r_la_level;
            8'h6C: rdata <= r_la_edge;
            8'h70: rdata <= r_la_len;
            8'h74: rdata <= r_la_pre;
            8'h78: rdata <= la_count;
            default: rdata <= 0;
        endcase

    // register writes: the four payload bytes, then one write
    reg [31:0] wdata;
    reg        wr;
    always @(posedge clk) begin
        wr <= run && op == OP_REG_WRITE && pay_valid && left == 1;
        if (run && op == OP_REG_WRITE && pay_valid) wdata <= {rx_data, wdata[31:8]};
    end
    always @(posedge clk) begin
        la_cmd <= 0; clear_trip <= 0; clear_lost <= 0; clear_frame <= 0;
        if (off_s == 2'b01 && (|r_power || |r_mode)) tripped <= 1;
        else if (clear_trip) tripped <= 0;
        if (rst) begin
            r_power <= 0; r_mode <= 0; r_gdir <= 0; r_gout <= 0;
            r_uart <= CLOCK_HZ / 115200 - 1; r_i2c <= CLOCK_HZ / 400000 - 1;
            r_spi <= CLOCK_HZ / 2000000 - 1; r_jtag <= CLOCK_HZ / 2000000 - 1;
            r_la_div <= 0; r_la_level <= 0; r_la_edge <= 0; r_la_len <= 1 << LA_BITS; r_la_pre <= 0;
        end else if (wr)
            case (arg[7:0])
                8'h14: {clear_frame, clear_lost, clear_trip} <= wdata[5:3];
                8'h20: r_power <= wdata[5:0];
                8'h24: r_mode <= wdata[7:0];
                8'h28: r_gdir <= wdata[15:0];
                8'h2C: r_gout <= wdata[15:0];
                8'h40: r_uart <= {wdata[18:16], wdata[15:0] < 7 ? 16'd7 : wdata[15:0]};
                8'h48: r_i2c <= wdata[15:0];
                8'h4C: r_spi <= {wdata[17:16], wdata[15:0] < 2 ? 16'd2 : wdata[15:0]};
                8'h50: r_jtag <= {wdata[17:16], wdata[15:0] < 2 ? 16'd2 : wdata[15:0]};
                8'h60: la_cmd <= wdata[2:0];
                8'h64: r_la_div <= wdata;
                8'h68: r_la_level <= wdata;
                8'h6C: r_la_edge <= wdata;
                8'h70: r_la_len <= (wdata == 0 || wdata > (1 << LA_BITS)) ? 1 << LA_BITS : wdata[LA_BITS:0];
                8'h74: r_la_pre <= wdata[LA_BITS:0];
                default: ;
            endcase
    end
    // a switch may only be on while its converter is
    assign power = off ? 6'b0 : {r_power[5:4], r_power[3] & r_power[2], r_power[2], r_power[1] & r_power[0], r_power[0]};

    // ------------------------------------------------------------ command sequencer
    wire arg_reg_ok = arg[31:8] == 0 && arg[1:0] == 0;
    wire [16:0] la_end = arg[15:0] + arg[31:16];
    always @(posedge clk) begin
        if (usb_reset) begin state <= S_HEAD; n <= 0; end
        else case (state)
            S_HEAD: if (rx_valid) begin
                n <= n + 1;
                case (n)
                    0: if (rx_data != 8'hB7) state <= S_LOST;
                    1: op <= rx_data;
                    2: len[7:0] <= rx_data;
                    3: len[15:8] <= rx_data;
                    default: arg <= {rx_data, arg[31:8]};
                endcase
                if (n == 7) state <= S_CHECK;
            end
            S_CHECK: begin
                n <= n + 1;                          // two clocks, so rdata is ready
                if (n == 0) begin
                    left <= len; rlen <= 0; status <= OK;
                    if (len > 1024) status <= BAD_ARG;
                    // held off by the safety timer: only a register read is allowed, and it restarts the timer
                    else if (off_s[1] && op != OP_REG_READ) status <= SWITCHED_OFF;
                    else case (op)
                        OP_REG_READ:  if (len == 0 && arg_reg_ok) rlen <= 4; else status <= BAD_ARG;
                        OP_REG_WRITE: if (len != 4 || !arg_reg_ok) status <= BAD_ARG;
                        OP_UART_TX:   if (len == 0) status <= BAD_ARG; else if (len > 2047 - utx_level) status <= NO_ROOM;
                        OP_UART_RX:   if (len != 0 || arg > 1024) status <= BAD_ARG; else rlen <= urx_level < arg ? urx_level : arg[15:0];
                        OP_I2C:       if (len == 0 || len[0] || arg > 3 || arg == 1) status <= BAD_ARG; else rlen <= len[15:1] + 1;
                        OP_SPI:       if (len == 0 || arg > 1) status <= BAD_ARG; else rlen <= len;
                        OP_JTAG:      if (arg == 0 || arg > 4096 || len != {arg[14:3] + |arg[2:0], 1'b0}) status <= BAD_ARG; else rlen <= len[15:1];
                        OP_LA_READ:   if (len != 0 || arg[31:16] == 0 || arg[31:16] > 16384 || la_state != 4 || la_end > la_count) status <= BAD_ARG;
                                      else rlen <= {arg[30:16], 1'b0};
                        default:      status <= BAD_OP;
                    endcase
                end else begin state <= S_REPLY; n <= 0; end
            end
            S_REPLY: if (fifo_ready) begin
                n <= n + 1;
                if (n == 7) begin rleft <= rlen; state <= status != OK ? S_DRAIN : S_RUN; end
            end
            S_RUN: begin
                if (pay_valid && pay_take) left <= left - 1;
                if (out_take) rleft <= rleft - 1;
                if (left == 0 && rleft == 0 && !wr && !spi_busy) begin state <= S_HEAD; n <= 0; cmd_done <= ~cmd_done; end
            end
            S_DRAIN: begin
                if (rx_valid && left != 0) left <= left - 1;
                if (left == 0) begin state <= S_HEAD; n <= 0; if (status != SWITCHED_OFF) cmd_done <= ~cmd_done; end
            end
            default: ;                               // S_LOST: wait for a USB reset
        endcase
    end
    assign rx_ready = state == S_HEAD || (run && left != 0 && pay_take) || (state == S_DRAIN && left != 0) || state == S_LOST;

    // ------------------------------------------------------------ reply buffer
    reg [7:0] head_byte;
    always @* case (n)
        0: head_byte = 8'h7B;
        1: head_byte = op;
        2: head_byte = rlen[7:0];
        3: head_byte = rlen[15:8];
        4: head_byte = status;
        default: head_byte = 0;
    endcase
    wire head_put = state == S_REPLY;
    fifo #(.WIDTH(9), .BITS(11)) reply(
        .clk(clk), .rst(usb_reset),
        .in_data(head_put ? {n == 7 && rlen == 0, head_byte} : {rleft == 1, out_data}),
        .in_valid(head_put || (run && out_valid && rleft != 0)), .in_ready(fifo_ready),
        .out_data({tx_last, tx_data}), .out_valid(tx_valid), .out_ready(tx_ready), .level());

    // ------------------------------------------------------------ engines
    wire start = state == S_REPLY && n == 7 && fifo_ready && status == OK;      // one clock before S_RUN

    // register read
    reg [1:0] rn;
    always @(posedge clk) if (start) rn <= 0; else if (out_take) rn <= rn + 1;
    wire [7:0] reg_byte = rdata[8*rn +: 8];

    // UART
    wire uart_txd, uart_rxd;
    wire [7:0] urx_data; wire urx_valid;
    uart uart(.clk(clk), .rst(rst), .cfg(r_uart), .enable(uart_on),
        .tx_data(rx_data), .tx_put(pay_valid && op == OP_UART_TX), .tx_level(utx_level),
        .rx_data(urx_data), .rx_valid(urx_valid), .rx_take(out_take && op == OP_UART_RX), .rx_level(urx_level),
        .clear_lost(clear_lost), .clear_frame(clear_frame), .lost(uart_lost), .frame(uart_frame),
        .txd(uart_txd), .rxd(uart_rxd));

    // I2C
    wire i2c_scl_low, i2c_sda_low, i2c_scl, i2c_sda, i2c_take, i2c_valid;
    wire [7:0] i2c_byte;
    reg [1:0] aux_scl0, aux_scl1, aux_sda0, aux_sda1;
    always @(posedge clk) begin aux_scl0 <= aux_scl; aux_scl1 <= aux_scl0; aux_sda0 <= aux_sda; aux_sda1 <= aux_sda0; end
    i2c #(.LIMIT(STRETCH_CYCLES)) i2c(.clk(clk), .rst(rst), .div(r_i2c), .start(start && op == OP_I2C), .steps(len[15:1]),
        .in_data(rx_data), .in_valid(pay_valid && op == OP_I2C), .in_ready(i2c_take),
        .out_data(i2c_byte), .out_valid(i2c_valid), .out_ready(out_take && op == OP_I2C),
        .scl_low(i2c_scl_low), .sda_low(i2c_sda_low), .scl(i2c_scl), .sda(i2c_sda));
    reg [1:0] i2c_bus;                    // kept between commands, so a long transfer can be split
    always @(posedge clk) if (rst) i2c_bus <= 0; else if (start && op == OP_I2C) i2c_bus <= arg[1:0];
    assign i2c_scl = i2c_bus[1] ? aux_scl1[i2c_bus[0]] : i2c_pin_scl;
    assign i2c_sda = i2c_bus[1] ? aux_sda1[i2c_bus[0]] : i2c_pin_sda;
    wire [1:0] i2c_aux = {i2c_bus == 3, i2c_bus == 2};
    assign aux_scl_low = off ? 2'b0 : i2c_aux & {2{i2c_scl_low}};
    assign aux_sda_low = off ? 2'b0 : i2c_aux & {2{i2c_sda_low}};

    // SPI
    wire spi_clk, spi_mosi, spi_miso, spi_cs_n, spi_take, spi_valid, spi_busy;
    wire [7:0] spi_byte;
    spi spi(.clk(clk), .rst(rst), .busy(spi_busy), .cfg(r_spi), .start(start && op == OP_SPI), .keep_cs(arg[0]), .count(len),
        .in_data(rx_data), .in_valid(pay_valid && op == OP_SPI), .in_ready(spi_take),
        .out_data(spi_byte), .out_valid(spi_valid), .out_ready(out_take && op == OP_SPI),
        .sck(spi_clk), .mosi(spi_mosi), .miso(spi_miso), .cs_n(spi_cs_n));

    // JTAG
    wire tck, tms, tdi, tdo, jtag_take, jtag_valid;
    wire [7:0] jtag_byte;
    jtag jtag(.clk(clk), .rst(rst), .div(r_jtag[15:0]), .start(start && op == OP_JTAG), .bits(arg[12:0]),
        .in_data(rx_data), .in_valid(pay_valid && op == OP_JTAG), .in_ready(jtag_take),
        .out_data(jtag_byte), .out_valid(jtag_valid), .out_ready(out_take && op == OP_JTAG),
        .tck(tck), .tms(tms), .tdi(tdi), .tdo(tdo));

    // logic analyser
    wire [7:0] la_byte; wire la_valid;
    analyser #(.BITS(LA_BITS)) analyser(.clk(clk), .rst(rst), .pins(pins), .cmd(la_cmd), .div(r_la_div),
        .level(r_la_level), .edges(r_la_edge), .length(r_la_len), .pre(r_la_pre), .state(la_state), .count(la_count),
        .read_start(start && op == OP_LA_READ), .read_from(arg[LA_BITS-1:0]),
        .out_data(la_byte), .out_valid(la_valid), .out_ready(out_take && op == OP_LA_READ));

    assign pay_take = op == OP_REG_WRITE || op == OP_UART_TX || (op == OP_I2C && i2c_take) || (op == OP_SPI && spi_take) || (op == OP_JTAG && jtag_take);
    assign out_valid = op == OP_REG_READ || (op == OP_UART_RX && urx_valid) || (op == OP_I2C && i2c_valid) || (op == OP_SPI && spi_valid) ||
                       (op == OP_JTAG && jtag_valid) || (op == OP_LA_READ && la_valid);
    assign out_data = op == OP_REG_READ ? reg_byte : op == OP_UART_RX ? urx_data : op == OP_I2C ? i2c_byte : op == OP_SPI ? spi_byte :
                      op == OP_JTAG ? jtag_byte : la_byte;

    // ------------------------------------------------------------ port pins
    // want = drive this pin, value = level. An engine belongs to the port whose mode selects it; port A wins a tie.
    localparam M_GPIO = 1, M_UART = 2, M_I2C = 3, M_SPI = 4, M_JTAG = 5;
    wire [3:0] ma = r_mode[3:0], mb = (r_mode[7:4] == r_mode[3:0] && r_mode[3:0] != M_GPIO) ? 4'd0 : r_mode[7:4];
    wire [7:0] pa = pins[7:0], pb = pins[15:8];
    wire uart_on = ma == M_UART || mb == M_UART;
    assign uart_rxd = ma == M_UART ? pa[1] : mb == M_UART ? pb[1] : 1'b1;
    wire i2c_pin_scl = ma == M_I2C ? pa[0] : mb == M_I2C ? pb[0] : 1'b1;
    wire i2c_pin_sda = ma == M_I2C ? pa[1] : mb == M_I2C ? pb[1] : 1'b1;
    assign spi_miso = ma == M_SPI ? pa[2] : pb[2];
    assign tdo = ma == M_JTAG ? pa[3] : pb[3];
    wire pin_i2c = !i2c_bus[1];

    genvar g;
    generate for (g = 0; g < 2; g = g + 1) begin : port
        wire [3:0] m = g ? mb : ma;
        reg [7:0] want, value;
        always @(posedge clk) begin
            want <= 0; value <= 0;
            if (!rst) case (m)
                M_GPIO: begin want <= r_gdir[8*g +: 8]; value <= r_gout[8*g +: 8]; end
                M_UART: begin want <= 8'b0000_0001; value <= {7'b0, uart_txd}; end
                M_I2C:  begin want <= {6'b0, pin_i2c & i2c_sda_low, pin_i2c & i2c_scl_low}; end
                M_SPI:  begin want <= 8'b0011_1011; value <= {2'b0, 2'b11, spi_cs_n, 1'b0, spi_mosi, spi_clk}; end
                M_JTAG: begin want <= {2'b0, r_jtag[17:16], 4'b0111}; value <= {5'b0, tdi, tms, tck}; end
                default: ;
            endcase
        end
        port_pins pins8(.clk(clk), .off(off), .want(want), .value(value),
            .dir(pin_dir[8*g +: 8]), .oe(pin_oe[8*g +: 8]), .out(pin_out[8*g +: 8]));
    end endgenerate
endmodule

// Turns the level shifter round before the FPGA drives a pin, and only turns it back after the FPGA has let go,
// so the two never drive against each other.
module port_pins(
    input wire clk, off,
    input wire [7:0] want, value,
    output wire [7:0] dir, oe, out
);
    genvar i;
    generate for (i = 0; i < 8; i = i + 1) begin : bit_
        reg [2:0] t = 0;
        reg turned = 0, drive = 0, v = 0;
        always @(posedge clk) begin
            v <= value[i];
            drive <= want[i] & turned & (t == 0);
            if (want[i] != turned) begin
                if (want[i] || !drive) begin turned <= want[i]; t <= 7; end
            end else if (t != 0) t <= t - 1;
        end
        assign dir[i] = turned & ~off;
        assign oe[i] = drive & ~off;
        assign out[i] = v;
    end endgenerate
endmodule

module safety_timer #(parameter CYCLES = 75_000_000) (input wire clk, toggle, output reg off = 1);
    reg [2:0] s = 0;
    reg [31:0] t = 0;
    always @(posedge clk) begin
        s <= {s[1:0], toggle};
        if (s[2] != s[1]) begin t <= 0; off <= 0; end
        else if (t == CYCLES) off <= 1;
        else t <= t + 1;
    end
endmodule

module fifo #(parameter WIDTH = 8, BITS = 11) (
    input wire clk, rst,
    input wire [WIDTH-1:0] in_data, input wire in_valid, output wire in_ready,
    output reg [WIDTH-1:0] out_data, output reg out_valid, input wire out_ready,
    output wire [BITS:0] level
);
    reg [WIDTH-1:0] mem [0:(1<<BITS)-1];
    reg [BITS:0] w = 0, r = 0;
    wire some = w != r;
    wire get = some && (!out_valid || out_ready);
    wire [BITS:0] used = w - r;
    assign in_ready = !used[BITS];
    assign level = used + out_valid;
    always @(posedge clk) begin
        if (in_valid && in_ready) mem[w[BITS-1:0]] <= in_data;
        if (get) out_data <= mem[r[BITS-1:0]];
        if (rst) begin w <= 0; r <= 0; out_valid <= 0; end
        else begin
            if (in_valid && in_ready) w <= w + 1;
            if (get) r <= r + 1;
            if (get) out_valid <= 1; else if (out_ready) out_valid <= 0;
        end
    end
endmodule
`default_nettype wire
