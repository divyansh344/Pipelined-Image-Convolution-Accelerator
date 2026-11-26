`timescale 1ns / 1ps

// =============================================================================
// conv_reg_array : 2D sliding-window shift register array (NKY x NKX)
//
// Shifts in one vertical column whenever 'enable' is high. Tracks how many
// valid columns (col_valid_in) have been captured and pulses 'valid_out' for
// one clock cycle whenever a newly formed, complete NKX x NKY window is ready.
// =============================================================================
module conv_reg_array #(
    parameter int PIX_WIDTH = 16, // Width of one pixel
    parameter int NKX       = 3,  // Window width
    parameter int NKY       = 3,  // Window height
    parameter int STRIDE    = 1   // Sliding stride
)(
    input  logic                                   clk,
    input  logic                                   rst,
    input  logic                                   enable,       // Shift window when high (holds on stall)
    input  logic                                   col_valid_in, // High when new_pixel_col has NKY valid rows

    // Incoming vertical column from line_buffer_unit
    input  logic [NKY-1:0][PIX_WIDTH-1:0]          new_pixel_col,

    // 2D sliding window [row][col] -> mac_array (row 0 = newest, col 0 = oldest)
    output logic [NKY-1:0][NKX-1:0][PIX_WIDTH-1:0] window_data,
    output logic                                   valid_out
);

    // Track whether the previous (NKX-1) columns already in the shift array are valid
    logic prev_cols_valid;

    generate
        if (NKX == 1) begin : SINGLE_COL
            assign prev_cols_valid = 1'b1;
        end else begin : MULTI_COL
            logic [NKX-2:0] col_valid_sr;

            always_ff @(posedge clk) begin
                if (rst)
                    col_valid_sr <= '0;
                else if (enable)
                    col_valid_sr <= (col_valid_sr << 1) | col_valid_in;
            end

            assign prev_cols_valid = &col_valid_sr;
        end
    endgenerate

    // Shift Logic & Output Valid Pulse
    always_ff @(posedge clk) begin
        if (rst) begin
            window_data <= '0;
            valid_out   <= 1'b0;
        end else begin
            if (enable) begin
                for (int r = 0; r < NKY; r++) begin
                    // Shift existing columns left: Col 1 -> Col 0, Col 2 -> Col 1, ...
                    for (int c = 0; c < NKX - 1; c++)
                        window_data[r][c] <= window_data[r][c+1];

                    // Load incoming column into the right-most column
                    window_data[r][NKX-1] <= new_pixel_col[r];
                end
            end

            // Pulse valid_out for one cycle whenever a complete new window is latched
            valid_out <= enable && col_valid_in && prev_cols_valid;
        end
    end

endmodule
