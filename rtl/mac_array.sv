`timescale 1ns / 1ps

// =============================================================================
// mac_array : 3D parameterized PE distributor (POF x PIY x PIX)
//
// Broadcasts each spatial pixel window across all POF output filters and
// broadcasts each filter's weights across all spatial tiles.
// =============================================================================
module mac_array #(
    parameter int PIX_WIDTH = 16,
    parameter int ACC_WIDTH = 2*PIX_WIDTH + 1,

    // --- 1. KERNEL PARAMETERS (Passed to PE) ---
    parameter int NKX = 3,      // Kernel width
    parameter int NKY = 3,      // Kernel height

    // --- 2. PARALLELISM PARAMETERS (The Distributor Dimensions) ---
    parameter int POF = 4,      // Parallel output filters
    parameter int PIX = 1,      // Parallel output pixels X
    parameter int PIY = 1       // Parallel output pixels Y
)(
    input  logic clk,
    input  logic rst,
    input  logic valid_in,

    // Distinct pixel windows for every spatial tile (PIX * PIY)
    input  logic [PIX*PIY-1:0][NKY-1:0][NKX-1:0][PIX_WIDTH-1:0] pixel_data,

    // Distinct filter kernels for every output filter (POF)
    input  logic [POF-1:0][NKY-1:0][NKX-1:0][PIX_WIDTH-1:0]     weight_data,

    // One signed result per PE (Tile-major: Filter 0 tiles, then Filter 1, ...)
    output logic [POF*PIX*PIY-1:0][ACC_WIDTH-1:0]               results,
    output logic                                                valid_out
);

    localparam int TOTAL_PES = POF * PIX * PIY;
    logic [TOTAL_PES-1:0] pe_valid;

    genvar f, y, x;
    generate
        for (f = 0; f < POF; f++) begin : FILTER_LOOP
            for (y = 0; y < PIY; y++) begin : ROW_LOOP
                for (x = 0; x < PIX; x++) begin : COL_LOOP
                    localparam int SPATIAL_IDX = (y * PIX) + x;
                    localparam int RES_IDX     = (f * (PIX * PIY)) + SPATIAL_IDX;

                    logic signed [ACC_WIDTH-1:0] pe_result;

                    processing_element #(
                        .PIX_WIDTH (PIX_WIDTH),
                        .ACC_WIDTH (ACC_WIDTH),
                        .NKX       (NKX),
                        .NKY       (NKY)
                    ) u_pe (
                        .clk       (clk),
                        .rst       (rst),
                        .valid_in  (valid_in),
                        .pixels    (pixel_data[SPATIAL_IDX]),
                        .weights   (weight_data[f]),
                        .result    (pe_result),
                        .valid_out (pe_valid[RES_IDX])
                    );

                    assign results[RES_IDX] = pe_result;
                end
            end
        end
    endgenerate

    // All PEs share identical pipeline depth; tap PE 0 (unused outputs are trimmed)
    assign valid_out = pe_valid[0];

endmodule
