# Pipelined Image Convolution Accelerator

A modular, synthesizable **SystemVerilog RTL accelerator** for real-time 2D image convolution, featuring streaming Block-RAM line buffers, a sliding-window register array, and a 5-stage pipelined parallel MAC/adder-tree compute engine. Synthesized and implemented on a **Xilinx Zynq-7000 (`xc7z020clg484-1`, ZedBoard)** achieving **100 MHz timing closure (WNS: +1.411 ns)** at a sustained throughput of **1 pixel/clock cycle** across **4 simultaneous output filters**.

---

## Key Highlights

- **Streaming Sliding-Window Architecture**: Eliminates redundant external memory reads by buffering `NKY - 1` image rows on-chip in dual-port Block RAMs (`RAMB18E1`) using read-before-write circular addressing.
- **5-Stage Pipelined Compute Engine**: Separates input registration, signed multiplication, accumulation, and a 2-stage adder tree into balanced pipeline stages mapped onto dedicated **DSP48E1** slices.
- **Multi-Filter Parallelism**: Computes `POF = 4` independent `3×3` convolution filters concurrently (`36` parallel MACs + `4` pipelined adder trees = `60` DSP48E1 slices) at **1 pixel/cycle** steady-state throughput.
- **Stall-Safe Streaming Control**: Supports arbitrary gaps in `pixel_valid_in` without corrupting window state, and automatically flushes the final columns at the end of a frame.
- **Parameterized RTL**: Configurable pixel width (`DATA_WIDTH`), image dimensions (`IMAGE_WIDTH`, `IMAGE_HEIGHT`), kernel size (`NKX × NKY`), output filter parallelism (`POF`), and spatial tiling (`PIX`, `PIY`).
- **End-to-End Verification**: Self-checking unit, system, and full-frame BMP image testbenches (`512×512` Lena Sobel edge detection) verified bit-for-bit against a Python golden model.

---

## System Architecture

```mermaid
flowchart LR
    subgraph Input["Streaming & Configuration Interfaces"]
        PIX["pixel_data_in (16b)\npixel_valid_in"]
        WGT["weight_in (16b)\nweight_addr / load_weights"]
    end

    subgraph FrontEnd["Front-End: Sliding Window (pipe_en gated)"]
        LB["line_buffer_unit\n(NKY-1) x RAMB18E1\nRead-Before-Write + Row Align"]
        CRA["conv_reg_array\nNKY x NKX Shift Registers"]
    end

    subgraph Weights["Filter Storage"]
        WB["weight_buffer\nPOF x NKX x NKY Regs"]
    end

    subgraph Compute["5-Stage Pipelined Compute Engine (mac_array)"]
        PE0["PE 0 (Filter 0)\n9x mac_unit (3 stg) +\nAdder Tree (2 stg)"]
        PE1["PE 1 (Filter 1)\n9x mac_unit (3 stg) +\nAdder Tree (2 stg)"]
        PE2["PE 2 (Filter 2)\n9x mac_unit (3 stg) +\nAdder Tree (2 stg)"]
        PE3["PE 3 (Filter 3)\n9x mac_unit (3 stg) +\nAdder Tree (2 stg)"]
    end

    subgraph Control["Frame Control"]
        CTRL["Input Pixel Counter\nEnd-of-Frame Flush\nOutput Counter & Done"]
    end

    PIX --> LB
    LB -->|"NKY-pixel column\n+ valid_out"| CRA
    WGT --> WB
    CRA -->|"Broadcast Window\n+ valid_out"| PE0 & PE1 & PE2 & PE3
    WB -->|"Filter Weights"| PE0 & PE1 & PE2 & PE3
    PIX --> CTRL
    CTRL -->|"pipe_en"| LB & CRA
    PE0 -->|"valid_out"| OUTV["output_valid_out"]
    OUTV --> CTRL
    CTRL --> DONE["done"]
    PE0 & PE1 & PE2 & PE3 --> OUTD["results_data_flat\n(4 x 33-bit signed)"]
```

