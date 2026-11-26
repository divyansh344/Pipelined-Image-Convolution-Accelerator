`timescale 1ns / 1ps

//==============================================================================
// SYSTEM TEST : conv_layer_top  (self-checking)
//
// A behavioural reference model inside the testbench computes the expected
// convolution for EVERY output and compares it with all POF filter outputs.
//
//   TEST 1 : All-ones kernel, constant pixel = 5      -> every output = 45
//   TEST 2 : Sobel Gx / Gy / Laplacian / Identity on a random image
//   TEST 3 : Random signed kernels, random image, random input STALLS
//
// Window convention used by the hardware (and by the model below):
//   window[y][x], y = 0 is the NEWEST row, x = 0 is the OLDEST column
//   weight index  = f*NKX*NKY + y*NKX + x
//   output n (n = WARMUP .. TOTAL-1) uses input pixels
//         img[ n - y*IMAGE_WIDTH - (NKX-1-x) ]
//
// Usage : Set as simulation top in Vivado -> Run Behavioral Simulation
//         -> "run all". Results are printed in the Tcl console.
//==============================================================================
module tb_conv_layer_top;

    //==========================================================================
    // CONFIGURATION PARAMETERS
    //==========================================================================
    parameter int DATA_WIDTH   = 16;
    parameter int IMAGE_WIDTH  = 12;
    parameter int IMAGE_HEIGHT = 10;
    parameter int POF          = 4;
    parameter int NKX          = 3;
    parameter int NKY          = 3;
    parameter int PIX          = 1;
    parameter int PIY          = 1;

    localparam int RESULT_WIDTH        = 2*DATA_WIDTH + 1;
    localparam int KSIZE               = NKX * NKY;
    localparam int TOTAL_WEIGHTS       = POF * KSIZE;
    localparam int WARMUP_CYCLES       = ((NKY - 1) * IMAGE_WIDTH) + (NKX - 1);
    localparam int TOTAL_PIXELS        = IMAGE_WIDTH * IMAGE_HEIGHT;
    localparam int VALID_OUTPUT_PIXELS = TOTAL_PIXELS - WARMUP_CYCLES;

    //==========================================================================
    // SIGNAL DECLARATIONS
    //==========================================================================
    logic clk, rst, start, done;
    logic load_weights;
    logic [DATA_WIDTH-1:0] weight_in;
    logic [$clog2(TOTAL_WEIGHTS)-1:0] weight_addr;
    logic pixel_valid_in;
    logic [DATA_WIDTH-1:0] pixel_data_in;
    logic output_valid_out;
    logic [POF*PIX*PIY-1:0][RESULT_WIDTH-1:0] result_data_flat;

    // Human-readable signals for waveform inspection
    logic signed [RESULT_WIDTH-1:0] filter_0_out, filter_1_out, filter_2_out, filter_3_out;
    assign filter_0_out = $signed(result_data_flat[0]);
    assign filter_1_out = $signed(result_data_flat[1]);
    assign filter_2_out = $signed(result_data_flat[2]);
    assign filter_3_out = $signed(result_data_flat[3]);

    //==========================================================================
    // INSTANTIATE DUT
    //==========================================================================
    conv_layer_top #(
        .DATA_WIDTH   (DATA_WIDTH),
        .IMAGE_WIDTH  (IMAGE_WIDTH),
        .IMAGE_HEIGHT (IMAGE_HEIGHT),
        .POF          (POF),
        .NKX          (NKX),
        .NKY          (NKY),
        .PIX          (PIX),
        .PIY          (PIY)
    ) dut (
        .clk               (clk),
        .rst               (rst),
        .start             (start),
        .done              (done),
        .load_weights      (load_weights),
        .weight_in         (weight_in),
        .weight_addr       (weight_addr),
        .pixel_valid_in    (pixel_valid_in),
        .pixel_data_in     (pixel_data_in),
        .output_valid_out  (output_valid_out),
        .results_data_flat (result_data_flat)
    );

    //==========================================================================
    // CLOCK GENERATION (100MHz)
    //==========================================================================
    initial begin
        clk = 1'b0;
        forever #5 clk = ~clk;
    end

    //==========================================================================
    // TEST DATA & VARIABLES
    //==========================================================================
    logic signed [DATA_WIDTH-1:0] w_mem   [0:TOTAL_WEIGHTS-1];
    logic        [DATA_WIDTH-1:0] img_mem [0:TOTAL_PIXELS-1];

    int  output_count, error_count, total_errors;
    time first_valid_time;
    int  stall_prob; // 0 = no stalls, N = stall with probability 1/N
    bit  checking;

    //==========================================================================
    // REFERENCE MODEL
    //==========================================================================
    function automatic logic signed [RESULT_WIDTH-1:0] golden(int filt, int n);
        logic signed [RESULT_WIDTH-1:0] acc = '0;
        logic signed [DATA_WIDTH:0]     pix;
        for (int gy = 0; gy < NKY; gy++) begin
            for (int gx = 0; gx < NKX; gx++) begin
                pix = $signed({1'b0, img_mem[n - gy*IMAGE_WIDTH - (NKX - 1 - gx)]});
                acc += w_mem[filt*KSIZE + gy*NKX + gx] * pix;
            end
        end
        return acc;
    endfunction

    //==========================================================================
    // TASKS
    //==========================================================================
    task automatic apply_reset();
        rst            <= 1'b1;
        start          <= 1'b0;
        load_weights   <= 1'b0;
        weight_in      <= '0;
        weight_addr    <= '0;
        pixel_valid_in <= 1'b0;
        pixel_data_in  <= '0;
        repeat (5) @(posedge clk);
        rst <= 1'b0;
        repeat (2) @(posedge clk);
    endtask

    task automatic load_kernel();
        for (int i = 0; i < TOTAL_WEIGHTS; i++) begin
            @(posedge clk);
            load_weights <= 1'b1;
            weight_addr  <= i;
            weight_in    <= w_mem[i];
        end
        @(posedge clk);
        load_weights <= 1'b0;
        repeat (3) @(posedge clk);
    endtask

    task automatic stream_image();
        output_count     = 0;
        error_count      = 0;
        first_valid_time = 0;
        checking         = 1'b1;
        start           <= 1'b1;

        fork
            // Worker 1: Stream pixels (optionally with random stalls)
            begin
                for (int i = 0; i < TOTAL_PIXELS; i++) begin
                    while (stall_prob != 0 && ($urandom() % stall_prob) == 0) begin
                        @(posedge clk);
                        pixel_valid_in <= 1'b0;
                        pixel_data_in  <= $urandom(); // garbage, must be ignored
                    end
                    @(posedge clk);
                    pixel_valid_in <= 1'b1;
                    pixel_data_in  <= img_mem[i];
                end
                @(posedge clk);
                pixel_valid_in <= 1'b0;
            end

            // Worker 2: Wait for completion
            begin
                wait (done);
            end
        join

        repeat (10) @(posedge clk); // catch any illegal extra valid pulses
        checking = 1'b0;
        start   <= 1'b0;

        $display("  Outputs received : %0d / %0d expected", output_count, VALID_OUTPUT_PIXELS);
        $display("  First valid at   : %0t", first_valid_time);
        $display("  Errors           : %0d", error_count);
        if (output_count != VALID_OUTPUT_PIXELS) begin
            $display("  FAIL - output count mismatch");
            error_count++;
        end
        if (error_count == 0) $display("  >>> PASS");
        else                  $display("  >>> FAIL");
        total_errors += error_count;
    endtask

    //==========================================================================
    // OUTPUT MONITOR & CHECKER
    //==========================================================================
    always @(posedge clk) begin
        if (checking && output_valid_out) begin
            int n_idx;
            logic signed [RESULT_WIDTH-1:0] got, exp_v;

            n_idx = WARMUP_CYCLES + output_count;
            if (output_count == 0) first_valid_time = $time;

            if (output_count >= VALID_OUTPUT_PIXELS) begin
                error_count++;
                $display("  FAIL @%0t : unexpected extra output #%0d", $time, output_count);
            end else begin
                for (int f = 0; f < POF; f++) begin
                    got   = $signed(result_data_flat[f]);
                    exp_v = golden(f, n_idx);
                    if (got !== exp_v) begin
                        error_count++;
                        if (error_count <= 10)
                            $display("  FAIL @%0t : output #%0d filter %0d : got %0d, expected %0d",
                                     $time, output_count, f, got, exp_v);
                    end
                end
            end
            output_count++;
        end
    end

    //==========================================================================
    // MAIN TEST SEQUENCE
    //==========================================================================
    initial begin
        rst = 1'b1; start = 1'b0; load_weights = 1'b0; weight_in = '0; weight_addr = '0;
        pixel_valid_in = 1'b0; pixel_data_in = '0;
        checking = 1'b0; output_count = 0; error_count = 0; total_errors = 0;
        stall_prob = 0;

        $display("================================================================================");
        $display("           CONVOLUTION ACCELERATOR - SELF-CHECKING SYSTEM TEST");
        $display("================================================================================");
        $display("  Image Size      : %0d x %0d", IMAGE_WIDTH, IMAGE_HEIGHT);
        $display("  Kernel Size     : %0d x %0d", NKX, NKY);
        $display("  Output Filters  : %0d", POF);
        $display("  Warmup Cycles   : %0d", WARMUP_CYCLES);
        $display("  Expected Outputs: %0d per test", VALID_OUTPUT_PIXELS);
        $display("================================================================================");

        // TEST 1 : All-Ones Kernel, Constant Input (expected 9 x 1 x 5 = 45)
        $display("\n[TEST 1] All-ones kernel, constant pixel = 5 (expect %0d)", KSIZE*5);
        apply_reset();
        for (int i = 0; i < TOTAL_WEIGHTS; i++) w_mem[i]   = 1;
        for (int i = 0; i < TOTAL_PIXELS;  i++) img_mem[i] = 5;
        load_kernel();
        stall_prob = 0;
        stream_image();

        // TEST 2 : Sobel Gx, Sobel Gy, Laplacian, Identity on a random image
        $display("\n[TEST 2] Sobel Gx / Sobel Gy / Laplacian / Identity, random 8-bit image");
        apply_reset();
        for (int i = 0; i < TOTAL_WEIGHTS; i++) w_mem[i] = 0;
        if (NKX == 3 && NKY == 3 && POF >= 4) begin
            // Filter 0 : Sobel Gx           Filter 1 : Sobel Gy
            w_mem[0]=-1; w_mem[1]= 0; w_mem[2]= 1;   w_mem[ 9]=-1; w_mem[10]=-2; w_mem[11]=-1;
            w_mem[3]=-2; w_mem[4]= 0; w_mem[5]= 2;   w_mem[12]= 0; w_mem[13]= 0; w_mem[14]= 0;
            w_mem[6]=-1; w_mem[7]= 0; w_mem[8]= 1;   w_mem[15]= 1; w_mem[16]= 2; w_mem[17]= 1;
            // Filter 2 : Laplacian          Filter 3 : Identity (centre tap)
            w_mem[18]= 0; w_mem[19]=-1; w_mem[20]= 0;
            w_mem[21]=-1; w_mem[22]= 4; w_mem[23]=-1;
            w_mem[24]= 0; w_mem[25]=-1; w_mem[26]= 0;
            w_mem[31]= 1;
        end else begin
            for (int i = 0; i < TOTAL_WEIGHTS; i++) w_mem[i] = $urandom_range(0, 6) - 3;
        end
        for (int i = 0; i < TOTAL_PIXELS; i++) img_mem[i] = $urandom_range(0, 255);
        load_kernel();
        stall_prob = 0;
        stream_image();

        // TEST 3 : Random signed kernels + random image + random input stalls
        $display("\n[TEST 3] Random signed kernels, random image, random valid gaps");
        apply_reset();
        for (int i = 0; i < TOTAL_WEIGHTS; i++) w_mem[i]   = $urandom_range(0, 255) - 128;
        for (int i = 0; i < TOTAL_PIXELS;  i++) img_mem[i] = $urandom_range(0, 255);
        load_kernel();
        stall_prob = 3; // ~1/3 of cycles are stalls
        stream_image();

        // RESULT SUMMARY
        $display("\n================================================================================");
        if (total_errors == 0)
            $display("                       *** ALL TESTS PASSED ***");
        else
            $display("                 *** TEST FAILED : %0d total errors ***", total_errors);
        $display("================================================================================\n");
        $finish;
    end

    //==========================================================================
    // TIMEOUT WATCHDOG
    //==========================================================================
    initial begin
        #10_000_000;
        $display("\nERROR: Simulation timeout (done never asserted?)");
        $finish;
    end

endmodule
