
module top (
    input  logic clk,
    input  logic cpu_resetn,
    input  logic uart_rxd,
    output logic uart_txd
);

    // UART
    logic [7:0] rx_data;
    logic rx_valid;
    logic [7:0] tx_data;
    logic tx_send, tx_busy;

    uart_rx receiver (
        .clk(clk),
        .reset_n(cpu_resetn),
        .rx(uart_rxd),
        .data(rx_data),
        .data_valid(rx_valid),
        .frame_error()
    );

    uart_tx transmitter (
        .clk(clk),
        .reset_n(cpu_resetn),
        .send(tx_send),
        .data(tx_data),
        .tx(uart_txd),
        .busy(tx_busy)
    );

    typedef enum logic [4:0] {
        KEY_LOAD,
        KEY_ACK_START,
        KEY_ACK_WAIT_BUSY,
        KEY_ACK_WAIT_DONE,
        COLLECT,
        WAIT_ENERGY,
        WAIT_HIST,
        ENTROPY_START,
        WAIT_ENTROPY,
        SCRAMBLE_READ_REQ,
        SCRAMBLE_READ_WAIT,
        SCRAMBLE_STORE,
        ENCRYPT_START,
        ENCRYPT_WAIT,
        SEND_BYTE,
        WAIT_TX_BUSY,
        WAIT_TX_DONE,
        LOCKED
    } state_t;

    state_t state;

    // Session information
    logic [127:0] key_shift;
    logic [127:0] session_key;
    logic [3:0] key_byte_index;
    logic [63:0] packet_sequence;
    logic [9:0] sent_byte_count;

    // Audio samples
    logic signed [15:0] sample;
    logic sample_valid;
    logic collect_valid;

    assign collect_valid =
        (state == COLLECT) && sample_valid;

    sample_assembler assembler (
        .clk(clk),
        .reset_n(cpu_resetn),
        .byte_data(rx_data),
        .byte_valid(
            rx_valid && (state == COLLECT)
        ),
        .sample(sample),
        .sample_valid(sample_valid)
    );

    // Original audio memory
    logic [7:0] wr_addr;
    logic [15:0] rd_data;

    // Affine permutation
    logic [7:0] perm_step;
    logic [7:0] perm_offset;
    logic [7:0] perm_addr;
    logic [7:0] output_index;

    audio_buffer original_buffer (
        .clk(clk),
        .wr_en(collect_valid),
        .wr_addr(wr_addr),
        .wr_data(sample),
        .rd_en(state == SCRAMBLE_READ_REQ),
        .rd_addr(perm_addr),
        .rd_data(rd_data)
    );

    // Scrambled audio memory
    logic [7:0] encrypted_read_addr;
    logic encrypted_read_en;
    logic [15:0] scrambled_read_data;

    audio_buffer scrambled_buffer (
        .clk(clk),
        .wr_en(state == SCRAMBLE_STORE),
        .wr_addr(output_index),
        .wr_data(rd_data),
        .rd_en(encrypted_read_en),
        .rd_addr(encrypted_read_addr),
        .rd_data(scrambled_read_data)
    );

    // Audio statistics
    logic [39:0] energy;
    logic [39:0] energy_reg;
    logic energy_valid;

    logic [7:0] zcr;
    logic [7:0] zcr_reg;
    logic zcr_valid;

    logic [8:0] hist_unique_count;
    logic [8:0] unique_count_reg;
    logic hist_done;
    logic [8:0] hist_count;

    logic [7:0] entropy_read_index;
    logic [19:0] entropy_fixed;
    logic [19:0] entropy_reg;
    logic entropy_valid;

    energy_calc energy_unit (
        .clk(clk),
        .reset_n(cpu_resetn),
        .sample_in(sample),
        .sample_valid(collect_valid),
        .energy(energy),
        .energy_valid(energy_valid)
    );

    zcr_calc zcr_unit (
        .clk(clk),
        .reset_n(cpu_resetn),
        .sample_in(sample),
        .sample_valid(collect_valid),
        .zcr(zcr),
        .zcr_valid(zcr_valid)
    );

    exact_histogram histogram (
        .clk(clk),
        .reset_n(cpu_resetn),
        .sample_in(sample),
        .sample_valid(collect_valid),
        .read_index(entropy_read_index),
        .read_value(),
        .read_count(hist_count),
        .unique_count(hist_unique_count),
        .hist_done(hist_done),
        .ready()
    );

    entropy_calc entropy_unit (
        .clk(clk),
        .reset_n(cpu_resetn),
        .start(state == ENTROPY_START),
        .unique_count(unique_count_reg),
        .read_index(entropy_read_index),
        .read_count(hist_count),
        .entropy_q16(entropy_fixed),
        .entropy_valid(entropy_valid)
    );

    // Authenticated GCM metadata
    // This prototype targets 44.1 kHz, stereo, 16-bit PCM.
    logic [127:0] aad0;
    logic [127:0] aad1;

    assign aad0 = {
        packet_sequence,  // 64 bits
        32'd44100,        // sample rate
        8'd2,             // channels
        8'd16,            // bits per sample
        perm_step,        // affine a
        perm_offset       // affine b
    };

    assign aad1 = {
        energy_reg,       // 40 bits
        zcr_reg,          // 8 bits
        entropy_reg,      // 20 bits
        unique_count_reg, // 9 bits
        51'd0             // reserved
    };

    // AES-GCM packet engine
    logic [7:0] packet_data;
    logic packet_valid;
    logic packet_ready;

    assign packet_ready =
        (state == SEND_BYTE) && !tx_busy;

    gcm_audio_packet_tx packet_engine (
        .clk(clk),
        .reset_n(cpu_resetn),
        .start(state == ENCRYPT_START),

        .key(session_key),
        .aad0(aad0),
        .aad1(aad1),

        .read_addr(encrypted_read_addr),
        .read_en(encrypted_read_en),
        .read_data(scrambled_read_data),

        .tx_data(packet_data),
        .tx_valid(packet_valid),
        .tx_ready(packet_ready),

        .busy(),
        .done()
    );

    always_ff @(posedge clk or negedge cpu_resetn) begin
        if (!cpu_resetn) begin
            state <= KEY_LOAD;

            key_shift <= 128'd0;
            session_key <= 128'd0;
            key_byte_index <= 4'd0;
            packet_sequence <= 64'd0;
            sent_byte_count <= 10'd0;

            wr_addr <= 8'd0;
            perm_step <= 8'd1;
            perm_offset <= 8'd0;
            perm_addr <= 8'd0;
            output_index <= 8'd0;

            energy_reg <= 40'd0;
            zcr_reg <= 8'd0;
            entropy_reg <= 20'd0;
            unique_count_reg <= 9'd0;

            tx_data <= 8'd0;
            tx_send <= 1'b0;
        end
        else begin
            tx_send <= 1'b0;

            case (state)

                // Receive 16 bytes of a fresh session key.
                KEY_LOAD: begin
                    if (rx_valid) begin
                        key_shift <= {
                            key_shift[119:0],
                            rx_data
                        };

                        if (key_byte_index == 4'd15) begin
                            session_key <= {
                                key_shift[119:0],
                                rx_data
                            };
                            state <= KEY_ACK_START;
                        end
                        else begin
                            key_byte_index <=
                                key_byte_index + 1'b1;
                        end
                    end
                end

                KEY_ACK_START: begin
                    if (!tx_busy) begin
                        tx_data <= 8'hA5;
                        tx_send <= 1'b1;
                        state <= KEY_ACK_WAIT_BUSY;
                    end
                end

                KEY_ACK_WAIT_BUSY: begin
                    if (tx_busy)
                        state <= KEY_ACK_WAIT_DONE;
                end

                KEY_ACK_WAIT_DONE: begin
                    if (!tx_busy)
                        state <= COLLECT;
                end

                // Receive 256 signed PCM samples.
                COLLECT: begin
                    if (sample_valid) begin
                        if (wr_addr == 8'd255)
                            state <= WAIT_ENERGY;
                        else
                            wr_addr <= wr_addr + 1'b1;
                    end
                end

                WAIT_ENERGY: begin
                    if (energy_valid && zcr_valid) begin
                        energy_reg <= energy;
                        zcr_reg <= zcr;
                        state <= WAIT_HIST;
                    end
                end

                WAIT_HIST: begin
                    if (hist_done) begin
                        unique_count_reg <= hist_unique_count;
                        state <= ENTROPY_START;
                    end
                end

                ENTROPY_START: begin
                    state <= WAIT_ENTROPY;
                end

                WAIT_ENTROPY: begin
                    if (entropy_valid) begin
                        entropy_reg <= entropy_fixed;

                        perm_step <=
                            (zcr_reg ^ entropy_fixed[7:0])
                            | 8'h01;

                        perm_offset <=
                            energy_reg[7:0]
                            ^ entropy_fixed[15:8];

                        perm_addr <=
                            energy_reg[7:0]
                            ^ entropy_fixed[15:8];

                        output_index <= 8'd0;
                        state <= SCRAMBLE_READ_REQ;
                    end
                end

                // Build the scrambled audio buffer.
                SCRAMBLE_READ_REQ: begin
                    state <= SCRAMBLE_READ_WAIT;
                end

                SCRAMBLE_READ_WAIT: begin
                    state <= SCRAMBLE_STORE;
                end

                SCRAMBLE_STORE: begin
                    if (output_index == 8'd255) begin
                        state <= ENCRYPT_START;
                    end
                    else begin
                        output_index <= output_index + 1'b1;
                        perm_addr <= perm_addr + perm_step;
                        state <= SCRAMBLE_READ_REQ;
                    end
                end

                // Start AES-GCM packet processing.
                ENCRYPT_START: begin
                    state <= ENCRYPT_WAIT;
                end

                // Wait until the complete packet is ready.
                ENCRYPT_WAIT: begin
                    if (packet_valid) begin
                        sent_byte_count <= 10'd0;
                        state <= SEND_BYTE;
                    end
                end

                // Send packet bytes through UART.
                SEND_BYTE: begin
                    if (packet_valid && !tx_busy) begin
                        tx_data <= packet_data;
                        tx_send <= 1'b1;
                        state <= WAIT_TX_BUSY;
                    end
                end

                WAIT_TX_BUSY: begin
                    if (tx_busy)
                        state <= WAIT_TX_DONE;
                end

                WAIT_TX_DONE: begin
                    if (!tx_busy) begin
                        if (sent_byte_count == 10'd559) begin
                            wr_addr <= 8'd0;

                            // No nonce counter wraparound.
                            if (packet_sequence ==
                                64'hffffffffffffffff)
                                state <= LOCKED;
                            else begin
                                packet_sequence <=
                                    packet_sequence + 1'b1;
                                state <= COLLECT;
                            end
                        end
                        else begin
                            sent_byte_count <=
                                sent_byte_count + 1'b1;
                            state <= SEND_BYTE;
                        end
                    end
                end

                // Requires a fresh session after reset.
                LOCKED: begin
                    state <= LOCKED;
                end

                default: state <= LOCKED;

            endcase
        end
    end

endmodule
