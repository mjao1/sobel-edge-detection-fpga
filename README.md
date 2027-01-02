## Project Overview

A Sobel edge detector in synthesizable SystemVerilog on a Nexys A7-100T. The Python host streams RGB pixels over UART. The FPGA converts each pixel to grayscale and returns a binary edge map.

<p align="center">
  <img src="assets/sobel-edge-detection-fpga-diagram.png" width="100%" alt="Sobel FPGA block diagram">
</p>

## Architecture Overview

- Input is an RGB image, max 1280 x 720. The FPGA computes `Y = (77*R + 150*G + 29*B) >> 8`
- The filter is a 3x3 Sobel window with two line buffers of 1280 pixels
- Edges are found when `|Gx| + |Gy|` is greater than the threshold
- Border pixels are `0x00`

### UART frame

The host sends a 6-byte header, then `width * height` RGB pixels, 3 bytes each in R, G, B order, row by row.

| Byte | Field |
| ---- | ----- |
| 0 | Sync `0xA5` |
| 1-2 | Width, unsigned 16-bit little-endian |
| 3-4 | Height, unsigned 16-bit little-endian |
| 5 | Threshold |

The FPGA returns `width * height` bytes. The link is 8N1 at 6,000,000 baud both ways.

The FT2232H makes 6 Mbaud as 12 MHz / 2, error 0. The FPGA RX NCO uses `TICK_HZ = 96_000_000` with 16x oversampling, 16.667 clocks per bit, average error 0. The TX NCO adds 6,000,000 each 100 MHz clock, average error 0. Combined FPGA vs FTDI error is 0 before crystal ppm. 8 Mbaud and 12 Mbaud need more than 100 MHz for 16x oversampling, so 6 Mbaud is the highest rate that keeps the current RX scheme.

RX takes 3 bytes per pixel and TX sends 1, so TX keeps up at the same baud. pyserial and the FT2232H channel use one baud, so RX and TX stay matched.

If a header or pixel state sees no byte for 500 ms, the frame is aborted and the parser returns to sync.

Result bits sit in an 8-entry by 1-bit FIFO. TX expands each bit to `0x00` or `0xFF`.

## FPGA demo (Nexys A7-100T, `xc7a100tcsg324-1`)

Run `python sobel_host.py`, send an image over the board USB-UART bridge, and save the edge map.

<p align="center">
  <img src="https://github.com/user-attachments/assets/eb4df749-3f88-41db-a133-1d473dd258ef" width="49%" alt="Highway input"/> <img src="https://github.com/user-attachments/assets/365c8a94-5303-476b-af10-55445f00e54d" width="50%" alt="Highway edges"/>
</p>
<p align="center">
  <img src="https://github.com/user-attachments/assets/5d11b978-2d57-4616-afa0-b9657485fbc7" width="49%" alt="Garfield input"/> <img src="https://github.com/user-attachments/assets/a85007ea-1d78-4fa7-bb0d-466dbc1af1d0" width="50%" alt="Garfield edges"/>
</p>
<p align="center">
  <img src="https://github.com/user-attachments/assets/eb916cda-808f-4586-93e6-233fbb385ddb" width="49%" alt="Board layout input"/> <img src="https://github.com/user-attachments/assets/35e44b44-8a9d-427d-a948-93c538a196d8" width="50%" alt="Board layout edges"/>
</p>

### How to demo

1. Program the FPGA with the Sobel bitstream
2. Install requirements with `pip install -r requirements.txt`
3. From the repo root, run the host:

   ```bash
   python sobel_host.py
   ```

The host downscales a larger image to fit and keeps the aspect ratio.

Choose the serial port, open an image, set the threshold, and press **Run**. The threshold is 0–255 and defaults to 128. While the frame is running, the edge panel shows each complete row as it arrives. **Save edges** writes the returned edge map.

## Project Structure

```
sobel-edge-detection-fpga/
├── rtl/                 # UART, frame parser, Sobel stream, result FIFO
├── constraints/         # Nexys A7 pin constraints
├── sim/                 # Icarus testbenches and the Python golden model
├── sobel_host.py        # Desktop window that sends an image and shows the edge map
└── requirements.txt     # pyserial and Pillow
```

## RTL Implementation

- **fpga_top**: Board top level. Synchronizes reset, connects UART RX, the pixel assembler, the gray unit, the frame parser, the Sobel stream, the result FIFO, and UART TX
- **uart_rx**: 8N1 receiver with a 2-FF synchronizer, 16x oversampling, and a stop-bit check
- **uart_tx**: 8N1 transmitter. The fractional NCO keeps phase across bytes
- **pixel_asm**: Collects three UART bytes into one RGB pixel
- **gray_unit**: Computes `Y = (77*R + 150*G + 29*B) >> 8`
- **frame_ctrl**: Checks the size limits and streams assembled pixels
- **sobel_stream**: Builds the 3x3 window and writes each result bit
- **bit_fifo**: Holds result bits until UART TX accepts them

## FPGA Implementation (`xc7a100tcsg324-1`)

### Resource Utilization (Vivado post-implementation)

| Resource | Utilization | Available | Utilization % |
| -------- | ----------- | --------- | ------------- |
| LUT      | 990         | 63400     | 1.56          |
| LUTRAM   | 0           | 19000     | 0.00          |
| FF       | 698         | 126800    | 0.55          |
| BRAM     | 1           | 135       | 0.74          |
| DSP      | 0           | 240       | 0.00          |
| Slice    | 380         | 15850     | 2.40          |


### Timing (100 MHz clk)

| Metric            | Setup          | Hold           |
| ----------------- | -------------- | -------------- |
| Worst slack       | 0.536 ns (WNS) | 0.122 ns (WHS) |
| Total slack       | 0 ns (TNS)     | 0.000 ns (THS) |
| Failing endpoints | 0              | 0              |
| Total endpoints   | 2010           | 2010           |

### Power

| Metric              | Value   |
| ------------------- | ------- |
| Total on-chip power | 0.106 W |

## Simulation

CI runs the same lint and simulation commands:

```bash
verilator --lint-only -Wall --top-module fpga_top rtl/*.sv
python3 sim/run_tests.py
```

`sim/run_tests.py` builds the golden edge maps from RGB with the same integer gray formula and runs the UART testbench. The 1280x720 frame is checked on a fast path that injects RGB bytes only when the result FIFO is not full. The script also runs the pixel assembler and gray unit test, the protocol test, the FIFO wrap test, and a 1280x8 bit-serial frame that checks interior FIFO fill <= 2 after the startup drain. A passing run prints `ALL PASS`.
