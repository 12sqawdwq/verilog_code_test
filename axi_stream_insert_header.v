// Inserts an optional header in front of an AXI-Stream packet and closes the
// byte gap between the header and the payload.
//
// Byte order: the most significant byte of a word is sent first.
// Headers and last words are left-aligned, e.g. keep = 4'b1110 for 3 bytes.
module axi_stream_insert_header #(
    parameter DATA_WD = 32,                       // multiple of 8, at least 16
    parameter DATA_BYTE_WD = DATA_WD / 8,         // power of two
    parameter BYTE_CNT_WD = $clog2(DATA_BYTE_WD)
) (
    input clk,
    input rst_n,

    // Payload in
    input valid_in,
    input [DATA_WD-1:0] data_in,
    input [DATA_BYTE_WD-1:0] keep_in,             // all ones except on the last word
    input last_in,
    output ready_in,

    // Header followed by payload
    output reg valid_out,
    output reg [DATA_WD-1:0] data_out,
    output reg [DATA_BYTE_WD-1:0] keep_out,
    output reg last_out,
    input ready_out,

    // Header in, at most one word per packet
    input valid_insert,
    input [DATA_WD-1:0] data_insert,
    input [DATA_BYTE_WD-1:0] keep_insert,
    input [BYTE_CNT_WD-1:0] byte_insert_cnt,      // header bytes, 0 means a full word
    output ready_insert
);

    // Header waiting for the next packet.
    reg hdr_valid;
    reg [DATA_WD-1:0] hdr_data;
    reg [DATA_BYTE_WD-1:0] hdr_keep;
    reg [BYTE_CNT_WD-1:0] hdr_cnt;

    // Bytes of the current packet that did not fit in the previous output word.
    reg in_packet;
    reg flush;                                    // only the carried bytes are left to send
    reg [DATA_WD-1:0] carry_data;
    reg [DATA_BYTE_WD-1:0] carry_keep;

    // Alignment of the current packet, or of the next one between packets. Loaded
    // before the first payload word, so no logic is needed to select it.
    reg [DATA_BYTE_WD-1:0] lead_keep;             // output bytes filled by the header or carried bytes
    reg [DATA_BYTE_WD-1:0] turn;                  // one-hot: bit n rotates the payload by n bytes
    localparam [DATA_BYTE_WD-1:0] TURN_0 = 1;

    wire out_free = ~valid_out | ready_out;

    // A header offered together with the first payload word belongs to that packet.
    wire wait_header = ~in_packet & ~hdr_valid & valid_insert;

    assign ready_insert = ~hdr_valid;
    assign ready_in = out_free & ~flush & ~wait_header;

    wire take_in = valid_in & ready_in;
    wire take_insert = valid_insert & ready_insert;

    // Rotate the payload word right. Its first bytes land after the leading bytes
    // and go out now. The rest wrap around to the front and are carried over.
    wire [2*DATA_WD-1:0] twice_data = {data_in, data_in};
    wire [2*DATA_BYTE_WD-1:0] twice_keep = {keep_in, keep_in};
    reg [DATA_WD-1:0] turned_data;
    reg [DATA_BYTE_WD-1:0] turned_keep;
    integer n;
    always @* begin
        turned_data = {DATA_WD{1'b0}};
        turned_keep = {DATA_BYTE_WD{1'b0}};
        for (n = 0; n < DATA_BYTE_WD; n = n + 1) begin
            turned_data = turned_data | (twice_data[8*n +: DATA_WD] & {DATA_WD{turn[n]}});
            turned_keep = turned_keep | (twice_keep[n +: DATA_BYTE_WD] & {DATA_BYTE_WD{turn[n]}});
        end
    end

    // Valid bytes are left-aligned, so bytes are left over only if the first one is.
    wire spill = lead_keep[DATA_BYTE_WD-1] & turned_keep[DATA_BYTE_WD-1];

    wire [DATA_WD-1:0] lead_data = (in_packet | flush) ? carry_data : hdr_data;
    wire [DATA_WD-1:0] joined_data;
    genvar i;
    generate
        for (i = 0; i < DATA_BYTE_WD; i = i + 1) begin : g_join
            assign joined_data[8*i +: 8] = (flush | lead_keep[i]) ? lead_data[8*i +: 8] : turned_data[8*i +: 8];
        end
    endgenerate

    // Control registers are reset. Registers that only matter while a valid bit is
    // set are not, which makes them smaller and faster.
    always @(posedge clk or negedge rst_n) begin
        if (~rst_n) hdr_valid <= 1'b0;
        else if (take_insert) hdr_valid <= 1'b1;
        else if (take_in & ~in_packet) hdr_valid <= 1'b0;
    end

    always @(posedge clk) begin
        if (take_insert) begin
            hdr_data <= data_insert;
            hdr_keep <= keep_insert;
            hdr_cnt <= byte_insert_cnt;
        end
    end

    always @(posedge clk or negedge rst_n) begin
        if (~rst_n) begin
            lead_keep <= {DATA_BYTE_WD{1'b0}};
            turn <= TURN_0;
        end else if (take_in & last_in) begin
            if (in_packet & hdr_valid) begin      // the next header is already waiting
                lead_keep <= hdr_keep;
                turn <= TURN_0 << hdr_cnt;
            end else begin                        // it arrives now, or there is none so far
                lead_keep <= keep_insert & {DATA_BYTE_WD{take_insert}};
                turn <= TURN_0 << (byte_insert_cnt & {BYTE_CNT_WD{take_insert}});
            end
        end else if (take_insert & ~in_packet) begin
            lead_keep <= keep_insert;
            turn <= TURN_0 << byte_insert_cnt;
        end
    end

    always @(posedge clk or negedge rst_n) begin
        if (~rst_n) begin
            in_packet <= 1'b0;
            flush <= 1'b0;
        end else if (take_in) begin
            in_packet <= ~last_in;
            flush <= last_in & spill;
        end else if (out_free) begin
            flush <= 1'b0;
        end
    end

    always @(posedge clk) begin
        if (take_in) begin
            carry_data <= turned_data;
            carry_keep <= turned_keep & lead_keep;
        end
    end

    // Output word: held unchanged until the receiver accepts it.
    always @(posedge clk or negedge rst_n) begin
        if (~rst_n) valid_out <= 1'b0;
        else if (out_free) valid_out <= take_in | flush;
    end

    always @(posedge clk) begin
        if (out_free) begin
            data_out <= joined_data;
            keep_out <= flush ? carry_keep : lead_keep | turned_keep;
            last_out <= flush | (last_in & ~spill);
        end
    end

endmodule