### Module Hierarchy

| Module | File | Role & Hardware Mapping |
| :--- | :--- | :--- |
| **`conv_layer_top`** | [`rtl/conv_layer_top.sv`](./rtl/conv_layer_top.sv) | Top-level integration, pixel ingestion & output counters, end-of-frame flush control, and `done` generation. |
| **`line_buffer_unit`** | [`rtl/line_buffer_unit.sv`](./rtl/line_buffer_unit.sv) | Chains `NKY - 1` circular line buffers (`simple_dual_port_ram`) with row-delay alignment registers and lock-step `valid_out` once `NKY` aligned rows are ready. |
| **`simple_dual_port_ram`** | [`rtl/simple_dual_port_ram.sv`](./rtl/simple_dual_port_ram.sv) | Parameterized synchronous 1W/1R memory with read-before-write (`READ_FIRST`) semantics and separate write/read enables; infers **RAMB18E1** Block RAMs in Vivado. |
| **`conv_reg_array`** | [`rtl/conv_reg_array.sv`](./rtl/conv_reg_array.sv) | `NKY × NKX` 2D shift register array that accepts one vertical column per valid cycle, tracks column fill, and pulses `valid_out` for one cycle per newly formed `NKX × NKY` window. |
| **`weight_buffer`** | [`rtl/weight_buffer.sv`](./rtl/weight_buffer.sv) | Serial-write, parallel-read register bank storing `POF × NKX × NKY` signed filter coefficients (`36 × 16-bit` for default 4 filters × 3×3) and broadcasting them as a packed 3D array to `mac_array`. |
| **`mac_array`** | [`rtl/mac_array.sv`](./rtl/mac_array.sv) | 3D parameterized PE distributor (`POF × PIY × PIX`): broadcasts pixel windows across filters, broadcasts weights across spatial tiles, and forwards `valid_in` → `valid_out`. |
| **`processing_element`** | [`rtl/processing_element.sv`](./rtl/processing_element.sv) | Computes one complete `NKX × NKY` dot product per cycle using `NKX × NKY` parallel `mac_unit`s followed by a 2-stage pipelined signed adder tree (`33-bit` output) with lock-step `valid_in` → `valid_out`. |
| **`mac_unit`** | [`rtl/mac_unit.sv`](./rtl/mac_unit.sv) | 3-stage pipelined signed Multiply-Accumulate (`pixel * weight + accumulator_in`) with cycle-aligned accumulator and `valid_in` → `valid_out` registers; maps cleanly to a single **DSP48E1** slice (`A/B/C → M → P`). |

---

## Pipeline Architecture & Timing Model

### 5-Stage Compute Pipeline (Inside Each `processing_element`)

| Pipeline Stage | Module | Operation | FPGA Primitive Mapping |
| :---: | :--- | :--- | :--- |
| **Stage 1** | `mac_unit` | Register `pixel` → `a_reg`, `weight` → `b_reg`, `accumulator_in` → `c_reg`, `valid_in` → `v_stage1` | DSP48E1 `A`, `B`, `C` input registers |
| **Stage 2** | `mac_unit` | Signed multiply `a_reg * b_reg` → `mult_reg`; align `c_reg` → `c_reg_d`, `v_stage1` → `v_stage2` | DSP48E1 `M` register + delay register |
| **Stage 3** | `mac_unit` | Signed accumulate `mult_reg + c_reg_d` → `result_out`; `v_stage2` → `valid_out` | DSP48E1 `P` output register |
| **Stage 4** | `processing_element` | Adder Tree Level 1: pairwise sums (`p0+p1`, `p2+p3`, `p4+p5`, `p6+p7`, carry `p8`); `mac_valid[0]` → `valid_stage1` | 4× DSP48E1 adders + register |
| **Stage 5** | `processing_element` | Adder Tree Level 2: sum all Level-1 partial sums into 33-bit signed `result`; `valid_stage1` → `valid_out` | 2× DSP48E1 cascade adders |

