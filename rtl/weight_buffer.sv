`timescale 1ns / 1ps

// =============================================================================
// weight_buffer : Serial-write, parallel-read filter coefficient storage
//
// Stores POF kernels of size NKY x NKX and exposes them as a packed 3D array
// weights_out[filter][row][col]. Linear address mapping:
//   w_addr = filter * (NKX * NKY) + row * NKX + col
// =============================================================================
module weight_buffer #(
    parameter int DATA_WIDTH = 16,
    parameter int POF        = 4, // Number of parallel output filters
    parameter int NKX        = 3, // Kernel width
    parameter int NKY        = 3  // Kernel height
)(
    input  logic                                             clk,
    input  logic                                             rst,

    // Serial write interface
    input  logic                                             we,
    input  logic [$clog2(POF * NKX * NKY)-1:0]               w_addr,
    input  logic [DATA_WIDTH-1:0]                            w_data_in,

    // Parallel read interface -> mac_array
    output logic [POF-1:0][NKY-1:0][NKX-1:0][DATA_WIDTH-1:0] weights_out
);

    localparam int TOTAL_WEIGHTS = POF * NKX * NKY;

    logic [TOTAL_WEIGHTS-1:0][DATA_WIDTH-1:0] weight_mem;

    always_ff @(posedge clk) begin
        if (rst)
            weight_mem <= '0;
        else if (we && (w_addr < TOTAL_WEIGHTS))
            weight_mem[w_addr] <= w_data_in;
    end

    // Packed layout matches [f][y][x] <-> f*(NKY*NKX) + y*NKX + x directly
    assign weights_out = weight_mem;

endmodule
