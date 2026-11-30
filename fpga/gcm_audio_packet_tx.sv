
module gcm_audio_packet_tx (
    input  logic         clk,
    input  logic         reset_n,
    input  logic         start,

    input  logic [127:0] key,
    input  logic [127:0] aad0,
    input  logic [127:0] aad1,

    // Scrambled audio RAM
    output logic [7:0]   read_addr,
    output logic         read_en,
    input  logic [15:0]  read_data,

    // UART byte-stream interface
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
        LOAD_WORD,
        LOAD_CIPHER,
        SEND_WORD,
        FINISH
    } state_t;

    state_t state;

    logic [127:0] key_reg;
    logic [127:0] aad0_reg;
    logic [127:0] aad1_reg;

    logic [95:0] nonce;

    assign nonce = {
        32'd0,
        aad0_reg[127:64]
    };

    assign busy = (state != IDLE);
    assign done = (state == FINISH);

    logic engine_start;
    assign engine_start = (state == LAUNCH);

    // --------------------------------------------------
    // Audio AES-CTR engine
    // --------------------------------------------------

    logic [127:0] audio_cipher;
    logic audio_cipher_valid;
    logic audio_cipher_ready;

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

        .busy(),
        .done()
    );

    // --------------------------------------------------
    // GCM authentication engine
    // --------------------------------------------------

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
            audio_cipher_valid &&
            (state == COLLECT)
        ),
        .cipher_ready(auth_cipher_ready),

        .tag(auth_tag),
        .tag_valid(auth_tag_valid),
        .tag_ready(auth_tag_ready),

        .busy()
    );

    // --------------------------------------------------
    // Ciphertext buffer
    // 32 entries, each 128 bits wide.
    // Registered read encourages BRAM inference.
    // --------------------------------------------------

    (* ram_style = "block" *)
    logic [127:0] cipher_mem [0:31];

    logic [127:0] cipher_read_reg;
    logic [4:0] cipher_read_addr;
    logic cipher_read_enable;

    // Packet word positions:
    // 0       AAD0
    // 1       AAD1
    // 2..33   32 ciphertext words
    // 34      Authentication tag

    logic [5:0] word_index;

    assign cipher_read_addr =
        word_index[4:0] - 5'd2;

    assign cipher_read_enable =
        (state == LOAD_WORD) &&
        (word_index >= 6'd2) &&
        (word_index <= 6'd33);

    always_ff @(posedge clk) begin

        if (cipher_accept) begin
            cipher_mem[cipher_write_count[4:0]]
                <= audio_cipher;
        end

        if (cipher_read_enable) begin
            cipher_read_reg <=
                cipher_mem[cipher_read_addr];
        end

    end

    // --------------------------------------------------
    // Registered shift-based serializer
    // --------------------------------------------------

    logic [127:0] shift_reg;
    logic [3:0] byte_index;

    assign tx_data = shift_reg[127:120];
    assign tx_valid = (state == SEND_WORD);

    // --------------------------------------------------
    // Main controller
    // --------------------------------------------------

    always_ff @(posedge clk or negedge reset_n) begin

        if (!reset_n) begin

            state <= IDLE;

            key_reg <= 128'd0;
            aad0_reg <= 128'd0;
            aad1_reg <= 128'd0;

            tag_reg <= 128'd0;

            cipher_write_count <= 6'd0;

            word_index <= 6'd0;
            byte_index <= 4'd0;
            shift_reg <= 128'd0;

        end
        else begin

            if (cipher_accept) begin
                cipher_write_count <=
                    cipher_write_count + 1'b1;
            end

            case (state)

                IDLE: begin

                    if (start) begin

                        key_reg <= key;
                        aad0_reg <= aad0;
                        aad1_reg <= aad1;

                        tag_reg <= 128'd0;

                        cipher_write_count <= 6'd0;

                        word_index <= 6'd0;
                        byte_index <= 4'd0;

                        state <= LAUNCH;

                    end
                end

                LAUNCH: begin
                    state <= COLLECT;
                end

                COLLECT: begin

                    // The GCM engine has processed
                    // all 32 ciphertext words and
                    // produced the authentication tag.

                    if (auth_tag_ready) begin

                        tag_reg <= auth_tag;

                        word_index <= 6'd0;
                        byte_index <= 4'd0;

                        state <= LOAD_WORD;

                    end
                end

                LOAD_WORD: begin

                    byte_index <= 4'd0;

                    if (word_index == 6'd0) begin

                        shift_reg <= aad0_reg;
                        state <= SEND_WORD;

                    end

                    else if (word_index == 6'd1) begin

                        shift_reg <= aad1_reg;
                        state <= SEND_WORD;

                    end

                    else if (word_index == 6'd34) begin

                        shift_reg <= tag_reg;
                        state <= SEND_WORD;

                    end

                    else begin

                        // A synchronous RAM read
                        // happens on this clock edge.
                        state <= LOAD_CIPHER;

                    end

                end

                LOAD_CIPHER: begin

                    // Read result is now registered.
                    shift_reg <= cipher_read_reg;

                    state <= SEND_WORD;

                end

                SEND_WORD: begin

                    if (tx_ready) begin

                        if (byte_index == 4'd15) begin

                            byte_index <= 4'd0;

                            if (word_index == 6'd34) begin

                                state <= FINISH;

                            end
                            else begin

                                word_index <=
                                    word_index + 1'b1;

                                state <= LOAD_WORD;

                            end

                        end
                        else begin

                            byte_index <=
                                byte_index + 1'b1;

                            shift_reg <= {
                                shift_reg[119:0],
                                8'h00
                            };

                        end

                    end
                end

                FINISH: begin
                    state <= IDLE;
                end

                default: begin
                    state <= IDLE;
                end

            endcase

        end
    end

endmodule