### End-to-End Streaming Latency & Valid Propagation

1. **Line Buffer Warmup**: Before the first complete `NKX × NKY` window exists, the accelerator must receive:
   $$\text{WARMUP\_CYCLES} = (N_{ky} - 1) \times W + (N_{kx} - 1)$$
   For a `3×3` kernel on a `512×512` image, this is $2 \times 512 + 2 = 1026$ pixels, producing $262{,}144 - 1{,}026 = 261{,}118$ valid outputs per frame.
2. **Distributed `valid_in` → `valid_out` Propagation (8 Clock Cycles Total)**:
   Instead of hardcoding pipeline delays in the top-level module, every pipelined stage registers and forwards its own valid strobe alongside its datapath (`line_buffer_unit` → `conv_reg_array` → `mac_array` → `processing_element` → `mac_unit`):
   - **2 cycles** (`NKY - 1`): Line-buffer read & row-alignment registers (`line_buffer_unit.valid_out`).
   - **1 cycle**: Sliding-window column shift capture (`conv_reg_array.valid_out`).
   - **5 cycles** (`3 + 2`): 3-stage `mac_unit` + 2-stage adder tree (`mac_array.valid_out` → `output_valid_out`).
3. **Stall & End-of-Frame Handling**:
   - The front-end (`line_buffer_unit` and `conv_reg_array`) advances only when `pipe_en` is asserted, holding state cleanly whenever `pixel_valid_in` deasserts and pulsing `conv_reg_array.valid_out` strictly once per newly formed window.
   - Once all `IMAGE_WIDTH × IMAGE_HEIGHT` pixels have been accepted, the internal flush counter pulses `pipe_en` for `NKY - 1` additional cycles so the final columns drain through the line buffer into the compute pipeline before `done` asserts.

---

## Interface & Data Layout

### Top-Level Parameters (`conv_layer_top`)

| Parameter | Default | Description |
| :--- | :---: | :--- |
| `DATA_WIDTH` | `16` | Signed pixel / weight bit-width (accumulator width = `2 * DATA_WIDTH + 1 = 33` bits) |
| `IMAGE_WIDTH` | `640` | Input image width in pixels (sets line-buffer RAM depth) |
| `IMAGE_HEIGHT` | `IMAGE_WIDTH` | Input image height in pixels (defaults to square image) |
| `POF` | `4` | Number of parallel output filters |
| `NKX`, `NKY` | `3`, `3` | Convolution kernel width and height |
| `PIX`, `PIY` | `1`, `1` | Spatial output parallelism in X and Y |

### Top-Level Ports (`conv_layer_top`)

| Port | Direction | Width | Description |
| :--- | :---: | :---: | :--- |
| `clk`, `rst` | Input | 1 | System clock and synchronous active-high reset |
| `start` | Input | 1 | Control start input (reserved for external FSM/DMA integration) |
| `done` | Output | 1 | Asserts high once all `EXPECTED_OUTPUTS` results have been produced |
| `load_weights` | Input | 1 | High to write filter coefficients into `weight_buffer` (gates pixel ingestion) |
| `weight_in` | Input | `DATA_WIDTH` | Signed weight value to write |
| `weight_addr` | Input | `$clog2(POF*NKX*NKY)` | Flat weight address: `f*(NKX*NKY) + y*NKX + x` |
| `pixel_valid_in` | Input | 1 | Streaming pixel valid strobe (may stall on any cycle) |
| `pixel_data_in` | Input | `DATA_WIDTH` | Input pixel sample (raster-scan order) |
| `output_valid_out` | Output | 1 | High when `results_data_flat` carries a valid convolution output |
| `results_data_flat` | Output | `POF*PIX*PIY*(2*DATA_WIDTH+1)` | Packed signed filter outputs (`filter f` at `[f*33 +: 33]`) |

### Window & Weight Ordering Convention

