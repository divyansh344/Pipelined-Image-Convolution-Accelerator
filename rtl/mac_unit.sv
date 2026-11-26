`timescale 1ns / 1ps

// =============================================================================
// mac_unit : 3-stage pipelined signed Multiply-Accumulate
//
//   result_out = pixel * weight + accumulator_in        (latency = 3 cycles)
//
//   Stage 1 : register inputs              (maps to DSP48 A/B/C registers)
//   Stage 2 : multiply                     (maps to DSP48 M register)
//   Stage 3 : add accumulator              (maps to DSP48 P register)
//
// Both the accumulator operand and the valid strobe are pipelined alongside
// the datapath so that valid_out aligns automatically with result_out.
// =============================================================================
module mac_unit #(
    parameter int DATA_WIDTH = 16
)(
    input  logic                           clk,
    input  logic                           rst,
    input  logic                           valid_in,

    input  logic signed [DATA_WIDTH-1:0]   pixel,
    input  logic signed [DATA_WIDTH-1:0]   weight,
    input  logic signed [2*DATA_WIDTH:0]   accumulator_in,

    output logic signed [2*DATA_WIDTH:0]   result_out,
    output logic                           valid_out
);

    // Stage 1 : input registers
    logic signed [DATA_WIDTH-1:0] a_reg, b_reg;
    logic signed [2*DATA_WIDTH:0] c_reg;
    logic                         v_stage1;

    // Stage 2 : product register + aligned accumulator
    logic signed [2*DATA_WIDTH:0] mult_reg;
    logic signed [2*DATA_WIDTH:0] c_reg_d;
    logic                         v_stage2;

    always_ff @(posedge clk) begin
        if (rst) begin
            a_reg      <= '0;
            b_reg      <= '0;
            c_reg      <= '0;
            c_reg_d    <= '0;
            mult_reg   <= '0;
            result_out <= '0;
            v_stage1   <= 1'b0;
            v_stage2   <= 1'b0;
            valid_out  <= 1'b0;
        end else begin
            // Stage 1: Register inputs
            a_reg    <= pixel;
            b_reg    <= weight;
            c_reg    <= accumulator_in;
            v_stage1 <= valid_in;

            // Stage 2: Multiply (accumulator & valid delayed in lock-step)
            mult_reg <= a_reg * b_reg;
            c_reg_d  <= c_reg;
            v_stage2 <= v_stage1;

            // Stage 3: Accumulate (product, accumulator, and valid from SAME sample)
            result_out <= mult_reg + c_reg_d;
            valid_out  <= v_stage2;
        end
    end

endmodule
