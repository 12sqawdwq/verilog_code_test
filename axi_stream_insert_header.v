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
    reg [BYTE_CNT_WD:0] hdr_cnt;

    // Bytes of the current packet that did not fit in the previous output word.
    reg in_packet;
    reg flush;                                    // only the carried bytes are left to send
    reg [DATA_WD-1:0] carry_data;
    reg [DATA_BYTE_WD-1:0] carry_keep;
    reg [BYTE_CNT_WD:0] carry_cnt;

    wire out_free = ~valid_out | ready_out;

    // A header offered together with the first payload word belongs to that packet.
    wire wait_header = ~in_packet & ~hdr_valid & valid_insert;

    assign ready_insert = ~hdr_valid;
    assign ready_in = out_free & ~flush & ~wait_header;

    wire take_in = valid_in & ready_in;
    wire take_insert = valid_insert & ready_insert;

    // Clear unused header bytes so payload bytes can be merged into them.
    wire [DATA_WD-1:0] insert_mask;
    genvar i;
    generate
        for (i = 0; i < DATA_BYTE_WD; i = i + 1) begin : g_mask
            assign insert_mask[8*i +: 8] = {8{keep_insert[i]}};
        end
    endgenerate

    // Place the payload word right after the bytes that precede it.
    // The upper half goes out now and the lower half is carried over.
    wire use_header = ~in_packet & hdr_valid;
    wire [DATA_WD-1:0] lead_data = in_packet ? carry_data : use_header ? hdr_data : {DATA_WD{1'b0}};
    wire [DATA_BYTE_WD-1:0] lead_keep = in_packet ? carry_keep : use_header ? hdr_keep : {DATA_BYTE_WD{1'b0}};
    wire [BYTE_CNT_WD:0] lead_cnt = in_packet ? carry_cnt : use_header ? hdr_cnt : {(BYTE_CNT_WD+1){1'b0}};

    wire [2*DATA_WD-1:0] wide_data =
        {lead_data, {DATA_WD{1'b0}}} | ({data_in, {DATA_WD{1'b0}}} >> {lead_cnt, 3'b000});
    wire [2*DATA_BYTE_WD-1:0] wide_keep =
        {lead_keep, {DATA_BYTE_WD{1'b0}}} | ({keep_in, {DATA_BYTE_WD{1'b0}}} >> lead_cnt);
    wire spill = |wide_keep[DATA_BYTE_WD-1:0];

    always @(posedge clk or negedge rst_n) begin
        if (~rst_n) begin
            hdr_valid <= 1'b0;
            hdr_data <= {DATA_WD{1'b0}};
            hdr_keep <= {DATA_BYTE_WD{1'b0}};
            hdr_cnt <= {(BYTE_CNT_WD+1){1'b0}};
        end else if (take_insert) begin
            hdr_valid <= 1'b1;
            hdr_data <= data_insert & insert_mask;
            hdr_keep <= keep_insert;
            hdr_cnt <= {byte_insert_cnt == {BYTE_CNT_WD{1'b0}}, byte_insert_cnt};
        end else if (take_in & ~in_packet) begin
            hdr_valid <= 1'b0;
        end
    end

    always @(posedge clk or negedge rst_n) begin
        if (~rst_n) begin
            in_packet <= 1'b0;
            flush <= 1'b0;
            carry_data <= {DATA_WD{1'b0}};
            carry_keep <= {DATA_BYTE_WD{1'b0}};
            carry_cnt <= {(BYTE_CNT_WD+1){1'b0}};
        end else if (take_in) begin
            in_packet <= ~last_in;
            flush <= last_in & spill;
            carry_data <= wide_data[DATA_WD-1:0];
            carry_keep <= wide_keep[DATA_BYTE_WD-1:0];
            carry_cnt <= lead_cnt;
        end else if (flush & out_free) begin
            flush <= 1'b0;
        end
    end

    // Output word: held unchanged until the receiver accepts it.
    always @(posedge clk or negedge rst_n) begin
        if (~rst_n) begin
            valid_out <= 1'b0;
            data_out <= {DATA_WD{1'b0}};
            keep_out <= {DATA_BYTE_WD{1'b0}};
            last_out <= 1'b0;
        end else if (out_free) begin
            valid_out <= take_in | flush;
            if (flush) begin
                data_out <= carry_data;
                keep_out <= carry_keep;
                last_out <= 1'b1;
            end else if (take_in) begin
                data_out <= wide_data[2*DATA_WD-1:DATA_WD];
                keep_out <= wide_keep[2*DATA_BYTE_WD-1:DATA_BYTE_WD];
                last_out <= last_in & ~spill;
            end
        end
    end

endmodule
