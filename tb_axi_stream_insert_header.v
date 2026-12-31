`timescale 1ns/1ps

// Self-checking testbench. Every accepted input byte goes into a queue in the
// order it must leave, and every output word is compared with that queue.
// Prints PASS, or the first error followed by FAIL.
//
// With LAYOUT defined, the device is the routed netlist with its cell and wire
// delays (32-bit only). See the Makefile.
module tb_axi_stream_insert_header;

    parameter DATA_WD = 32;
    parameter PACKETS = 2000;                     // per traffic pattern
    parameter SEED = 1;
    parameter PERIOD_PS = 10000;
    localparam B = DATA_WD / 8;
    localparam CW = $clog2(B);
    localparam DEPTH = 4096;                      // bytes in flight, far more than the DUT holds

    reg clk = 0;
    reg rst_n = 0;
    always #(PERIOD_PS / 2000.0) clk = ~clk;

    reg valid_in = 0, last_in = 0;
    reg [DATA_WD-1:0] data_in = 0;
    reg [B-1:0] keep_in = 0;
    wire ready_in;
    reg valid_insert = 0;
    reg [DATA_WD-1:0] data_insert = 0;
    reg [B-1:0] keep_insert = 0;
    reg [CW-1:0] byte_insert_cnt = 0;
    wire ready_insert;
    wire valid_out, last_out;
    wire [DATA_WD-1:0] data_out;
    wire [B-1:0] keep_out;
    reg ready_out = 0;

    // Inputs reach the device a little after the clock edge, as they would from
    // another register. This matches the input delay in pnr/constraint.sdc, 20% of
    // the period.
    wire valid_in_d, last_in_d, valid_insert_d, ready_out_d;
    wire [DATA_WD-1:0] data_in_d, data_insert_d;
    wire [B-1:0] keep_in_d, keep_insert_d;
    wire [CW-1:0] byte_insert_cnt_d;
    assign #(PERIOD_PS / 5000.0) {valid_in_d, last_in_d, valid_insert_d, ready_out_d, data_in_d, data_insert_d,
                  keep_in_d, keep_insert_d, byte_insert_cnt_d} =
                 {valid_in, last_in, valid_insert, ready_out, data_in, data_insert,
                  keep_in, keep_insert, byte_insert_cnt};

`ifdef LAYOUT
    axi_stream_insert_header dut (
`else
    axi_stream_insert_header #(.DATA_WD(DATA_WD)) dut (
`endif
        .clk(clk), .rst_n(rst_n),
        .valid_in(valid_in_d), .data_in(data_in_d), .keep_in(keep_in_d), .last_in(last_in_d), .ready_in(ready_in),
        .valid_out(valid_out), .data_out(data_out), .keep_out(keep_out), .last_out(last_out), .ready_out(ready_out_d),
        .valid_insert(valid_insert_d), .data_insert(data_insert_d), .keep_insert(keep_insert_d),
        .byte_insert_cnt(byte_insert_cnt_d), .ready_insert(ready_insert)
    );
