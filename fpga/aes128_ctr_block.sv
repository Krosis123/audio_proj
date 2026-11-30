
module aes128_ctr_block (
    input  logic         clk,
    input  logic         reset_n,
    input  logic         start,
    input  logic [127:0] data_in,
    input  logic [127:0] key,
    input  logic [127:0] counter_block,

    output logic [127:0] data_out,
    output logic         busy,
    output logic         done
);

    typedef enum logic [1:0] {
        IDLE,
        START_AES,
        WAIT_AES
    } state_t;

    state_t state;

    logic [127:0] data_reg;
    logic [127:0] key_reg;
    logic [127:0] counter_reg;

    logic [127:0] keystream;
    logic aes_start;
    logic aes_done;

    assign busy = (state != IDLE);
    assign aes_start = (state == START_AES);

    aes128_core aes_engine (
        .clk(clk),
        .reset_n(reset_n),
        .start(aes_start),
        .plaintext(counter_reg),
        .key(key_reg),
        .ciphertext(keystream),
        .busy(),
        .done(aes_done)
    );

    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            state       <= IDLE;
            data_reg    <= 128'd0;
            key_reg     <= 128'd0;
            counter_reg <= 128'd0;
            data_out    <= 128'd0;
            done        <= 1'b0;
        end
        else begin
            done <= 1'b0;

            case (state)

                IDLE: begin
                    if (start) begin
                        data_reg    <= data_in;
                        key_reg     <= key;
                        counter_reg <= counter_block;
                        state       <= START_AES;
                    end
                end

                START_AES: begin
                    state <= WAIT_AES;
                end

                WAIT_AES: begin
                    if (aes_done) begin
                        data_out <= data_reg ^ keystream;
                        done <= 1'b1;
                        state <= IDLE;
                    end
                end

                default: state <= IDLE;

            endcase
        end
    end

endmodule
