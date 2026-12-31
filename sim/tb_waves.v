`timescale 1ns/1ps

// Short fixed scenario for the waveforms in docs. The sender follows the
// AXI-Stream rules and the receiver pauses for two cycles.
//   packet 1: 3-byte header A0A1A2, 10-byte payload D0..D9
//   packet 2: no header, 4-byte payload E0..E3
// Build with LAYOUT for the routed netlist, or OLD for the original RTL.
module tb_waves;

    parameter PERIOD_PS = 360;
    reg clk = 0, rst_n = 0;
    always #(PERIOD_PS / 2000.0) clk = ~clk;

    reg valid_insert = 0, valid_in = 0, last_in = 0, ready_out = 1;
    reg [31:0] data_in = 0;
    reg [3:0] keep_in = 0;
    wire [31:0] data_insert = 32'hA0A1A200;
    wire [3:0] keep_insert = 4'b1110;
    wire ready_insert, ready_in, valid_out, last_out;
    wire [31:0] data_out;
    wire [3:0] keep_out;

    axi_stream_insert_header dut (
        .clk(clk), .rst_n(rst_n),
        .valid_in(valid_in), .data_in(data_in), .keep_in(keep_in), .last_in(last_in), .ready_in(ready_in),
        .valid_out(valid_out), .data_out(data_out), .keep_out(keep_out), .last_out(last_out), .ready_out(ready_out),
`ifndef OLD
        .ready_insert(ready_insert),
`endif
        .valid_insert(valid_insert), .data_insert(data_insert), .keep_insert(keep_insert), .byte_insert_cnt(2'd3)
    );
`ifdef OLD
    assign ready_insert = 1'b1;                   // the original has no such port
`endif
`ifdef LAYOUT
    initial $sdf_annotate("pnr/results/delays.sdf", dut);
`endif

    // {last, keep, data}
    reg [36:0] words [0:3];
    initial begin
        words[0] = {1'b0, 4'b1111, 32'hD0D1D2D3};
        words[1] = {1'b0, 4'b1111, 32'hD4D5D6D7};
        words[2] = {1'b1, 4'b1100, 32'hD8D90000};
        words[3] = {1'b1, 4'b1111, 32'hE0E1E2E3};
    end

    integer cycle = 0, sent = 0;
    always @(posedge clk) if (rst_n) begin
        cycle <= cycle + 1;
        if (valid_out && ready_out) $display("cycle %0d: %h keep=%b last=%b", cycle, data_out, keep_out, last_out);
        if (valid_insert && ready_insert) valid_insert <= #(PERIOD_PS / 5000.0) 0;
        else if (cycle == 0) valid_insert <= #(PERIOD_PS / 5000.0) 1;
        if (valid_in && ready_in) sent = sent + 1;
        if (cycle >= 1) begin
            valid_in <= #(PERIOD_PS / 5000.0) sent < 4;
            {last_in, keep_in, data_in} <= #(PERIOD_PS / 5000.0) sent < 4 ? words[sent] : 37'd0;
        end
        ready_out <= #(PERIOD_PS / 5000.0) !(cycle == 4 || cycle == 5);
    end

    reg [8*64-1:0] vcd;
    initial begin
        if (!$value$plusargs("vcd=%s", vcd)) vcd = "waves.vcd";
        $dumpfile(vcd);
        $dumpvars(1, tb_waves);
        repeat (2) @(negedge clk);
        rst_n = 1;
        repeat (15) @(negedge clk);
        $display("payload words accepted: %0d of 4", sent);
        $finish;
    end

endmodule