`ifdef LAYOUT
    initial $sdf_annotate("pnr/results/delays.sdf", dut);
`endif

    integer seed;
    function integer rnd(input integer n);        // 0 .. n-1
        rnd = $unsigned($random(seed)) % n;
    endfunction

    // Traffic pattern, in percent
    integer p_valid, p_header, p_ready;
    reg running = 0;

    // Sources: change a signal only after it was accepted, as AXI-Stream requires.
    integer pkts_started, words_left, n, k;
    reg [DATA_WD-1:0] junk;

    task random_word;                             // random bytes, including the invalid ones
        for (k = 0; k < B; k = k + 1) junk[8*k +: 8] = rnd(256);
    endtask

    always @(posedge clk) if (running) begin
        if (!valid_in || ready_in) begin
            valid_in <= 0;
            if ((words_left > 0 || pkts_started < PACKETS) && rnd(100) < p_valid) begin
                if (words_left == 0) begin
                    words_left = 1 + rnd(6);
                    pkts_started = pkts_started + 1;
                end
                words_left = words_left - 1;
                n = (words_left == 0) ? 1 + rnd(B) : B;
                random_word;
                valid_in <= 1;
                data_in <= junk;
                keep_in <= ~({B{1'b1}} >> n);
                last_in <= (words_left == 0);
            end
        end
        if (!valid_insert || ready_insert) begin
            valid_insert <= 0;
            if (pkts_started < PACKETS && rnd(100) < p_header) begin
                n = 1 + rnd(B);
                random_word;
                valid_insert <= 1;
                data_insert <= junk;
                keep_insert <= ~({B{1'b1}} >> n);
                byte_insert_cnt <= n[CW-1:0];
            end
        end
        ready_out <= rnd(100) < p_ready;
    end

    // Scoreboard
    reg [7:0] exp_byte [0:DEPTH-1];
    reg exp_last [0:DEPTH-1];
    integer wr, rd, j, nbytes;
    reg hdr_held, in_pkt, out_pkt, stalled;
    reg [DATA_WD-1:0] h_data, s_data;
    reg [B-1:0] h_keep, s_keep;
    reg s_last;
    integer pkts_in, pkts_out, hdrs_used, stalls;
    integer errors = 0;

    task fail(input [8*40-1:0] what);
        begin
            errors = errors + 1;
            if (errors == 1) $display("ERROR at %0t: %0s (data=%h keep=%b last=%b)", $time, what, data_out, keep_out, last_out);
        end
    endtask

    task push(input [DATA_WD-1:0] d, input [B-1:0] kp, input l);
        for (j = B - 1; j >= 0; j = j - 1) if (kp[j]) begin
            exp_byte[wr % DEPTH] = d[8*j +: 8];
            exp_last[wr % DEPTH] = l && (j == 0 || !kp[j-1 >= 0 ? j-1 : 0]);
            wr = wr + 1;
        end
    endtask

    task clear_scoreboard;
        begin
            wr = 0; rd = 0; hdr_held = 0; in_pkt = 0; out_pkt = 0; stalled = 0;
            pkts_in = 0; pkts_out = 0;
        end
    endtask

    always @(posedge clk) if (rst_n) begin
        if (^{valid_out, ready_in, ready_insert} === 1'bx) fail("unknown control signal");

        // Outputs first: a word cannot contain bytes accepted on this same edge.
        if (stalled && (!valid_out || data_out !== s_data || keep_out !== s_keep || last_out !== s_last))
            fail("output changed while stalled");
        if (p_valid == 100 && p_ready == 100 && out_pkt && !valid_out) fail("gap inside a packet");
        stalled = valid_out && !ready_out;
        s_data = data_out; s_keep = keep_out; s_last = last_out;
        if (stalled) stalls = stalls + 1;

        if (valid_out && ready_out) begin
            nbytes = 0;
            for (j = 0; j < B; j = j + 1) nbytes = nbytes + keep_out[j];
            if (nbytes == 0 || keep_out !== ~({B{1'b1}} >> nbytes)) fail("keep_out not left-aligned");
            if (!last_out && nbytes != B) fail("partial word inside a packet");
            for (j = 0; j < nbytes; j = j + 1) begin
                if (rd >= wr) fail("byte that was never sent");
                else begin
                    if (data_out[DATA_WD-1-8*j -: 8] !== exp_byte[rd % DEPTH]) fail("wrong byte");
                    if ((last_out && j == nbytes - 1) !== exp_last[rd % DEPTH]) fail("last_out misplaced");
                    rd = rd + 1;
                end
            end
            out_pkt = !last_out;
            if (last_out) pkts_out = pkts_out + 1;
        end

        if (valid_in && ready_in) begin
            if (!in_pkt) begin
                if (hdr_held) begin push(h_data, h_keep, 1'b0); hdrs_used = hdrs_used + 1; end
                else if (valid_insert) fail("header offered with packet missed");
                hdr_held = 0;
            end
            push(data_in, keep_in, last_in);
            in_pkt = !last_in;
            if (last_in) pkts_in = pkts_in + 1;
        end
        if (valid_insert && ready_insert) begin
            if (hdr_held) fail("second header accepted");
            hdr_held = 1; h_data = data_insert; h_keep = keep_insert;
        end
    end

    task reset_dut;
        begin
            running = 0;
            @(negedge clk) rst_n = 0;
            valid_in = 0; valid_insert = 0; ready_out = 0;
            pkts_started = 0; words_left = 0;
            clear_scoreboard;
            repeat (2) @(negedge clk);
            if (valid_out !== 1'b0) fail("valid_out high in reset");
            rst_n = 1;
        end
    endtask

    integer t;
    task run(input integer v, input integer h, input integer r);
        begin
            reset_dut;
            p_valid = v; p_header = h; p_ready = r;
            running = 1;
            t = 0;
            while (errors == 0 && !(pkts_out == PACKETS && rd == wr) && t < PACKETS * 400) begin
                @(negedge clk);
                t = t + 1;
            end
            if (errors == 0 && (pkts_out != PACKETS || pkts_in != PACKETS)) fail("timeout, packets lost or blocked");
            repeat (4) @(negedge clk);            // nothing may follow the last packet
        end
    endtask

    initial begin
        seed = SEED; hdrs_used = 0; stalls = 0;
        run(100,   0, 100);                       // no headers, full speed
        run(100, 100, 100);                       // header on every packet, full speed
        run(100, 100,  30);                       // slow receiver
        run( 30,   6, 100);                       // slow sender
        run( 60,  10,  60);                       // mixed

        reset_dut;                                // reset in the middle of traffic
        p_valid = 100; p_header = 100; p_ready = 50; running = 1;
        repeat (37) @(negedge clk);
        run( 60,  10,  60);

        if (hdrs_used == 0 || stalls == 0) fail("headers or stalls not exercised");
        $display("DATA_WD=%0d SEED=%0d headers=%0d stalled_cycles=%0d", DATA_WD, SEED, hdrs_used, stalls);
        if (errors == 0) $display("PASS"); else $display("FAIL");
        $finish;
    end

endmodule
