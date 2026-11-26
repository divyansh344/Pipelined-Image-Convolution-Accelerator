`timescale 1ns / 1ps

// =============================================================================
// simple_dual_port_ram : 1 write port + 1 read port, synchronous read
//
// Read-before-write: when addr_r == addr_w on an enabled edge, data_out
// returns the OLD contents (inferred as a Block RAM in READ_FIRST mode).
// The read port has an enable (re) so that the output register holds its
// value while the pixel stream is stalled.
// =============================================================================
module simple_dual_port_ram #(
    parameter int WIDTH = 16,
    parameter int DEPTH = 640 // e.g. Image width
)(
    input  logic                     clk,
    input  logic                     we,      // write enable
    input  logic                     re,      // read enable

    input  logic [$clog2(DEPTH)-1:0] addr_r,
    input  logic [$clog2(DEPTH)-1:0] addr_w,

    input  logic [WIDTH-1:0]         data_in,
    output logic [WIDTH-1:0]         data_out
);

    logic [WIDTH-1:0] ram [0:DEPTH-1];

    always_ff @(posedge clk) begin
        if (we)
            ram[addr_w] <= data_in;

        if (re)
            data_out <= ram[addr_r];
    end

endmodule
