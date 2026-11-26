`timescale 1ns / 1ps

//==============================================================================
// UNIT TEST : mac_unit
// Purpose : Verify the 3-stage pipelined MAC with lock-step valid propagation:
//             result_out = pixel * weight + accumulator_in   (when valid_out=1)
//           Drives back-to-back vectors AND random valid_in bubbles (garbage
//           data on idle cycles must not produce spurious valid_out pulses).
// Usage   : Set as simulation top in Vivado -> Run Behavioral Simulation
//           -> "run all". Result is printed in the Tcl console.
//==============================================================================
module tb_mac_unit;

    parameter int DATA_WIDTH = 16;
    parameter int NUM_TESTS  = 2000;
    localparam int RW        = 2*DATA_WIDTH + 1;

    logic                         clk;
    logic                         rst;
    logic                         valid_in;
    logic signed [DATA_WIDTH-1:0] pixel;
    logic signed [DATA_WIDTH-1:0] weight;
    logic signed [RW-1:0]         accumulator_in;
    logic signed [RW-1:0]         result_out;
    logic                         valid_out;

    mac_unit #(
        .DATA_WIDTH (DATA_WIDTH)
    ) uut (
        .clk            (clk),
        .rst            (rst),
        .valid_in       (valid_in),
        .pixel          (pixel),
        .weight         (weight),
        .accumulator_in (accumulator_in),
        .result_out     (result_out),
        .valid_out      (valid_out)
    );

    initial begin
        clk = 1'b0;
        forever #5 clk = ~clk;
    end

    // Reference FIFO queue storing expected results for each valid transaction
    logic signed [RW-1:0] exp_q[$];
    int sent_cnt, checked_cnt, errors;
    int cycle_cnt, first_in_cycle, first_out_cycle;

    //--------------------------------------------------------------------------
    // Stimulus: directed corner cases + random vectors with random valid gaps
    //--------------------------------------------------------------------------
    initial begin
        rst = 1'b1; valid_in = 1'b0; pixel = '0; weight = '0; accumulator_in = '0;
        sent_cnt = 0; checked_cnt = 0; errors = 0;
        cycle_cnt = 0; first_in_cycle = -1; first_out_cycle = -1;

        $display("================================================================");
        $display("  MAC UNIT TEST  (%0d vectors with valid_in/valid_out check)", NUM_TESTS);
        $display("================================================================");

        repeat (4) @(posedge clk);
        rst <= 1'b0;

        for (int t = 0; t < NUM_TESTS; t++) begin
            // Insert random idle bubbles after the initial back-to-back corner cases
            while (t >= 20 && ($urandom_range(0, 3) == 0)) begin
                @(posedge clk);
                valid_in       <= 1'b0;
                pixel          <= $signed($urandom());
                weight         <= $signed($urandom());
                accumulator_in <= $signed($urandom());
            end

            @(posedge clk);
            valid_in <= 1'b1;
            unique case (t)
                0: begin pixel <= 16'sd255;    weight <= -16'sd1;     accumulator_in <= '0;          end
                1: begin pixel <= 16'sd3;      weight <= 16'sd4;      accumulator_in <= 33'sd100;    end
                2: begin pixel <= -16'sd32768; weight <= -16'sd32768; accumulator_in <= '0;          end
                3: begin pixel <= 16'sd32767;  weight <= -16'sd32768; accumulator_in <= -33'sd5;     end
                4: begin pixel <= 16'sd0;      weight <= 16'sd1234;   accumulator_in <= -33'sd77777; end
                default: begin
                    pixel          <= $signed($urandom());
                    weight         <= $signed($urandom());
                    accumulator_in <= $signed($urandom()) >>> 2; // keep away from overflow
                end
            endcase
        end

        // Drain pipeline
        @(posedge clk);
        valid_in <= 1'b0; pixel <= '0; weight <= '0; accumulator_in <= '0;
        repeat (10) @(posedge clk);

        $display("----------------------------------------------------------------");
        $display("  Measured latency: %0d cycles", first_out_cycle - first_in_cycle);
        $display("  Vectors sent    : %0d", sent_cnt);
        $display("  Vectors checked : %0d", checked_cnt);
        $display("  Errors          : %0d", errors);
        if (errors == 0 && checked_cnt == NUM_TESTS && exp_q.size() == 0 &&
            (first_out_cycle - first_in_cycle) == 3)
            $display("  *** MAC UNIT TEST PASSED ***");
        else
            $display("  *** MAC UNIT TEST FAILED ***");
        $display("================================================================");
        $finish;
    end

    //--------------------------------------------------------------------------
    // Reference model + valid_out checker
    //--------------------------------------------------------------------------
    always @(posedge clk) begin
        if (!rst) begin
            cycle_cnt <= cycle_cnt + 1;

            // Capture input transaction sampled by DUT on this edge
            if (valid_in) begin
                if (first_in_cycle < 0) first_in_cycle = cycle_cnt;
                exp_q.push_back(pixel * weight + accumulator_in);
                sent_cnt++;
            end

            // Check output whenever valid_out is asserted
            if (valid_out) begin
                logic signed [RW-1:0] exp_val;
                if (first_out_cycle < 0) first_out_cycle = cycle_cnt;

                if (exp_q.size() == 0) begin
                    errors++;
                    if (errors <= 10)
                        $display("  FAIL @%0t : spurious valid_out #%0d", $time, checked_cnt);
                end else begin
                    exp_val = exp_q.pop_front();
                    if (result_out !== exp_val) begin
                        errors++;
                        if (errors <= 10)
                            $display("  FAIL @%0t vector %0d : got %0d, expected %0d",
                                     $time, checked_cnt, result_out, exp_val);
                    end
                end
                checked_cnt++;
            end
        end
    end

endmodule
