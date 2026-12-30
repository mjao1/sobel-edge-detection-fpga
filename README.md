## Project Overview

A Sobel edge detector in synthesizable SystemVerilog on a Nexys A7-100T. A Python host converts an image to grayscale and streams it over UART. The FPGA runs a 3x3 Sobel filter and returns a binary edge map.

<p align="center">
  <img src="assets/sobel-edge-detection-fpga-diagram.png" width="100%" alt="Sobel FPGA block diagram">
</p>

## Architecture Overview

- Input is an 8-bit grayscale image, max 1280 x 720
- The filter is a 3x3 Sobel window with two line buffers of 1280 pixels
- Edges are found when `|Gx| + |Gy|` is greater than the threshold
- Border pixels are `0x00`

### UART frame

The host sends a 6-byte header, then `width * height` pixel bytes, row by row.

| Byte | Field |
| ---- | ----- |
| 0 | Sync `0xA5` |
| 1-2 | Width, unsigned 16-bit little-endian |
| 3-4 | Height, unsigned 16-bit little-endian |
| 5 | Threshold |

The FPGA returns `width * height` bytes over 3Mbaud 8N1 UART (RX at 3,000,000 baud, TX at 3,022,500 baud so result buffer drains faster than pixels arrive).

If a header or pixel state sees no byte for 500 ms, the frame is aborted and the parser returns to sync.

Result bits sit in an 8-entry by 1-bit FIFO. TX expands each bit to `0x00` or `0xFF`.

## FPGA demo (Nexys A7-100T, `xc7a100tcsg324-1`)

Send an image over the board USB-UART bridge and save the edge map from `sobel_host.py`.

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
3. From the repo root, run the host on the FPGA serial port:

   ```bash
   python sobel_host.py --port /dev/ttyUSB1 --input image.png --threshold 128 --output edges.png
   ```

If the image is wider than 1280 or taller than 720, the host downscales it to fit inside 1280x720 and keeps the aspect ratio.

Optional flags are `--resize WIDTHxHEIGHT` and `--show`. `--resize` cannot enlarge the source image. The host then fits the result inside 1280x720. `--threshold` defaults to 128 and must be in 0..255. `--output` defaults to `edges.png`.

The same host is also available as a desktop window:

```bash
python sobel_gui.py
```

Choose the serial port, open an image, set the threshold, and press **Run**. While the frame is running, the edge panel shows each complete row as it arrives. **Save edges** writes the returned edge map.

## Project Structure

```
sobel-edge-detection-fpga/
├── rtl/                 # UART, frame parser, Sobel stream, result FIFO
├── constraints/         # Nexys A7 pin constraints
├── sim/                 # Icarus testbenches and the Python golden model
├── sobel_host.py        # Host that sends an image and saves the edge map
├── sobel_gui.py         # Desktop window for the same host
└── requirements.txt     # pyserial and Pillow
```

## RTL Implementation

- **fpga_top**: Board top level. Synchronizes reset, connects UART RX, the frame parser, the Sobel stream, the result FIFO, and UART TX
- **uart_rx**: 8N1 receiver at 3,000,000 baud with a 2-FF synchronizer, 16x oversampling, and a stop-bit check
- **uart_tx**: 8N1 transmitter at 3,022,500 baud. The fractional NCO keeps phase across bytes
- **frame_ctrl**: Looks for `0xA5' header, parses it, checks the size limits, and streams `width * height` pixels
- **sobel_stream**: Two line buffers, a 3x3 window, `|Gx| + |Gy|`, and a threshold compare, borders are forced to 0
- **bit_fifo**: 8-entry by 1-bit register FIFO for result bits waiting on UART TX

## FPGA Implementation (`xc7a100tcsg324-1`)

### Resource Utilization (Vivado post-implementation)

| Resource | Utilization | Available | Utilization % |
| -------- | ----------- | --------- | ------------- |
| LUT      | 912         | 63400     | 1.44          |
| LUTRAM   | 0           | 19000     | 0.00          |
| FF       | 676         | 126800    | 0.53          |
| BRAM     | 1           | 135       | 0.74          |
| DSP      | 0           | 240       | 0.00          |
| Slice    | 358         | 15850     | 2.26          |


### Timing (100 MHz clk)

| Metric            | Setup          | Hold           |
| ----------------- | -------------- | -------------- |
| Worst slack       | 0.664 ns (WNS) | 0.074 ns (WHS) |
| Total slack       | 0 ns (TNS)     | 0.000 ns (THS) |
| Failing endpoints | 0              | 0              |
| Total endpoints   | 1926           | 1926           |

### Power

| Metric              | Value   |
| ------------------- | ------- |
| Total on-chip power | 0.107 W |

## Simulation

CI runs the same lint and simulation commands:

```bash
verilator --lint-only -Wall --top-module fpga_top rtl/*.sv
python3 sim/run_tests.py
```

`sim/run_tests.py` builds the golden edge maps and runs the UART testbench at 3 Mbaud timing. The 1280x720 frame is checked on a fast path that injects a pixel only when the result FIFO is not full. The script also runs the protocol test, the FIFO wrap test, and a 1280x8 bit-serial frame that checks interior FIFO fill <= 2 after the startup drain. A passing run prints `ALL PASS`.