- **Line Buffer Column (`data_col_out[r]`)**: `data_col_out[0]` is the **newest/current** image row; `data_col_out[NKY-1]` is the **oldest** row (`NKY-1` rows earlier).
- **Sliding Window (`window_data[y][x]`)**: Packed 2D array where `y = 0` is the newest row and `x = 0` is the oldest (left-most) column.
- **Weight Addressing (`weight_addr`)**: Linear address `f * (NKX * NKY) + y * NKX + x` maps directly onto `weights_out[f][y][x]`, matching `window_data[y][x]`.
- **Output Results (`results_data_flat[f]`)**: Packed array of `POF × PIX × PIY` 33-bit signed results (`results_data_flat[f]` for filter `f`).

---

## Post-Route Implementation Results (Zynq-7000)

The design (`conv_layer_top` with default parameters `DATA_WIDTH=16`, `IMAGE_WIDTH=640`, `POF=4`, `NKX=3`, `NKY=3`) was synthesized, placed, and routed in **Xilinx Vivado v2022.1** targeting the **ZedBoard (`xc7z020clg484-1`)** at a **100 MHz** clock constraint.

### Resource Utilization

| Resource | Used | Available | Utilization | Architectural Breakdown |
| :--- | :---: | :---: | :---: | :--- |
| **Slice LUTs** | 82 | 53,200 | 0.15% | Control counters, address wrap logic, valid handshaking |
| **Slice Registers (FDRE)** | 243 | 106,400 | 0.23% | Shift registers (`conv_reg_array`), alignment & control FFs (0 latches) |
| **DSP48E1 Slices** | 60 | 220 | 27.27% | 4 PEs × (9 MACs + 6 adder-tree DSPs) = 60 DSP48E1s |
| **Block RAM Tile** | 1 *(2× RAMB18E1)* | 140 | 0.71% | 2 line buffers (`lb0`, `lb1`), 1× `RAMB18E1` each |
| **BUFGCTRL** | 1 | 32 | 3.13% | Global clock buffer |

*(Source: [`docs/utilization_report.txt`](./docs/utilization_report.txt))*

### Static Timing Analysis (100 MHz Target)

| Metric | Value | Status |
| :--- | :---: | :---: |
| **Target Clock Frequency** | 100.0 MHz (`10.000 ns` period) | — |
| **Worst Negative Slack (WNS)** | **+1.411 ns** | Met |
| **Total Negative Slack (TNS)** | **0.000 ns** (0 / 3,918 failing endpoints) | Met |
| **Worst Hold Slack (WHS)** | **+0.132 ns** | Met |
| **Total Hold Slack (THS)** | **0.000 ns** (0 / 3,918 failing endpoints) | Met |
| **Worst Pulse Width Slack (WPWS)** | **+4.500 ns** (0 / 302 failing endpoints) | Met |
| **Estimated Fmax** | **~116.4 MHz** | — |

- **Critical Path**: `STAGE1[3].PAIR.sum_stage1_reg[3]/CLK → result_reg` inside `processing_element` (DSP48E1 cascade in Stage 2 of the adder tree; 1 logic level, `6.445 ns` data path delay).

*(Source: [`docs/timing_report.txt`](./docs/timing_report.txt))*

---

## Verification & Simulation

### Testbench Suite

