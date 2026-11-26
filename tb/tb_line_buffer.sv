`timescale 1ns / 1ps

//==============================================================================
// UNIT TEST : line_buffer_unit
// Purpose : Self-checking test of the line buffer column output and valid_out.
//           A small image width is used so row wrapping is easy to see in the
//           waveform. The stream contains random STALLS (valid_in low) to
//           prove the buffer holds its state while no pixel arrives.
//
//           Expected behaviour (row 0 = newest), checked on every cycle:
//               expected_valid = (m >= (NKY-1)*IMAGE_WIDTH)
//               where m = (index of last accepted pixel) - (NKY-2)
//               and when valid_out is high:
//                 data_col_out[r] == pixel[m - r*IMAGE_WIDTH]
// Usage   : Set as simulation top in Vivado -> Run Behavioral Simulation
//           -> "run all". Result is printed in the Tcl console.
//==============================================================================
module tb_line_buffer;

    parameter int PIX_WIDTH   = 16;
    parameter int IMAGE_WIDTH = 4;
    parameter int NKY         = 3;
    parameter int NUM_ROWS    = 8;  // rows of pixels to stream
    parameter bit STALLS      = 1;  // 1 = insert random valid gaps

    localparam int NUM_PIX = IMAGE_WIDTH * NUM_ROWS;

    logic                          clk;
    logic                          rst;
    logic                          valid_in;
    logic [PIX_WIDTH-1:0]          pixel_in;
    logic [NKY-1:0][PIX_WIDTH-1:0] data_col_out;
    logic                          valid_out;

    // Convenience signals for waveform inspection
    logic [PIX_WIDTH-1:0] row0_new, row1_delayed, row2_old;
    assign row0_new     = data_col_out[0];
    assign row1_delayed = data_col_out[1];
    assign row2_old     = data_col_out[NKY-1];

    line_buffer_unit #(
        .PIX_WIDTH   (PIX_WIDTH),
        .IMAGE_WIDTH (IMAGE_WIDTH),
        .NKY         (NKY)
    ) uut (
        .clk          (clk),
        .rst          (rst),
        .valid_in     (valid_in),
        .pixel_in     (pixel_in),
        .data_col_out (data_col_out),
        .valid_out    (valid_out)
    );

    initial begin
        clk = 1'b0;
        forever #5 clk = ~clk;
    end

    //--------------------------------------------------------------------------
    // Reference history + checker
    //--------------------------------------------------------------------------
    logic [PIX_WIDTH-1:0] hist [0:NUM_PIX-1];
    int accepted, checks, errors;

    always @(posedge clk) begin
        if (!rst && valid_in) begin
            hist[accepted] <= pixel_in;
            accepted       <= accepted + 1;
        end
    end

    // Check in the middle of the cycle (after the DUT has updated)
    always @(negedge clk) begin
        if (!rst) begin
            int m;
            bit exp_valid;
            m         = (accepted - 1) - (NKY - 2);
            exp_valid = (accepted > 0) && (m - (NKY - 1) * IMAGE_WIDTH >= 0);

            if (valid_out !== exp_valid) begin
                errors++;
                if (errors <= 10)
                    $display("  FAIL @%0t valid_out mismatch : got %b, expected %b (accepted=%0d)",
                             $time, valid_out, exp_valid, accepted);
            end else if (valid_out) begin
                for (int r = 0; r < NKY; r++) begin
                    if (data_col_out[r] !== hist[m - r*IMAGE_WIDTH]) begin
                        errors++;
                        if (errors <= 10)
                            $display("  FAIL @%0t row %0d : got %0d, expected %0d",
                                     $time, r, data_col_out[r], hist[m - r*IMAGE_WIDTH]);
                    end
                end
                checks++;
            end
        end
    end

    //--------------------------------------------------------------------------
    // Stimulus
    // Pixel value = (row+1)*10 + (col+1) -> row 0 = 11,12,13,14 ; row 1 = 21..
    //--------------------------------------------------------------------------
    initial begin
        rst = 1'b1; valid_in = 1'b0; pixel_in = '0;
        accepted = 0; checks = 0; errors = 0;

        $display("================================================================");
        $display("  LINE BUFFER TEST (IMAGE_WIDTH=%0d, NKY=%0d, STALLS=%0d)",
                 IMAGE_WIDTH, NKY, STALLS);
        $display("================================================================");

        repeat (3) @(posedge clk);
        rst <= 1'b0;

        for (int row = 0; row < NUM_ROWS; row++) begin
            for (int col = 0; col < IMAGE_WIDTH; col++) begin
                while (STALLS && ($urandom_range(0, 3) == 0)) begin
                    @(posedge clk);
                    valid_in <= 1'b0;
                    pixel_in <= 16'hDEAD; // garbage must be ignored
                end
                @(posedge clk);
                valid_in <= 1'b1;
                pixel_in <= (row + 1) * 10 + (col + 1);
            end
        end

        @(posedge clk);
        valid_in <= 1'b0;
        repeat (5) @(posedge clk);

        $display("  Column checks : %0d", checks);
        $display("  Errors        : %0d", errors);
        if (errors == 0 && checks > 0)
            $display("  *** LINE BUFFER TEST PASSED ***");
        else
            $display("  *** LINE BUFFER TEST FAILED ***");
        $display("================================================================");
        $finish;
    end

endmodule
