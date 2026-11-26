`timescale 1ns / 1ps

//==============================================================================
// IMAGE PROCESSING TESTBENCH  -  Sobel edge detection on a real BMP image
//
//  1. Reads an 8-bit grayscale BMP (default: lena_gray.bmp, 512 x 512)
//  2. Loads Sobel Gx (filter 0) and Sobel Gy (filter 1) into the accelerator
//  3. Streams every pixel through conv_layer_top (1 pixel / clock)
//  4. Writes three BMPs:
//        output_vertical.bmp    |Gx|            (vertical edges)
//        output_horizontal.bmp  |Gy|            (horizontal edges)
//        output_combined.bmp    min(|Gx|+|Gy|, 255)
//
//  Output pixels are written back at the position of the CENTRE of their 3x3
//  window, so input and output images are pixel-aligned. Pixels whose window
//  would fall outside the image (1-pixel border, incl. the windows that wrap
//  from one row to the next) are written as 0.
//
//  VIVADO: the files are opened relative to the simulation run directory
//          (<project>.sim/sim_1/behav/xsim). Either copy lena_gray.bmp there,
//          or change INPUT_BMP / OUT_* below to absolute paths using
//          forward slashes, e.g. "D:/GitDemo/.../sim/input/lena_gray.bmp".
//          Then "Run Behavioral Simulation" and type:  run all
//==============================================================================

`define INPUT_BMP   "lena_gray.bmp"
`define OUT_VERT    "output_vertical.bmp"
`define OUT_HORIZ   "output_horizontal.bmp"
`define OUT_COMB    "output_combined.bmp"
`define HEADER_SIZE 1078                // 14 file + 40 info + 256*4 palette
`define IMG_WIDTH   512
`define IMG_HEIGHT  512

