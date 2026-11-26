`timescale 1ns / 1ps

// =============================================================================
// line_buffer_unit : streaming line buffer that turns a raster pixel stream
//                    into vertical columns of NKY pixels
//
// (NKY-1) Block-RAM FIFOs of depth IMAGE_WIDTH are chained. Each RAM is used
// in read-before-write mode at a single circular pointer, so it behaves as a
// delay line of exactly IMAGE_WIDTH valid pixels (+1 register).
//
// OUTPUT (data_col_out[r]), one pixel per row:
//   r = 0       -> newest / current image row
//   r = NKY-1   -> oldest row (NKY-1 rows ago)
//
// valid_out tracks row fill and the internal alignment registers in lock-step
// with the pixel data, asserting once data_col_out carries NKY valid rows.
// =============================================================================
module line_buffer_unit #(
    parameter int PIX_WIDTH   = 16,
    parameter int IMAGE_WIDTH = 640,
    parameter int NKY         = 3    // Number of rows in the output column (kernel height)
)(
    input  logic                             clk,
    input  logic                             rst,

    input  logic                             valid_in,  // Advance line buffer (new pixel / flush)
    input  logic [PIX_WIDTH-1:0]             pixel_in,  // Input pixel stream

    output logic [NKY-1:0][PIX_WIDTH-1:0]    data_col_out,
    output logic                             valid_out  // High once data_col_out has NKY valid rows
);

    localparam int ROW_WARMUP = (NKY - 1) * IMAGE_WIDTH;
    localparam int ALIGN_DLY  = NKY - 1;

    // Single circular pointer for read-before-write BRAM operation
    logic [$clog2(IMAGE_WIDTH)-1:0]  ptr;
    logic [$clog2(ROW_WARMUP+1)-1:0] fill_cnt;
    logic                            rows_filled;

    assign rows_filled = (fill_cnt >= ROW_WARMUP);

    always_ff @(posedge clk) begin
        if (rst) begin
            ptr      <= '0;
            fill_cnt <= '0;
        end else if (valid_in) begin
            if (ptr == IMAGE_WIDTH - 1)
                ptr <= '0;
            else
                ptr <= ptr + 1'b1;

            if (!rows_filled)
                fill_cnt <= fill_cnt + 1'b1;
        end
    end

    // tap[0] = live pixel input; tap[k] = output of line buffer k-1 (k rows ago)
    logic [NKY-1:0][PIX_WIDTH-1:0] tap;
    assign tap[0] = pixel_in;

    genvar k, r;
    generate
        // ---------------------------------------------------------------------
        // Chain of (NKY-1) line buffers: LB(k-1) feeds LB(k)
        // ---------------------------------------------------------------------
        for (k = 1; k < NKY; k++) begin : LB
            simple_dual_port_ram #(
                .WIDTH (PIX_WIDTH),
                .DEPTH (IMAGE_WIDTH)
            ) u_ram (
                .clk      (clk),
                .we       (valid_in),
                .re       (valid_in),   // hold output while the stream is stalled
                .addr_r   (ptr),
                .addr_w   (ptr),
                .data_in  (tap[k-1]),
                .data_out (tap[k])
            );
        end

        // ---------------------------------------------------------------------
        // ALIGNMENT
        // Each RAM in the chain adds one register stage, so row r is delayed by
        // (NKY-1-r) extra valid cycles to align with the oldest row.
        // ---------------------------------------------------------------------
        for (r = 0; r < NKY; r++) begin : ALIGN
            localparam int DLY = NKY - 1 - r;

            if (DLY == 0) begin : NO_DELAY
                assign data_col_out[r] = tap[r];
            end else begin : DELAY
                logic [DLY-1:0][PIX_WIDTH-1:0] dly;

                always_ff @(posedge clk) begin
                    if (rst) begin
                        dly <= '0;
                    end else if (valid_in) begin
                        dly[0] <= tap[r];
                        for (int j = 1; j < DLY; j++)
                            dly[j] <= dly[j-1];
                    end
                end

                assign data_col_out[r] = dly[DLY-1];
            end
        end

        // ---------------------------------------------------------------------
        // VALID PROPAGATION (aligned with Row 0 delay chain)
        // ---------------------------------------------------------------------
        if (ALIGN_DLY == 0) begin : NO_VALID_DLY
            assign valid_out = rows_filled;
        end else begin : VALID_DLY
            logic [ALIGN_DLY-1:0] v_dly;

            always_ff @(posedge clk) begin
                if (rst)
                    v_dly <= '0;
                else if (valid_in)
                    v_dly <= (v_dly << 1) | rows_filled;
            end

            assign valid_out = v_dly[ALIGN_DLY-1];
        end
    endgenerate

endmodule
