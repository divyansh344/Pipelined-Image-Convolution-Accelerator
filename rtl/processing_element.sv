`timescale 1ns / 1ps

// =============================================================================
// processing_element : one complete NKX x NKY dot-product (one output pixel
//                      of one filter)
//
//   NKX*NKY parallel mac_units (multipliers, 3-cycle latency)
//     -> 2-stage pipelined adder tree
//
// valid_in propagates through the MAC units and both adder-tree register
// stages, so valid_out aligns automatically with result (5 cycles total).
// =============================================================================
module processing_element #(
    parameter int PIX_WIDTH = 16,
    parameter int ACC_WIDTH = 2*PIX_WIDTH + 1,
    parameter int NKX       = 3, // Kernel width
    parameter int NKY       = 3  // Kernel height
)(
    input  logic                                   clk,
    input  logic                                   rst,
    input  logic                                   valid_in,

    input  logic [NKY-1:0][NKX-1:0][PIX_WIDTH-1:0] pixels,
    input  logic [NKY-1:0][NKX-1:0][PIX_WIDTH-1:0] weights,

    output logic signed [ACC_WIDTH-1:0]            result,
    output logic                                   valid_out
);

    localparam int KERNEL_SIZE = NKX * NKY;
    localparam int MAC_WIDTH   = 2*PIX_WIDTH + 1;
    localparam int NUM_PAIRS   = (KERNEL_SIZE + 1) / 2;

    logic signed [MAC_WIDTH-1:0] mac_out  [0:KERNEL_SIZE-1];
    logic signed [ACC_WIDTH-1:0] products [0:KERNEL_SIZE-1];
    logic        [KERNEL_SIZE-1:0] mac_valid;

    // -------------------------------------------------------------------------
    // 1. Instantiate the MAC units (The Multipliers)
    // -------------------------------------------------------------------------
    genvar y, x, p;
    generate
        for (y = 0; y < NKY; y++) begin : MAC_ROW
            for (x = 0; x < NKX; x++) begin : MAC_COL
                localparam int K = y * NKX + x;

                mac_unit #(
                    .DATA_WIDTH (PIX_WIDTH)
                ) u_mac (
                    .clk            (clk),
                    .rst            (rst),
                    .valid_in       (valid_in),
                    .pixel          (pixels[y][x]),
                    .weight         (weights[y][x]),
                    .accumulator_in ('0),
                    .result_out     (mac_out[K]),
                    .valid_out      (mac_valid[K])
                );

                // Sign-extend to ACC_WIDTH
                assign products[K] = mac_out[K];
            end
        end
    endgenerate

    // -------------------------------------------------------------------------
    // 2. Pipelined Adder Tree (with lock-step valid propagation)
    // -------------------------------------------------------------------------
    logic signed [ACC_WIDTH-1:0] sum_stage1 [0:NUM_PAIRS-1];
    logic signed [ACC_WIDTH-1:0] sum_stage2;
    logic                        valid_stage1;

    // Stage 1: Pairwise partial sums (+ carry-over for odd kernel sizes)
    generate
        for (p = 0; p < NUM_PAIRS; p++) begin : STAGE1
            if (2*p + 1 < KERNEL_SIZE) begin : PAIR
                always_ff @(posedge clk) begin
                    if (rst) sum_stage1[p] <= '0;
                    else     sum_stage1[p] <= products[2*p] + products[2*p+1];
                end
            end else begin : CARRY
                always_ff @(posedge clk) begin
                    if (rst) sum_stage1[p] <= '0;
                    else     sum_stage1[p] <= products[2*p];
                end
            end
        end
    endgenerate

    // Stage 2: Final reduction of partial sums
    always_comb begin
        sum_stage2 = '0;
        for (int s = 0; s < NUM_PAIRS; s++)
            sum_stage2 += sum_stage1[s];
    end

    always_ff @(posedge clk) begin
        if (rst) begin
            valid_stage1 <= 1'b0;
            valid_out    <= 1'b0;
            result       <= '0;
        end else begin
            // All MACs run in lock-step; tap mac_valid[0] (unused outputs are trimmed)
            valid_stage1 <= mac_valid[0];
            valid_out    <= valid_stage1;
            result       <= sum_stage2;
        end
    end

endmodule