module tb_image_processing;

    //==========================================================================
    // PARAMETERS
    //==========================================================================
    parameter int DATA_WIDTH   = 16;
    parameter int IMAGE_WIDTH  = `IMG_WIDTH;
    parameter int IMAGE_HEIGHT = `IMG_HEIGHT;
    parameter int NKX          = 3;
    parameter int NKY          = 3;
    parameter int POF          = 4;
    parameter int PIX          = 1;
    parameter int PIY          = 1;
    parameter bit STALLS       = 0; // 1 = insert random gaps in pixel_valid_in

    localparam int RESULT_WIDTH     = 2*DATA_WIDTH + 1;
    localparam int WARMUP_CYCLES    = ((NKY - 1) * IMAGE_WIDTH) + (NKX - 1);
    localparam int TOTAL_PIXELS     = IMAGE_WIDTH * IMAGE_HEIGHT;
    localparam int EXPECTED_OUTPUTS = TOTAL_PIXELS - WARMUP_CYCLES;
    // output #k belongs to the window centred on input pixel #(k + CENTER_OFFSET)
    localparam int CENTER_OFFSET    = ((NKY - 1) / 2) * IMAGE_WIDTH + (NKX - 1) / 2;

    //==========================================================================
    // DUT SIGNALS
    //==========================================================================
    logic clk, rst, start, done;
    logic load_weights;
    logic [DATA_WIDTH-1:0] weight_in;
    logic [$clog2(POF*NKX*NKY)-1:0] weight_addr;
    logic pixel_valid_in;
    logic [DATA_WIDTH-1:0] pixel_data_in;
    logic output_valid_out;
    logic [POF*PIX*PIY-1:0][RESULT_WIDTH-1:0] results_data_flat;

    //==========================================================================
    // FILE HANDLING / IMAGE BUFFERS
    //==========================================================================
    int file_in, file_out_vert, file_out_horiz, file_out_combined;
    int byte_in;
    int pixels_received, pixels_written;

    logic [7:0] header    [0:`HEADER_SIZE-1];
    logic [7:0] img_out_v [0:TOTAL_PIXELS-1];
    logic [7:0] img_out_h [0:TOTAL_PIXELS-1];
    logic [7:0] img_out_c [0:TOTAL_PIXELS-1];

    int bmp_offset, bmp_width, bmp_height, bmp_bpp;
    int min_v, max_v, min_h, max_h;
    longint sum_v, sum_h;

    //==========================================================================
    // INSTANTIATE DUT
    //==========================================================================
    conv_layer_top #(
        .DATA_WIDTH   (DATA_WIDTH),
        .IMAGE_WIDTH  (IMAGE_WIDTH),
        .IMAGE_HEIGHT (IMAGE_HEIGHT),
        .NKX          (NKX),
        .NKY          (NKY),
        .POF          (POF),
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
        .results_data_flat (results_data_flat)
    );

    //==========================================================================
    // CLOCK GENERATION (100MHz)
    //==========================================================================
    initial begin
        clk = 1'b0;
        forever #5 clk = ~clk;
    end

    //==========================================================================
    // MAIN TEST SEQUENCE
    //==========================================================================
    initial begin
        rst = 1'b1; start = 1'b0; load_weights = 1'b0; weight_in = '0; weight_addr = '0;
        pixel_valid_in = 1'b0; pixel_data_in = '0;
        pixels_received = 0; pixels_written = 0;

        min_v = 32'h7FFFFFFF; max_v = 0; sum_v = 0;
        min_h = 32'h7FFFFFFF; max_h = 0; sum_h = 0;

        // Output images start black (borders stay black)
        for (int i = 0; i < TOTAL_PIXELS; i++) begin
            img_out_v[i] = 8'd0;
            img_out_h[i] = 8'd0;
            img_out_c[i] = 8'd0;
        end

        $display("================================================================================");
        $display("           SOBEL EDGE DETECTION - IMAGE PROCESSING TEST");
        $display("================================================================================");
        $display("Configuration:");
        $display("  Image Size      : %0d x %0d", IMAGE_WIDTH, IMAGE_HEIGHT);
        $display("  Kernel Size     : %0d x %0d", NKX, NKY);
        $display("  Output Filters  : %0d", POF);
        $display("  Expected Outputs: %0d pixels", EXPECTED_OUTPUTS);
        $display("  Input stalls    : %0s", STALLS ? "ON" : "OFF");
        $display("================================================================================");

        // STEP 1: OPEN INPUT BMP
        $display("\n[STEP 1] Opening files...");
        file_in = $fopen(`INPUT_BMP, "rb");
        if (file_in == 0) begin
            $display("ERROR: Cannot open '%0s'", `INPUT_BMP);
            $display("Copy the image into the simulation run directory or use an absolute path.");
            $finish;
        end
        $display("  Input file opened");

        // STEP 2: READ & CHECK BMP HEADER
        $display("\n[STEP 2] Reading BMP header (%0d bytes)...", `HEADER_SIZE);
        for (int i = 0; i < `HEADER_SIZE; i++) begin
            byte_in = $fgetc(file_in);
            if (byte_in == -1) begin
                $display("ERROR: Unexpected EOF in header at byte %0d", i);
                $finish;
            end
            header[i] = byte_in[7:0];
        end
        bmp_offset = {header[13], header[12], header[11], header[10]};
        bmp_width  = {header[21], header[20], header[19], header[18]};
        bmp_height = {header[25], header[24], header[23], header[22]};
        bmp_bpp    = {header[29], header[28]};
        $display("  Pixel offset : %0d", bmp_offset);
        $display("  Width x Height x bpp : %0d x %0d x %0d", bmp_width, bmp_height, bmp_bpp);
        if (header[0] != "B" || header[1] != "M" || bmp_offset != `HEADER_SIZE ||
            bmp_width != IMAGE_WIDTH || bmp_height != IMAGE_HEIGHT || bmp_bpp != 8) begin
            $display("ERROR: Expected an 8-bit %0d x %0d grayscale BMP with a %0d-byte header",
                     IMAGE_WIDTH, IMAGE_HEIGHT, `HEADER_SIZE);
            $finish;
        end

        // STEP 3: RESET SEQUENCE
        $display("\n[STEP 3] Applying reset...");
        repeat (10) @(posedge clk);
        #1 rst = 1'b0;
        repeat (2) @(posedge clk);
        $display("  Reset released");

        // STEP 4: LOAD SOBEL KERNELS
        $display("\n[STEP 4] Loading Sobel kernels...");
        for (int i = 0; i < POF*NKX*NKY; i++) begin
            @(posedge clk);
            #1;
            load_weights = 1'b1;
            weight_addr  = i;

            // Filter 0: Sobel Gx (Vertical edges)
            if (i < 9) begin
                case (i % 9)
                    0: weight_in = -16'sd1;   1: weight_in = 16'sd0;   2: weight_in = 16'sd1;
                    3: weight_in = -16'sd2;   4: weight_in = 16'sd0;   5: weight_in = 16'sd2;
                    6: weight_in = -16'sd1;   7: weight_in = 16'sd0;   8: weight_in = 16'sd1;
                    default: weight_in = '0;
                endcase
            // Filter 1: Sobel Gy (Horizontal edges)
            end else if (i < 18) begin
                case (i % 9)
                    0: weight_in = -16'sd1;   1: weight_in = -16'sd2;  2: weight_in = -16'sd1;
                    3: weight_in = 16'sd0;    4: weight_in = 16'sd0;   5: weight_in = 16'sd0;
                    6: weight_in = 16'sd1;    7: weight_in = 16'sd2;   8: weight_in = 16'sd1;
                    default: weight_in = '0;
                endcase
            end else begin
                weight_in = '0;
            end
        end

        @(posedge clk);
        #1;
        load_weights = 1'b0;
        $display("  Kernels loaded: Sobel Gx, Gy, zeros, zeros");

        repeat (5) @(posedge clk);

        // STEP 5: STREAM PIXELS
        $display("\n[STEP 5] Streaming pixels...");
        start = 1'b1;

        for (int row = 0; row < IMAGE_HEIGHT; row++) begin
            for (int col = 0; col < IMAGE_WIDTH; col++) begin
                byte_in = $fgetc(file_in);
                if (byte_in == -1) begin
                    $display("ERROR: Unexpected EOF at pixel [%0d, %0d]", row, col);
                    $finish;
                end

                while (STALLS && ($urandom_range(0, 3) == 0)) begin
                    @(posedge clk);
                    #1;
                    pixel_valid_in = 1'b0;
                end

                @(posedge clk);
                #1;
                pixel_valid_in = 1'b1;
                pixel_data_in  = {8'd0, byte_in[7:0]};
                pixels_received++;
            end

            if ((row % 64) == 0)
                $display("  Progress: %0d/%0d rows", row, IMAGE_HEIGHT);
        end

        @(posedge clk);
        #1;
        pixel_valid_in = 1'b0;
        $display("  All %0d pixels streamed", pixels_received);

        // STEP 6: WAIT FOR COMPLETION
        $display("\n[STEP 6] Waiting for processing completion...");
        wait (done);
        $display("  Done signal received at time %0t", $time);
        repeat (20) @(posedge clk);
        $display("  Results received: %0d / %0d expected", pixels_written, EXPECTED_OUTPUTS);
        if (pixels_written != EXPECTED_OUTPUTS)
            $display("  WARNING: output count mismatch!");

        // STEP 7: WRITE OUTPUT IMAGES
        $display("\n[STEP 7] Writing output images...");
        file_out_vert     = $fopen(`OUT_VERT,  "wb");
        file_out_horiz    = $fopen(`OUT_HORIZ, "wb");
        file_out_combined = $fopen(`OUT_COMB,  "wb");
        if (file_out_vert == 0 || file_out_horiz == 0 || file_out_combined == 0) begin
            $display("ERROR: Cannot create output files");
            $finish;
        end

        for (int i = 0; i < `HEADER_SIZE; i++) begin
            $fwrite(file_out_vert,     "%c", header[i]);
            $fwrite(file_out_horiz,    "%c", header[i]);
            $fwrite(file_out_combined, "%c", header[i]);
        end
        for (int i = 0; i < TOTAL_PIXELS; i++) begin
            $fwrite(file_out_vert,     "%c", img_out_v[i]);
            $fwrite(file_out_horiz,    "%c", img_out_h[i]);
            $fwrite(file_out_combined, "%c", img_out_c[i]);
        end
        $display("  3 images written (%0d bytes each)", `HEADER_SIZE + TOTAL_PIXELS);

        // STEP 8: STATISTICS
        $display("\n[STEP 8] Processing Statistics (raw |G| over all outputs):");
        $display("  Vertical Filter (Gx)   : min %0d  max %0d  avg %0.2f",
                 min_v, max_v, $itor(sum_v) / $itor(EXPECTED_OUTPUTS));
        $display("  Horizontal Filter (Gy) : min %0d  max %0d  avg %0.2f",
                 min_h, max_h, $itor(sum_h) / $itor(EXPECTED_OUTPUTS));

        // STEP 9: CLEANUP
        $fclose(file_in);
        $fclose(file_out_vert);
        $fclose(file_out_horiz);
        $fclose(file_out_combined);

        $display("\n================================================================================");
        $display("                    SIMULATION COMPLETED SUCCESSFULLY");
        $display("================================================================================");
        $display("Output files generated:");
        $display("  - output_vertical.bmp   (Sobel Gx - vertical edges)");
        $display("  - output_horizontal.bmp (Sobel Gy - horizontal edges)");
        $display("  - output_combined.bmp   (Edge magnitude |Gx| + |Gy|)");
        $display("================================================================================\n");

        $finish;
    end

    //==========================================================================
    // OUTPUT CAPTURE & PROCESSING
    //==========================================================================
    always @(posedge clk) begin
        if (output_valid_out && pixels_written < EXPECTED_OUTPUTS) begin
            logic signed [RESULT_WIDTH-1:0] raw_vertical, raw_horizontal;
            logic signed [RESULT_WIDTH-1:0] abs_vertical, abs_horizontal;
            logic        [RESULT_WIDTH:0]   magnitude;
            int center_idx, center_col;

            raw_vertical   = $signed(results_data_flat[0]);
            raw_horizontal = $signed(results_data_flat[1]);
            abs_vertical   = (raw_vertical   < 0) ? -raw_vertical   : raw_vertical;
            abs_horizontal = (raw_horizontal < 0) ? -raw_horizontal : raw_horizontal;
            magnitude      = abs_vertical + abs_horizontal;

            center_idx = pixels_written + CENTER_OFFSET;
            center_col = center_idx % IMAGE_WIDTH;

            // Leave 1-pixel border (including row-wrap windows) black
            if (center_col >= (NKX - 1) / 2 && center_col <= IMAGE_WIDTH - 1 - (NKX - 1) / 2) begin
                img_out_v[center_idx] = (abs_vertical   > 255) ? 8'd255 : abs_vertical[7:0];
                img_out_h[center_idx] = (abs_horizontal > 255) ? 8'd255 : abs_horizontal[7:0];
                img_out_c[center_idx] = (magnitude      > 255) ? 8'd255 : magnitude[7:0];
            end

            pixels_written++;

            if (abs_vertical   < min_v) min_v = abs_vertical;
            if (abs_vertical   > max_v) max_v = abs_vertical;
            if (abs_horizontal < min_h) min_h = abs_horizontal;
            if (abs_horizontal > max_h) max_h = abs_horizontal;
            sum_v += abs_vertical;
            sum_h += abs_horizontal;
        end
    end

    //==========================================================================
    // TIMEOUT WATCHDOG
    //==========================================================================
    initial begin
        #200_000_000;
        $display("\n================================================================================");
        $display("ERROR: SIMULATION TIMEOUT");
        $display("  Pixels received: %0d / %0d", pixels_received, TOTAL_PIXELS);
        $display("  Pixels written:  %0d / %0d", pixels_written, EXPECTED_OUTPUTS);
        $display("================================================================================\n");
        $finish;
    end

    //==========================================================================
    // DONE SIGNAL MONITOR
    //==========================================================================
    always @(posedge done) begin
        $display("\n[INFO] Done signal asserted at time %0t", $time);
    end

endmodule
