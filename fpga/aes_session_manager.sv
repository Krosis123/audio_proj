
module aes_session_manager (
    input  logic         clk,
    input  logic         reset_n,

    input  logic         key_load,
    input  logic [127:0] new_key,
    output logic         key_load_ready,

    input  logic         packet_request,
    input  logic         packet_done,

    output logic         packet_start,
    output logic [127:0] session_key,
    output logic [63:0]  packet_sequence,

    output logic         session_active,
    output logic         packet_in_flight,
    output logic         exhausted
);

    assign key_load_ready = !packet_in_flight;

    assign packet_start =
        packet_request &&
        session_active &&
        !packet_in_flight &&
        !exhausted &&
        !key_load;

    always_ff @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            session_key      <= 128'd0;
            packet_sequence  <= 64'd0;
            session_active   <= 1'b0;
            packet_in_flight <= 1'b0;
            exhausted        <= 1'b0;
        end
        else begin

            // A new recording session requires a fresh key.
            if (key_load && key_load_ready) begin
                session_key      <= new_key;
                packet_sequence  <= 64'd0;
                session_active   <= 1'b1;
                exhausted        <= 1'b0;
            end

            else if (packet_start) begin
                packet_in_flight <= 1'b1;
            end

            else if (packet_done && packet_in_flight) begin
                packet_in_flight <= 1'b0;

                // Never allow the sequence to wrap around.
                if (packet_sequence == 64'hffffffffffffffff)
                    exhausted <= 1'b1;
                else
                    packet_sequence <= packet_sequence + 1'b1;
            end

        end
    end

endmodule
