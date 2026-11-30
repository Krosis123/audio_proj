
`timescale 1ns/1ps

module aes128_ctr_tb;

    logic clk = 1'b0;
    always #5 clk = ~clk;

    logic reset_n = 1'b0;
    logic start = 1'b0;

    logic [127:0] data_in = 128'd0;
    logic [127:0] key = 128'd0;
    logic [127:0] counter_block = 128'd0;

    wire [127:0] data_out;
    wire busy, done;

    aes128_ctr_block dut (
        .clk(clk),
        .reset_n(reset_n),
        .start(start),
        .data_in(data_in),
        .key(key),
        .counter_block(counter_block),
        .data_out(data_out),
        .busy(busy),
        .done(done)
    );

    localparam logic [127:0] TEST_KEY =
        128'h2b7e151628aed2a6abf7158809cf4f3c;

    localparam logic [127:0] CTR0 =
        128'hf0f1f2f3f4f5f6f7f8f9fafbfcfdfeff;

    logic [127:0] pt [0:3];
    logic [127:0] ct [0:3];

    task automatic run_one(
        input logic [127:0] block_input,
        input logic [127:0] ctr,
        input logic [127:0] expected,
        input integer number,
        input logic decrypt
    );

        logic finished;

        begin
            @(negedge clk);

            if (busy)
                $fatal(1, "CTR busy before transaction");

            data_in = block_input;
            key = TEST_KEY;
            counter_block = ctr;
            start = 1'b1;

            @(negedge clk);
            start = 1'b0;

            // Verify that the module stored its inputs
            data_in = ~block_input;
            counter_block = ~ctr;
            key = 128'd0;

            finished = 1'b0;

            for (integer n = 0; n < 100 && !finished; n++) begin
                @(negedge clk);

                if (done) begin

                    if (data_out !== expected) begin
                        $display(
                            "FAIL block=%0d decrypt=%0d expected=%032h got=%032h",
                            number, decrypt, expected, data_out
                        );

                        $fatal(1, "AES-CTR mismatch");
                    end

                    $display(
                        "PASS AES-CTR block=%0d decrypt=%0d output=%032h",
                        number, decrypt, data_out
                    );

                    finished = 1'b1;
                end
            end

            if (!finished)
                $fatal(1, "AES-CTR timed out");

        end
    endtask

    initial begin

        $dumpvars(0, aes128_ctr_tb);

        // NIST AES-128 CTR plaintext blocks

        pt[0] = 128'h6bc1bee22e409f96e93d7e117393172a;
        pt[1] = 128'hae2d8a571e03ac9c9eb76fac45af8e51;
        pt[2] = 128'h30c81c46a35ce411e5fbc1191a0a52ef;
        pt[3] = 128'hf69f2445df4f9b17ad2b417be66c3710;

        // Expected ciphertext blocks

        ct[0] = 128'h874d6191b620e3261bef6864990db6ce;
        ct[1] = 128'h9806f66b7970fdff8617187bb9fffdff;
        ct[2] = 128'h5ae4df3edbd5d35e5b4f09020db03eab;
        ct[3] = 128'h1e031dda2fbe03d1792170a0f3009cee;

        repeat (4) @(negedge clk);
        reset_n = 1'b1;

        // Test encryption

        for (integer i = 0; i < 4; i++) begin
            run_one(
                pt[i],
                CTR0 + i,
                ct[i],
                i,
                1'b0
            );
        end

        // Test decryption using the same AES core

        for (integer i = 0; i < 4; i++) begin
            run_one(
                ct[i],
                CTR0 + i,
                pt[i],
                i,
                1'b1
            );
        end

        $display(
            "ALL AES-128-CTR ENCRYPTION AND DECRYPTION TESTS PASSED"
        );

        $finish;

    end

endmodule
