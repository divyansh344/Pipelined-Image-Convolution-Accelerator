`timescale 1ns / 1ps

// =============================================================================
// conv_layer_top : Pipelined 2-D convolution accelerator (top level)
//
//   pixel stream -> line_buffer_unit -> conv_reg_array -> mac_array -> results
//                      (valid_out)        (valid_out)     (valid_out)
//                                                            ^
//                                     weight_buffer ---------+
//
// Each pipelined submodule propagates its own valid strobe in lock-step with
// its data registers, so output_valid_out aligns automatically with
// results_data_flat without hardcoded latency counters in the top level.
// =============================================================================
module conv_layer_top #(
    parameter int DATA_WIDTH   = 16,
    parameter int IMAGE_WIDTH  = 640,
    parameter int IMAGE_HEIGHT = IMAGE_WIDTH, // defaults to a square image
    parameter int POF          = 4,           // Parallel output filters

    // --- 1. KERNEL DIMENSIONS ---
    parameter int NKX = 3,                    // Kernel width
    parameter int NKY = 3,                    // Kernel height

    // --- 2. PARALLELISM DIMENSIONS ---
    parameter int PIX = 1,                    // Parallel output pixels X
    parameter int PIY = 1                     // Parallel output pixels Y
)(
    input  logic clk,
    input  logic rst,

    // --- CONTROL INTERFACE ---
    input  logic start,                       // Reserved for external FSM/DMA integration
    output logic done,                        // Image processing complete

    // --- WEIGHT LOADING INTERFACE ---
    input  logic load_weights,                // High = Loading weights, Low = Processing
    input  logic [DATA_WIDTH-1:0] weight_in,
    input  logic [$clog2(POF * NKX * NKY)-1:0] weight_addr,

    // --- PIXEL INPUT STREAM (From DMA) ---
    input  logic pixel_valid_in,
    input  logic [DATA_WIDTH-1:0] pixel_data_in,

    // --- OUTPUT STREAM (To Output Buffer) ---
    output logic output_valid_out,
    output logic [POF*PIX*PIY-1:0][2*DATA_WIDTH:0] results_data_flat
);

    localparam int ACC_WIDTH = 2*DATA_WIDTH + 1;

    logic input_valid; // Gated input signal (a real pixel is accepted)
    logic pipe_en;     // Advances line buffer + sliding window (input_valid OR flush)

    // =========================================================================
    // 1. INTERNAL INTERCONNECT (Packed Multi-Dimensional Buses)
    // =========================================================================
    logic [NKY-1:0][DATA_WIDTH-1:0]                         lb_column_data;
    logic                                                   lb_col_valid;

    logic [PIX*PIY-1:0][NKY-1:0][NKX-1:0][DATA_WIDTH-1:0]   window_data;
    logic                                                   window_valid;

    logic [POF-1:0][NKY-1:0][NKX-1:0][DATA_WIDTH-1:0]       weights_connected;

    // =========================================================================
    // 2. SUBMODULE INSTANTIATIONS
    // =========================================================================

    // A. WEIGHT BUFFER
    weight_buffer #(
        .DATA_WIDTH (DATA_WIDTH),
        .POF        (POF),
        .NKX        (NKX),
        .NKY        (NKY)
    ) u_weight_buf (
        .clk         (clk),
        .rst         (rst),
        .we          (load_weights),
        .w_addr      (weight_addr),
        .w_data_in   (weight_in),
        .weights_out (weights_connected)
    );

    // B. LINE BUFFER
    line_buffer_unit #(
        .PIX_WIDTH   (DATA_WIDTH),
        .IMAGE_WIDTH (IMAGE_WIDTH),
        .NKY         (NKY)
    ) u_line_buf (
        .clk          (clk),
        .rst          (rst),
        .valid_in     (pipe_en),
        .pixel_in     (pixel_data_in),
        .data_col_out (lb_column_data),
        .valid_out    (lb_col_valid)
    );

    // C. CONV REGISTER ARRAY (The Sliding Window)
    conv_reg_array #(
        .PIX_WIDTH (DATA_WIDTH),
        .NKX       (NKX),
        .NKY       (NKY),
        .STRIDE    (1)
    ) u_shift_regs (
        .clk           (clk),
        .rst           (rst),
        .enable        (pipe_en),
        .col_valid_in  (lb_col_valid),
        .new_pixel_col (lb_column_data),
        .window_data   (window_data[0]),
        .valid_out     (window_valid)
    );

    // D. MAC ARRAY (The Compute Engine)
    mac_array #(
        .PIX_WIDTH (DATA_WIDTH),
        .ACC_WIDTH (ACC_WIDTH),
        .NKX       (NKX),
        .NKY       (NKY),
        .POF       (POF),
        .PIX       (PIX),
        .PIY       (PIY)
    ) u_mac_engine (
        .clk         (clk),
        .rst         (rst),
        .valid_in    (window_valid),
        .pixel_data  (window_data),
        .weight_data (weights_connected),
        .results     (results_data_flat),
        .valid_out   (output_valid_out)
    );

    // =========================================================================
    // 3. FRAME CONTROL LOGIC (Ingestion, End-of-Frame Flush, & Done)
    // =========================================================================
    localparam int WARMUP_CYCLES    = ((NKY - 1) * IMAGE_WIDTH) + (NKX - 1);
    localparam int TOTAL_PIXELS     = IMAGE_WIDTH * IMAGE_HEIGHT;
    localparam int EXPECTED_OUTPUTS = TOTAL_PIXELS - WARMUP_CYCLES;
    localparam int FLUSH_CYCLES     = NKY - 1; // Drain final columns out of line_buffer_unit

    logic [31:0]                     input_pixel_counter;
    logic [31:0]                     output_pixel_counter;
    logic [$clog2(FLUSH_CYCLES+1):0] flush_counter;
    logic                            flushing;

    // Accept pixels only up to TOTAL_PIXELS
    assign input_valid = pixel_valid_in && !load_weights &&
                         (input_pixel_counter < TOTAL_PIXELS);

    // After the last pixel, pulse the front-end FLUSH_CYCLES more times so the
    // final columns leave line_buffer_unit and enter conv_reg_array.
    assign flushing = (input_pixel_counter == TOTAL_PIXELS) &&
                      (flush_counter < FLUSH_CYCLES);

    assign pipe_en = input_valid || flushing;

    // Input Pixel Counter
    always_ff @(posedge clk) begin
        if (rst)
            input_pixel_counter <= '0;
        else if (input_valid)
            input_pixel_counter <= input_pixel_counter + 1'b1;
    end

    // Flush Counter
    always_ff @(posedge clk) begin
        if (rst)
            flush_counter <= '0;
        else if (flushing)
            flush_counter <= flush_counter + 1'b1;
    end

    // Output Counter & Done Flag
    always_ff @(posedge clk) begin
        if (rst)
            output_pixel_counter <= '0;
        else if (output_valid_out && (output_pixel_counter < EXPECTED_OUTPUTS))
            output_pixel_counter <= output_pixel_counter + 1'b1;
    end

    assign done = (output_pixel_counter >= EXPECTED_OUTPUTS);

endmodule
