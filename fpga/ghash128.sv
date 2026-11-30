
module ghash128 (
    input  logic         clk,
    input  logic         reset_n,

    // Begin a new message and load H = AES_K(0)
    input  logic         init,
    input  logic [127:0] hash_key,

    // One 128-bit block at a time
    input  logic         block_valid,
    input  logic [127:0] block_data,
    output logic         block_ready,

    output logic [127:0] hash_out,
    output logic         block_done
);

    typedef enum logic {
        READY,
        MULTIPLY
    } state_t;

    state_t state;

    logic [127:0] h_reg;
    logic [127:0] x_reg;
    logic [127:0] v_reg;
    logic [127:0] z_reg;
    logic [6:0]   bit_index;

    // Reduction constant for GCM's GF(2^128).
    localparam logic [127:0] R =
        128'he1000000000000000000000000000000;

    assign block_ready = (state == READY) && !init;

    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            state      <= READY;
            h_reg      <= 128'd0;
            x_reg      <= 128'd0;
            v_reg      <= 128'd0;
            z_reg      <= 128'd0;
            hash_out   <= 128'd0;
            bit_index  <= 7'd0;
            block_done <= 1'b0;
        end
        else begin
            block_done <= 1'b0;

            if (init) begin
                h_reg      <= hash_key;
                hash_out   <= 128'd0;
                x_reg      <= 128'd0;
                v_reg      <= 128'd0;
                z_reg      <= 128'd0;
                bit_index  <= 7'd0;
                state      <= READY;
            end
            else begin
                case (state)

                    READY: begin
                        if (block_valid) begin
                            // X_i = (X_(i-1) XOR B_i) * H

                            x_reg     <= hash_out ^ block_data;
                            v_reg     <= h_reg;
                            z_reg     <= 128'd0;
                            bit_index <= 7'd0;
                            state     <= MULTIPLY;
                        end
                    end

                    MULTIPLY: begin
                        if (bit_index == 7'd127) begin
                            // Include the last multiplication bit.
                            hash_out <= z_reg ^
                                (x_reg[127] ? v_reg : 128'd0);

                            block_done <= 1'b1;
                            state <= READY;
                        end
                        else begin
                            if (x_reg[127])
                                z_reg <= z_reg ^ v_reg;

                            x_reg <= {x_reg[126:0], 1'b0};

                            if (v_reg[0])
                                v_reg <= (v_reg >> 1) ^ R;
                            else
                                v_reg <= v_reg >> 1;

                            bit_index <= bit_index + 1'b1;
                        end
                    end

                    default: state <= READY;

                endcase
            end
        end
    end

endmodule
