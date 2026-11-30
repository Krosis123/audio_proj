
module audio_block_assembler (
    input  logic         clk,
    input  logic         reset_n,

    input  logic [15:0]  sample_in,
    input  logic         sample_valid,
    output logic         sample_ready,

    output logic [127:0] block_out,
    output logic         block_valid,
    input  logic         block_ready
);

    typedef enum logic {
        FILL,
        HOLD
    } state_t;

    state_t state;

    logic [2:0] sample_count;

    assign sample_ready = (state == FILL);
    assign block_valid  = (state == HOLD);

    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            state        <= FILL;
            sample_count <= 3'd0;
            block_out    <= 128'd0;
        end
        else begin
            case (state)

                FILL: begin
                    if (sample_valid && sample_ready) begin

                        block_out[
                            127 - (sample_count * 16) -: 16
                        ] <= sample_in;

                        if (sample_count == 3'd7) begin
                            state <= HOLD;
                        end
                        else begin
                            sample_count <= sample_count + 1'b1;
                        end
                    end
                end

                HOLD: begin
                    if (block_ready) begin
                        sample_count <= 3'd0;
                        state <= FILL;
                    end
                end

                default: state <= FILL;

            endcase
        end
    end

endmodule