| Testbench | Target | What It Verifies |
| :--- | :--- | :--- |
| [`tb/tb_mac_unit.sv`](./tb/tb_mac_unit.sv) | `mac_unit` | Directed corner cases + 2,000 random `(pixel, weight, accumulator_in)` vectors with random `valid_in` bubbles checked against a SystemVerilog reference queue. |
| [`tb/tb_line_buffer.sv`](./tb/tb_line_buffer.sv) | `line_buffer_unit` | Multi-row wrap-around alignment and `valid_out` timing with random `valid_in` stalls against a reference pixel history. |
| [`tb/tb_conv_layer_top.sv`](./tb/tb_conv_layer_top.sv) | `conv_layer_top` | Self-checking system test against an internal golden convolution model: (1) all-ones kernel, (2) 4 simultaneous filters (Sobel Gx, Sobel Gy, Laplacian, Identity), and (3) random signed kernels with random streaming stalls. |
| [`tb/tb_image_processing.sv`](./tb/tb_image_processing.sv) | `conv_layer_top` | Full-frame `512×512` 8-bit grayscale BMP Sobel edge detection via SystemVerilog File I/O, generating vertical (`|Gx|`), horizontal (`|Gy|`), and combined (`|Gx| + |Gy|`) output BMPs. |
| [`sim/scripts/sobel_reference.py`](./sim/scripts/sobel_reference.py) | Golden Model | Pure-Python reference model that verifies the simulated BMP outputs pixel-by-pixel (**100.0000% bit-exact match**). |

### Sobel Edge Detection Results (`512×512` Lena)

Filter 0 is configured as Sobel $G_x$ (vertical edges) and Filter 1 as Sobel $G_y$ (horizontal edges), running concurrently in a single pass over the image:

| Input Image (`lena_gray.bmp`) | Vertical Edges (`|Gx|`) | Horizontal Edges (`|Gy|`) | Combined (`|Gx| + |Gy|`) |
| :---: | :---: | :---: | :---: |
| ![Input](./sim/input/lena_gray.bmp) | ![Vertical](./sim/output/output_vertical.bmp) | ![Horizontal](./sim/output/output_horizontal.bmp) | ![Combined](./sim/output/output_combined.bmp) |

### Running Simulations

#### Option 1: Xilinx Vivado (GUI Behavioral Simulation)
1. Add all files from `rtl/` as Design Sources and all files from `tb/` as Simulation Sources (Vivado automatically recognizes `.sv` files as SystemVerilog).
2. Right-click any testbench (`tb_mac_unit`, `tb_line_buffer`, `tb_conv_layer_top`, or `tb_image_processing`) and select **Set as Top** under *Simulation Sources*.
3. For `tb_image_processing`, copy `sim/input/lena_gray.bmp` into `<project>.sim/sim_1/behav/xsim/` (or edit `INPUT_BMP` at the top of `tb/tb_image_processing.sv` to use an absolute path with forward slashes).
4. Click **Run Behavioral Simulation**, then type `run all` in the Vivado Tcl Console and inspect the pass/fail summary.

#### Option 2: Vivado `xsim` (Command Line)
```bash
xvlog --sv rtl/*.sv tb/*.sv

# Unit & self-checking system tests
xelab tb_mac_unit       -s sim_mac && xsim sim_mac -runall
xelab tb_line_buffer    -s sim_lb  && xsim sim_lb  -runall
xelab tb_conv_layer_top -s sim_top && xsim sim_top -runall

# Full 512x512 BMP Sobel simulation + Python bit-exact check
cp sim/input/lena_gray.bmp .
xelab tb_image_processing -s sim_img && xsim sim_img -runall
python sim/scripts/sobel_reference.py --input sim/input/lena_gray.bmp --outdir .
```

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

## Future Work & Roadmap

To transition from behavioral/post-route verification to live Zynq-7000 SoC deployment on the ZedBoard:
- **AXI4-Stream Data Wrapper**: Wrap `conv_layer_top` with `TVALID`/`TREADY`/`TLAST` handshaking and an AXI4-Lite slave register interface for runtime kernel loading.
- **Zynq PS-PL DMA Integration**: Stream image frames directly between DDR memory and the Programmable Logic via Xilinx AXI DMA.
- **Bare-Metal / Embedded Linux Driver**: Write a C/C++ driver on the ARM Cortex-A9 PS to configure filter weights and process real-time camera/frame-buffer streams.

---

## License

This project is licensed under the **MIT License** — see [`LICENSE`](./LICENSE) for details.

## Author

**Divyansh Tripathi** — *Electrical Engineering Undergraduate | Aspiring Digital VLSI Engineer*
