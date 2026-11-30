
module gcm_auth_256 (
    input  logic         clk,
    input  logic         reset_n,

    input  logic         start,
    input  logic [127:0] key,
    input  logic [95:0]  nonce,

    // Exactly 32 bytes of authenticated metadata
    input  logic [127:0] aad0,
    input  logic [127:0] aad1,

    // Exactly 32 ciphertext blocks
    input  logic [127:0] cipher_block,
    input  logic         cipher_valid,
    output logic         cipher_ready,

    output logic [127:0] tag,
    output logic         tag_valid,
    input  logic         tag_ready,

    output logic         busy
);

    typedef enum logic [3:0] {
        IDLE,
        AES_H_START,
        AES_H_WAIT,
        AES_J_START,
        AES_J_WAIT,
        HASH_INIT,
        HASH_AAD0,
        HASH_AAD1,
        HASH_CIPHER,
        HASH_WAIT,
        HASH_LENGTH,
        HASH_LENGTH_WAIT,
        TAG_OUT
    } state_t;

    state_t state;

    logic [127:0] key_reg;
    logic [95:0]  nonce_reg;
    logic [127:0] aad0_reg;
    logic [127:0] aad1_reg;

    logic [127:0] h_reg;
    logic [127:0] tag_mask;

    logic [5:0] cipher_count;

    // AES interface
    logic aes_start;
    logic aes_done;
    logic [127:0] aes_input;
    logic [127:0] aes_result;

    // GHASH interface
    logic ghash_init;
    logic ghash_valid;
    logic ghash_ready;
    logic ghash_done;
    logic [127:0] ghash_input;
    logic [127:0] ghash_result;

    logic [127:0] tag_reg;

    assign busy = (state != IDLE);

    // AES encrypts zero to obtain H.
    // AES encrypts J0 to obtain the tag mask.
    assign aes_start =
        (state == AES_H_START) ||
        (state == AES_J_START);

    assign aes_input =
        (state == AES_H_START)
        ? 128'd0
        : {nonce_reg, 32'd1};

    aes128_core aes_engine (
        .clk(clk),
        .reset_n(reset_n),
        .start(aes_start),
        .plaintext(aes_input),
        .key(key_reg),
        .ciphertext(aes_result),
        .busy(),
        .done(aes_done)
    );

    assign ghash_init = (state == HASH_INIT);

    ghash128 hash_engine (
        .clk(clk),
        .reset_n(reset_n),
        .init(ghash_init),
        .hash_key(h_reg),

        .block_valid(ghash_valid),
        .block_data(ghash_input),
        .block_ready(ghash_ready),

        .hash_out(ghash_result),
        .block_done(ghash_done)
    );

    // Fixed GCM lengths:
    // AAD = 32 bytes = 256 bits
    // Ciphertext = 512 bytes = 4096 bits
    localparam logic [127:0] LENGTH_BLOCK = {
        64'd256,
        64'd4096
    };

    // Select the next block to authenticate.
    always_comb begin
        ghash_valid = 1'b0;
        ghash_input = 128'd0;

        case (state)

            HASH_AAD0: begin
                ghash_valid = 1'b1;
                ghash_input = aad0_reg;
            end

            HASH_AAD1: begin
                ghash_valid = 1'b1;
                ghash_input = aad1_reg;
            end

            HASH_CIPHER: begin
                ghash_valid = cipher_valid;
                ghash_input = cipher_block;
            end

            HASH_LENGTH: begin
                ghash_valid = 1'b1;
                ghash_input = LENGTH_BLOCK;
            end

            default: begin
                ghash_valid = 1'b0;
                ghash_input = 128'd0;
            end

        endcase
    end

    assign cipher_ready =
        (state == HASH_CIPHER) && ghash_ready;

    assign tag = tag_reg;
    assign tag_valid = (state == TAG_OUT);

    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            state        <= IDLE;
            key_reg      <= 128'd0;
            nonce_reg    <= 96'd0;
            aad0_reg     <= 128'd0;
            aad1_reg     <= 128'd0;
            h_reg        <= 128'd0;
            tag_mask     <= 128'd0;
            tag_reg      <= 128'd0;
            cipher_count <= 6'd0;
        end
        else begin
            case (state)

                IDLE: begin
                    if (start) begin
                        key_reg      <= key;
                        nonce_reg    <= nonce;
                        aad0_reg     <= aad0;
                        aad1_reg     <= aad1;
                        cipher_count <= 6'd0;
                        state        <= AES_H_START;
                    end
                end

                AES_H_START: begin
                    state <= AES_H_WAIT;
                end

                AES_H_WAIT: begin
                    if (aes_done) begin
                        h_reg <= aes_result;
                        state <= AES_J_START;
                    end
                end

                AES_J_START: begin
                    state <= AES_J_WAIT;
                end

                AES_J_WAIT: begin
                    if (aes_done) begin
                        tag_mask <= aes_result;
                        state <= HASH_INIT;
                    end
                end

                HASH_INIT: begin
                    state <= HASH_AAD0;
                end

                HASH_AAD0: begin
                    if (ghash_ready)
                        state <= HASH_AAD1;
                end

                HASH_AAD1: begin
                    if (ghash_ready)
                        state <= HASH_CIPHER;
                end

                HASH_CIPHER: begin
                    if (cipher_valid && cipher_ready) begin
                        cipher_count <= cipher_count + 1'b1;
                        state <= HASH_WAIT;
                    end
                end

                HASH_WAIT: begin
                    if (ghash_done) begin
                        if (cipher_count == 6'd32)
                            state <= HASH_LENGTH;
                        else
                            state <= HASH_CIPHER;
                    end
                end

                HASH_LENGTH: begin
                    if (ghash_ready)
                        state <= HASH_LENGTH_WAIT;
                end

                HASH_LENGTH_WAIT: begin
                    if (ghash_done) begin
                        tag_reg <= tag_mask ^ ghash_result;
                        state <= TAG_OUT;
                    end
                end

                TAG_OUT: begin
                    if (tag_ready)
                        state <= IDLE;
                end

                default: state <= IDLE;

            endcase
        end
    end

endmodule
