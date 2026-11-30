
module aes_audio_controller (
    input  logic         clk,
    input  logic         reset_n,
    input  logic         start,

    input  logic [127:0] key,
    input  logic [95:0]  nonce,

    // Interface to 256-sample audio RAM
    output logic [7:0]   read_addr,
    output logic         read_en,
    input  logic [15:0]  read_data,

    // Encrypted output
    output logic [127:0] cipher_block,
    output logic         cipher_valid,
    input  logic         cipher_ready,

    output logic         busy,
    output logic         done
);

    typedef enum logic [2:0] {
        IDLE,
        READ_REQ,
        READ_FEED,
        WAIT_PACK,
        START_CTR,
        WAIT_CTR,
        SEND_BLOCK,
        FINISH
    } state_t;

    state_t state;

    logic [7:0] sample_index;
    logic [4:0] block_index;

    logic [127:0] key_reg;
    logic [95:0]  nonce_reg;

    // Audio assembler signals
    logic sample_ready;
    logic pack_valid;
    logic pack_ready;
    logic [127:0] packed_block;

    // AES-CTR signals
    logic ctr_start;
    logic ctr_done;
    logic [127:0] ctr_result;
    logic [127:0] counter_block;

    assign busy = (state != IDLE);
    assign done = (state == FINISH);

    // RAM interface
    assign read_addr = sample_index;
    assign read_en = (state == READ_REQ);

    // Assembler interface
    assign pack_ready = (state == START_CTR);

    audio_block_assembler packer (
        .clk(clk),
        .reset_n(reset_n),

        .sample_in(read_data),
        .sample_valid(state == READ_FEED),
        .sample_ready(sample_ready),

        .block_out(packed_block),
        .block_valid(pack_valid),
        .block_ready(pack_ready)
    );

    // Counter block for this AES operation
    // Payload counters start at 2 for GCM compatibility.
    assign counter_block = {
        nonce_reg,
        (32'd2 + {27'd0, block_index})
    };

    assign ctr_start = (state == START_CTR);

    aes128_ctr_block ctr_engine (
        .clk(clk),
        .reset_n(reset_n),

        .start(ctr_start),
        .data_in(packed_block),
        .key(key_reg),
        .counter_block(counter_block),

        .data_out(ctr_result),
        .busy(),
        .done(ctr_done)
    );

    // Output handshake
    assign cipher_block = ctr_result;
    assign cipher_valid = (state == SEND_BLOCK);

    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            state        <= IDLE;
            sample_index <= 8'd0;
            block_index  <= 5'd0;
            key_reg      <= 128'd0;
            nonce_reg    <= 96'd0;
        end
        else begin

            case (state)

                IDLE: begin
                    if (start) begin
                        key_reg      <= key;
                        nonce_reg    <= nonce;
                        sample_index <= 8'd0;
                        block_index  <= 5'd0;
                        state        <= READ_REQ;
                    end
                end

                READ_REQ: begin
                    // RAM receives the read request
                    state <= READ_FEED;
                end

                READ_FEED: begin
                    // The assembler accepts the read_data
                    if (sample_ready) begin

                        sample_index <= sample_index + 1'b1;

                        if (sample_index[2:0] == 3'd7)
                            state <= WAIT_PACK;
                        else
                            state <= READ_REQ;
                    end
                end

                WAIT_PACK: begin
                    if (pack_valid)
                        state <= START_CTR;
                end

                START_CTR: begin
                    // AES-CTR captures the assembled block
                    state <= WAIT_CTR;
                end

                WAIT_CTR: begin
                    if (ctr_done)
                        state <= SEND_BLOCK;
                end

                SEND_BLOCK: begin
                    // Do not overwrite output until accepted
                    if (cipher_ready) begin

                        if (block_index == 5'd31)
                            state <= FINISH;
                        else begin
                            block_index <= block_index + 1'b1;
                            state <= READ_REQ;
                        end
                    end
                end

                FINISH: begin
                    state <= IDLE;
                end

                default: state <= IDLE;

            endcase
        end
    end

endmodule
