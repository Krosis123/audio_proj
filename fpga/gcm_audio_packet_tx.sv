
module gcm_audio_packet_tx (
    input  logic         clk,
    input  logic         reset_n,
    input  logic         start,

    input  logic [127:0] key,

    // Authenticated metadata, 32 bytes total.
    // aad0[127:64] contains the packet sequence number.
    input  logic [127:0] aad0,
    input  logic [127:0] aad1,

    // Synchronous scrambled-audio RAM interface.
    output logic [7:0]   read_addr,
    output logic         read_en,
    input  logic [15:0]  read_data,

    // Byte-stream output.
    output logic [7:0]   tx_data,
    output logic         tx_valid,
    input  logic         tx_ready,

    output logic         busy,
    output logic         done
);

    typedef enum logic [2:0] {
        IDLE,
        LAUNCH,
        COLLECT,
        TRANSMIT,
        FINISH
    } state_t;

    state_t state;

    logic [127:0] key_reg;
    logic [127:0] aad0_reg;
    logic [127:0] aad1_reg;

    // 96-bit nonce:
    // fixed 32-bit prefix + 64-bit packet sequence.
    logic [95:0] nonce;

    assign nonce = {
        32'd0,
        aad0_reg[127:64]
    };

    logic engine_start;

    assign engine_start = (state == LAUNCH);

    // AES audio controller.
    logic [127:0] audio_cipher;
    logic audio_cipher_valid;
    logic audio_cipher_ready;
    logic audio_busy;
    logic audio_done;

    aes_audio_controller audio_engine (
        .clk(clk),
        .reset_n(reset_n),
        .start(engine_start),

        .key(key_reg),
        .nonce(nonce),

        .read_addr(read_addr),
        .read_en(read_en),
        .read_data(read_data),

        .cipher_block(audio_cipher),
        .cipher_valid(audio_cipher_valid),
        .cipher_ready(audio_cipher_ready),

        .busy(audio_busy),
        .done(audio_done)
    );

    // GCM authentication controller.
    logic auth_cipher_ready;
    logic auth_tag_valid;
    logic auth_tag_ready;
    logic [127:0] auth_tag;

    logic [127:0] tag_reg;

    logic [5:0] cipher_write_count;

    logic cipher_accept;

    assign audio_cipher_ready =
        (state == COLLECT) &&
        (cipher_write_count < 6'd32) &&
        auth_cipher_ready;

    assign cipher_accept =
        audio_cipher_valid &&
        audio_cipher_ready;

    assign auth_tag_ready =
        (state == COLLECT) &&
        (cipher_write_count == 6'd32) &&
        auth_tag_valid;

    gcm_auth_256 auth_engine (
        .clk(clk),
        .reset_n(reset_n),
        .start(engine_start),

        .key(key_reg),
        .nonce(nonce),

        .aad0(aad0_reg),
        .aad1(aad1_reg),

        .cipher_block(audio_cipher),
        .cipher_valid(
            audio_cipher_valid && (state == COLLECT)
        ),
        .cipher_ready(auth_cipher_ready),

        .tag(auth_tag),
        .tag_valid(auth_tag_valid),
        .tag_ready(auth_tag_ready),

        .busy()
    );

    // Buffer the complete 512-byte ciphertext.
    // Each entry holds one 128-bit AES block.
    logic [127:0] cipher_mem [0:31];

    // Output byte position: 0 through 559.
    logic [9:0] tx_index;
    logic [9:0] payload_offset;

    assign payload_offset = tx_index - 10'd32;

    assign tx_valid = (state == TRANSMIT);
    assign busy = (state != IDLE);
    assign done = (state == FINISH);

    // Packet serialization:
    // 0..31     AAD header
    // 32..543   Ciphertext
    // 544..559  GCM tag
    always_comb begin
        tx_data = 8'h00;

        if (state == TRANSMIT) begin

            if (tx_index < 10'd16) begin
                tx_data = aad0_reg[
                    127 - (tx_index[3:0] * 8) -: 8
                ];
            end

            else if (tx_index < 10'd32) begin
                tx_data = aad1_reg[
                    127 - (tx_index[3:0] * 8) -: 8
                ];
            end

            else if (tx_index < 10'd544) begin
                tx_data = cipher_mem[
                    payload_offset[8:4]
                ][
                    127 - (payload_offset[3:0] * 8) -: 8
                ];
            end

            else begin
                tx_data = tag_reg[
                    127 - (tx_index[3:0] * 8) -: 8
                ];
            end

        end
    end

    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            state              <= IDLE;
            key_reg            <= 128'd0;
            aad0_reg           <= 128'd0;
            aad1_reg           <= 128'd0;
            tag_reg            <= 128'd0;
            cipher_write_count <= 6'd0;
            tx_index           <= 10'd0;
        end
        else begin

            // Store a ciphertext block only when both
            // the audio engine and GHASH accept it.
            if (cipher_accept) begin
                cipher_mem[cipher_write_count[4:0]]
                    <= audio_cipher;

                cipher_write_count
                    <= cipher_write_count + 1'b1;
            end

            case (state)

                IDLE: begin
                    if (start) begin
                        key_reg            <= key;
                        aad0_reg           <= aad0;
                        aad1_reg           <= aad1;
                        tag_reg            <= 128'd0;
                        cipher_write_count <= 6'd0;
                        tx_index           <= 10'd0;
                        state              <= LAUNCH;
                    end
                end

                LAUNCH: begin
                    state <= COLLECT;
                end

                COLLECT: begin
                    if (auth_tag_ready) begin
                        tag_reg  <= auth_tag;
                        tx_index <= 10'd0;
                        state    <= TRANSMIT;
                    end
                end

                TRANSMIT: begin
                    if (tx_ready) begin
                        if (tx_index == 10'd559)
                            state <= FINISH;
                        else
                            tx_index <= tx_index + 1'b1;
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
