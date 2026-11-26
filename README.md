<div align="center">

# Pipelined Image Convolution Accelerator

**Synthesizable SystemVerilog RTL for Real-Time 2D Image Convolution**

![SystemVerilog](https://img.shields.io/badge/HDL-SystemVerilog-1f6feb?style=flat-square)
![Vivado](https://img.shields.io/badge/EDA-Vivado%202022.1-6f42c1?style=flat-square)
![Target FPGA](https://img.shields.io/badge/Target-Zynq--7000%20(xc7z020)-2ea043?style=flat-square)
![Timing](https://img.shields.io/badge/100%20MHz%20Timing-Closed%20(%2B1.411%20ns%20WNS)-2ea043?style=flat-square)
![License](https://img.shields.io/badge/License-MIT-gray?style=flat-square)

[Overview](#overview) · [Architecture](#system-architecture) · [Pipeline](#pipeline--streaming-control) · [Implementation](#post-route-implementation-results) · [Verification](#verification--sobel-results) · [How to Run](#running-simulations)

</div>

---

## Overview

A modular, parameterized **SystemVerilog RTL accelerator** for streaming 2D image convolution, designed around on-chip Block-RAM line buffers, a 2D sliding-window shift-register array, and parallel pipelined processing elements.

Synthesized, placed, and routed in **Xilinx Vivado v2022.1** targeting the **Zynq-7000 (`xc7z020clg484-1`)** at **100 MHz**, and verified end-to-end in behavioral simulation on a `512×512` grayscale image against a Python golden model.

### At a Glance

| Metric | Result |
| :--- | :--- |
| **Steady-State Throughput** | **1 pixel / clock cycle** across **4 parallel `3×3` filters** |
| **Streaming Pipeline Depth** | **8 cycles** end-to-end (`3` front-end + `5` compute, for `3×3`) |
| **Post-Route Timing (100 MHz Target)** | **WNS: +1.411 ns** · **WHS: +0.132 ns** · **Fmax: ~116.4 MHz** |
| **Post-Route Resources (`xc7z020`)** | **82 LUTs** (0.15%) · **243 FFs** (0.23%) · **1 BRAM Tile** (`2× RAMB18E1`) · **60 DSP48E1s** |
| **Functional Verification** | **100.0000% bit-exact** (`0` differing pixels on `512×512` Lena Sobel) |

### Key Design Features

- **Single-Pass Sliding Window**: Chains `NKY - 1` dual-port Block RAMs (`RAMB18E1`) in read-before-write (`READ_FIRST`) circular mode so each input pixel is read from external memory only once.
- **Parallel Multi-Filter Compute**: Instantiates `POF = 4` parallel processing elements (`36` signed `16×16` MACs + `4` two-stage pipelined adder trees) mapped onto `60` dedicated `DSP48E1` slices.
- **Distributed `valid` Propagation**: Every pipelined submodule registers and forwards its own `valid` strobe in lock-step with the datapath — no hardcoded top-level latency counters.
- **Stall-Safe Streaming & Auto-Flush**: Handles arbitrary gaps in `pixel_valid_in` without corrupting window state and automatically flushes the final `NKY - 1` columns at end-of-frame before asserting `done`.
- **Parameterized SystemVerilog RTL**: Uses packed multi-dimensional array ports, `logic`, `always_ff`, and `always_comb` across configurable `DATA_WIDTH`, `IMAGE_WIDTH`, `IMAGE_HEIGHT`, `NKX × NKY`, and `POF`.

---

## System Architecture

```mermaid
flowchart LR
    subgraph IN["External Interfaces"]
        PIX["pixel_data_in (16b)\npixel_valid_in"]
        WGT["weight_in (16b)\nweight_addr / load_weights"]
    end

    subgraph FE["Front-End: Sliding Window (pipe_en gated)"]
        LB["line_buffer_unit\n(NKY-1) x RAMB18E1\nRead-Before-Write + Row Align"]
        CRA["conv_reg_array\nNKY x NKX Shift Registers"]
    end

    subgraph WB_GRP["Filter Storage"]
        WB["weight_buffer\nPOF x NKY x NKX Regs"]
    end

    subgraph COMP["Compute Engine (mac_array)"]
        PE0["PE 0 (Filter 0)\n9x mac_unit + Adder Tree"]
        PE1["PE 1 (Filter 1)\n9x mac_unit + Adder Tree"]
        PE2["PE 2 (Filter 2)\n9x mac_unit + Adder Tree"]
        PE3["PE 3 (Filter 3)\n9x mac_unit + Adder Tree"]
    end

    subgraph CTRL_GRP["Frame Control"]
        CTRL["Input Counter\nEnd-of-Frame Flush\nOutput Counter & Done"]
    end

    PIX --> LB
    LB -->|"data_col_out\n+ valid_out"| CRA
    WGT --> WB
    CRA -->|"window_data\n+ valid_out"| PE0 & PE1 & PE2 & PE3
    WB -->|"weights_out[f]"| PE0 & PE1 & PE2 & PE3
    PIX --> CTRL
    CTRL -->|"pipe_en"| LB & CRA
    PE0 -->|"valid_out"| OUTV["output_valid_out"]
    OUTV --> CTRL
    CTRL --> DONE["done"]
    PE0 & PE1 & PE2 & PE3 --> OUTD["results_data_flat\n(4 x 33-bit signed)"]
```

### Module Breakdown

| Module | Source | Function & Hardware Mapping |
| :--- | :--- | :--- |
| **`conv_layer_top`** | [`rtl/conv_layer_top.sv`](./rtl/conv_layer_top.sv) | Top-level integration, pixel ingestion & output counters, end-of-frame flush control, and `done` flag. |
| **`line_buffer_unit`** | [`rtl/line_buffer_unit.sv`](./rtl/line_buffer_unit.sv) | Chains `NKY - 1` circular line buffers with row-delay alignment registers and lock-step `valid_out` once `NKY` aligned rows are ready. |
| **`simple_dual_port_ram`** | [`rtl/simple_dual_port_ram.sv`](./rtl/simple_dual_port_ram.sv) | Synchronous 1W/1R memory with read-before-write (`READ_FIRST`) behavior and separate `we`/`re` enables; infers **RAMB18E1** in Vivado. |
| **`conv_reg_array`** | [`rtl/conv_reg_array.sv`](./rtl/conv_reg_array.sv) | `NKY × NKX` 2D shift-register array that shifts in one vertical column per `enable` pulse and asserts `valid_out` for one cycle per newly formed window. |
| **`weight_buffer`** | [`rtl/weight_buffer.sv`](./rtl/weight_buffer.sv) | Serial-write, parallel-read register bank storing `POF × NKY × NKX` signed coefficients (`36 × 16-bit` default) as a packed 3D array. |
| **`mac_array`** | [`rtl/mac_array.sv`](./rtl/mac_array.sv) | Parameterized 3D PE grid (`POF × PIY × PIX`) broadcasting pixel windows across filters and weights across spatial tiles, forwarding `valid_in` → `valid_out`. |
| **`processing_element`** | [`rtl/processing_element.sv`](./rtl/processing_element.sv) | Computes one `NKX × NKY` dot product per cycle using `NKX × NKY` parallel `mac_unit`s feeding a 2-stage pipelined signed adder tree (`33-bit` output). |
| **`mac_unit`** | [`rtl/mac_unit.sv`](./rtl/mac_unit.sv) | 3-stage pipelined signed MAC (`pixel * weight + accumulator_in`) with cycle-aligned accumulator and `valid_in` → `valid_out`; maps to a single **DSP48E1**. |

---

## Pipeline & Streaming Control

For the default `3×3` kernel (`NKY = 3`), each pixel traverses **8 registered pipeline stages** from `pixel_data_in` to `results_data_flat` (**`NKY + 5` cycles** in general):

| Stage | Subsystem | Module | Registered Operation | Hardware Mapping |
| :---: | :--- | :--- | :--- | :--- |
| **1** | Front-End | `line_buffer_unit` | `lb0` BRAM read + Row 0 delay stage 1 + `v_dly[0]` | `RAMB18E1` + FFs |
| **2** | Front-End | `line_buffer_unit` | `lb1` BRAM read + Row 0/1 alignment + `valid_out` | `RAMB18E1` + FFs |
| **3** | Front-End | `conv_reg_array` | Shift incoming column into `window_data` + pulse `valid_out` | Slice FFs |
| **4** | Compute | `mac_unit` (Stg 1) | Register `pixel` → `a_reg`, `weight` → `b_reg`, `acc` → `c_reg`, `v_stage1` | DSP48E1 `A/B/C` regs |
| **5** | Compute | `mac_unit` (Stg 2) | Signed multiply `a_reg * b_reg` → `mult_reg`; delay `c_reg_d`, `v_stage2` | DSP48E1 `M` reg |
| **6** | Compute | `mac_unit` (Stg 3) | Accumulate `mult_reg + c_reg_d` → `result_out`; `valid_out` | DSP48E1 `P` reg |
| **7** | Compute | `processing_element` | Adder Tree Level 1: pairwise sums (`4` pairs + `1` carry) + `valid_stage1` | 4× DSP48E1 adders |
| **8** | Compute | `processing_element` | Adder Tree Level 2: final 5-way sum → `result` + `valid_out` | 2× DSP48E1 cascade |

- **Frame Warmup**: Before the first complete `NKX × NKY` window exists, the front-end buffers:
  $$\text{WARMUP\_CYCLES} = (N_{ky} - 1) \times W + (N_{kx} - 1)$$
  For a `3×3` kernel on a `512×512` image, warmup is $2 \times 512 + 2 = 1026$ pixels, yielding $262{,}144 - 1{,}026 = 261{,}118$ outputs per frame.
- **Stalls & End-of-Frame Flush**: When `pixel_valid_in` drops, `pipe_en` holds the BRAM read enables, alignment registers, and shift registers intact while `conv_reg_array.valid_out` deasserts so no duplicate windows enter the compute engine. After pixel `W × H` arrives, `flush_counter` pulses `pipe_en` for `NKY - 1` cycles to drain the last columns through `line_buffer_unit`.

<details>
<summary><strong>Reference: Top-Level Parameters, Ports & Data Indexing Convention</strong></summary>

#### Parameters (`conv_layer_top`)

| Parameter | Default | Description |
| :--- | :---: | :--- |
| `DATA_WIDTH` | `16` | Signed pixel/weight bit-width (accumulator width = `2 * DATA_WIDTH + 1 = 33`) |
| `IMAGE_WIDTH` | `640` | Input image width in pixels (sets line-buffer RAM depth) |
| `IMAGE_HEIGHT` | `IMAGE_WIDTH` | Input image height in pixels (defaults to square image) |
| `POF` | `4` | Number of parallel output filters |
| `NKX`, `NKY` | `3`, `3` | Convolution kernel width and height |
| `PIX`, `PIY` | `1`, `1` | Spatial PE dimensions (`conv_layer_top` drives `1×1` window; `mac_array` supports arbitrary `PIX × PIY`) |

#### Ports (`conv_layer_top`)

| Port | Direction | Type / Width | Description |
| :--- | :---: | :--- | :--- |
| `clk`, `rst` | Input | `logic` | System clock and synchronous active-high reset |
| `start` | Input | `logic` | Reserved control input for future FSM/DMA wrapper integration |
| `done` | Output | `logic` | Asserts high once all `EXPECTED_OUTPUTS` results have been produced |
| `load_weights` | Input | `logic` | High to write coefficients into `weight_buffer` (gates pixel ingestion) |
| `weight_in` | Input | `logic [DATA_WIDTH-1:0]` | Signed filter coefficient |
| `weight_addr` | Input | `logic [$clog2(POF*NKX*NKY)-1:0]` | Linear weight address: `f*(NKX*NKY) + y*NKX + x` |
| `pixel_valid_in` | Input | `logic` | Streaming pixel valid strobe (may stall on any cycle) |
| `pixel_data_in` | Input | `logic [DATA_WIDTH-1:0]` | Raster-scan input pixel |
| `output_valid_out` | Output | `logic` | High when `results_data_flat` carries a valid convolution output |
| `results_data_flat` | Output | `logic [POF*PIX*PIY-1:0][2*DATA_WIDTH:0]` | Packed signed filter outputs (`results_data_flat[f]` for filter `f`) |

#### Array & Weight Ordering

- **`data_col_out[r]`**: `r = 0` is the newest/current image row; `r = NKY - 1` is the oldest row (`NKY - 1` rows earlier).
- **`window_data[y][x]`**: `y = 0` is the newest row; `x = 0` is the oldest (left-most) column.
- **`weight_addr`**: Linear address `f * (NKX * NKY) + y * NKX + x` maps directly to `weights_out[f][y][x]`, aligning element-for-element with `window_data[y][x]`.

</details>

---

## Post-Route Implementation Results

Synthesized, placed, and routed in **Xilinx Vivado v2022.1** targeting the **Zynq-7000 (`xc7z020clg484-1`)** at **100 MHz** using default top-level parameters (`DATA_WIDTH=16`, `IMAGE_WIDTH=640`, `IMAGE_HEIGHT=640`, `POF=4`, `NKX=3`, `NKY=3`, `PIX=1`, `PIY=1`).

### Resource Utilization

| Resource | Used | Available | Util % | Architectural Breakdown |
| :--- | :---: | :---: | :---: | :--- |
| **Slice LUTs** | **82** | 53,200 | 0.15% | Counters, circular pointer wrap, valid control logic |
| **Slice Registers (FDRE)** | **243** | 106,400 | 0.23% | Shift registers, row alignment & valid FFs (`0` latches) |
| **DSP48E1 Slices** | **60** | 220 | 27.27% | 4 PEs × (`9` MACs + `6` adder-tree DSPs) = `60` DSP48E1s |
| **Block RAM Tile** | **1** *(2× RAMB18E1)* | 140 | 0.71% | 2 line buffers (`lb0`, `lb1`), 1× `RAMB18E1` each packed into 1 tile |
| **BUFGCTRL** | **1** | 32 | 3.13% | Global clock buffer |

*Source: [`docs/utilization_report.txt`](./docs/utilization_report.txt)*

### Static Timing Analysis (100 MHz Constraint)

| Metric | Value | Endpoints | Status |
| :--- | :---: | :---: | :---: |
| **Worst Negative Slack (WNS)** | **+1.411 ns** | 0 / 3,918 failing | Met |
| **Total Negative Slack (TNS)** | **0.000 ns** | 0 / 3,918 failing | Met |
| **Worst Hold Slack (WHS)** | **+0.132 ns** | 0 / 3,918 failing | Met |
| **Total Hold Slack (THS)** | **0.000 ns** | 0 / 3,918 failing | Met |
| **Worst Pulse Width Slack (WPWS)** | **+4.500 ns** | 0 / 302 failing | Met |
| **Estimated Fmax** | **~116.4 MHz** | — | — |

- **Critical Path**: `STAGE1[3].PAIR.sum_stage1_reg[3]/CLK → result_reg` inside `processing_element` (Stage-2 DSP48E1 cascade; `1` logic level, `6.445 ns` data path delay).

*Source: [`docs/timing_report.txt`](./docs/timing_report.txt)*

---

## Verification & Sobel Results

### Sobel Edge Detection (`512×512` Lena — Behavioral Simulation)

Filter 0 computes Sobel $G_x$ (vertical edges) and Filter 1 computes Sobel $G_y$ (horizontal edges) concurrently in a single pass. All three Vivado-simulated BMP outputs match [`sim/scripts/sobel_reference.py`](./sim/scripts/sobel_reference.py) with **100.0000% accuracy (0 differing pixels out of 262,144)**.

| Input (`lena_gray.bmp`) | Vertical Edges (`|Gx|`) | Horizontal Edges (`|Gy|`) | Combined (`|Gx| + |Gy|`) |
| :---: | :---: | :---: | :---: |
| ![Input](./sim/input/lena_gray.bmp) | ![Vertical](./sim/output/output_vertical.bmp) | ![Horizontal](./sim/output/output_horizontal.bmp) | ![Combined](./sim/output/output_combined.bmp) |

### Testbench Suite

| Testbench | DUT | Coverage |
| :--- | :--- | :--- |
| [`tb/tb_mac_unit.sv`](./tb/tb_mac_unit.sv) | `mac_unit` | Directed corner cases + 2,000 random `(pixel, weight, acc)` vectors with random `valid_in` bubbles checked via an SV reference queue (verifies exact 3-cycle latency). |
| [`tb/tb_line_buffer.sv`](./tb/tb_line_buffer.sv) | `line_buffer_unit` | Multi-row circular wrap-around and `valid_out` assertion with random `valid_in` stalls against a reference pixel history. |
| [`tb/tb_conv_layer_top.sv`](./tb/tb_conv_layer_top.sv) | `conv_layer_top` | Self-checking system suite against an internal golden convolution model: (1) all-ones kernel, (2) 4 concurrent filters (Sobel $G_x$, Sobel $G_y$, Laplacian, Identity), and (3) random signed kernels with random streaming stalls. |
| [`tb/tb_image_processing.sv`](./tb/tb_image_processing.sv) | `conv_layer_top` | Full-frame `512×512` 8-bit grayscale BMP Sobel edge detection via SystemVerilog File I/O, generating centered output BMPs. |
| [`sim/scripts/sobel_reference.py`](./sim/scripts/sobel_reference.py) | Reference | Standalone Python golden model performing pixel-by-pixel verification of the simulated BMP outputs. |

---

## Running Simulations

### Vivado GUI (Behavioral Simulation)
1. Add `rtl/*.sv` as **Design Sources** and `tb/*.sv` as **Simulation Sources**.
2. Right-click any testbench (`tb_mac_unit`, `tb_line_buffer`, `tb_conv_layer_top`, or `tb_image_processing`) → **Set as Top**.
3. For `tb_image_processing`, copy [`sim/input/lena_gray.bmp`](./sim/input/lena_gray.bmp) into `<project>.sim/sim_1/behav/xsim/` (or update `INPUT_BMP` at the top of `tb/tb_image_processing.sv` to an absolute path using forward slashes).
4. Click **Run Behavioral Simulation**, then run `run all` in the Tcl Console.

<details>
<summary><strong>Vivado <code>xsim</code> Command-Line Flow</strong></summary>

```bash
xvlog --sv rtl/*.sv tb/*.sv

# Unit & self-checking system tests
xelab tb_mac_unit       -s sim_mac && xsim sim_mac -runall
xelab tb_line_buffer    -s sim_lb  && xsim sim_lb  -runall
xelab tb_conv_layer_top -s sim_top && xsim sim_top -runall

# Full 512x512 BMP Sobel simulation + optional Python bit-exact check
cp sim/input/lena_gray.bmp .
xelab tb_image_processing -s sim_img && xsim sim_img -runall
python sim/scripts/sobel_reference.py --input sim/input/lena_gray.bmp --outdir .
```

</details>

---

## Repository Structure

```text
Pipelined-Image-Convolution-Accelerator/
├── rtl/                         # Synthesizable SystemVerilog RTL modules
│   ├── conv_layer_top.sv        # Top-level accelerator & frame control
│   ├── line_buffer_unit.sv      # Multi-row BRAM line buffer & alignment
│   ├── simple_dual_port_ram.sv  # Synchronous READ_FIRST dual-port RAM
│   ├── conv_reg_array.sv        # 2D sliding-window shift register array
│   ├── weight_buffer.sv         # Serial-load / parallel-read filter storage
│   ├── mac_array.sv             # 3D PE distributor (POF x PIY x PIX)
│   ├── processing_element.sv    # Parallel MACs + 2-stage pipelined adder tree
│   └── mac_unit.sv              # 3-stage pipelined signed MAC
├── tb/                          # SystemVerilog verification testbenches
│   ├── tb_mac_unit.sv           # Pipelined MAC unit testbench
│   ├── tb_line_buffer.sv        # Line buffer stall & wrap-around testbench
│   ├── tb_conv_layer_top.sv     # Self-checking multi-filter system testbench
│   └── tb_image_processing.sv   # 512x512 BMP Sobel edge detection testbench
├── sim/
│   ├── input/                   # Input test image (lena_gray.bmp)
│   ├── output/                  # Verified Sobel edge detection BMP outputs
│   └── scripts/                 # Python golden reference & pixel comparator
├── docs/                        # Post-route Vivado utilization & timing reports
├── LICENSE                      # MIT License
└── README.md
```

---

## Planned Next Steps

- **AXI4-Stream & AXI4-Lite Wrapper**: Package `conv_layer_top` as a Vivado IP core (with a thin Verilog wrapper for IP Integrator) supporting `TVALID`/`TREADY`/`TLAST` streaming and register-mapped kernel loading.
- **Zynq PS-PL DMA Deployment**: Integrate with Xilinx AXI DMA and a bare-metal C/C++ driver on the ZedBoard ARM Cortex-A9 for real-time on-board image processing.

---

## License & Author

Licensed under the **MIT License** ([`LICENSE`](./LICENSE)).

**Divyansh Tripathi** — *Electrical Engineering Undergraduate · Digital VLSI & RTL Design*
