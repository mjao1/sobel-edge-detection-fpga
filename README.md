## Project Overview

A Sobel edge detector in synthesizable SystemVerilog on a Nexys A7-100T. A Python host converts an image to grayscale and streams it over UART. The FPGA runs a 3x3 Sobel filter and returns a binary edge map on the same link.

<p align="center">
  <img src="assets/sobel-edge-detection-fpga-diagram.png" width="100%" alt="Sobel FPGA block diagram">
</p>

## Architecture Overview

The host sends one frame. The FPGA filters it and sends the edge map back.

- Input is an 8-bit grayscale image, width 1 to 1280 and height 1 to 720
- The filter is a 3x3 Sobel window with two line buffers of 1280 pixels
- An interior pixel is an edge when `|Gx| + |Gy|` is greater than the threshold
- Border pixels are `0x00`
- The reply byte is `0xFF` for an edge and `0x00` otherwise

### UART frame

The host sends a 6-byte header, then `width * height` pixel bytes, row by row.

| Byte | Field |
| ---- | ----- |
| 0 | Sync `0xA5` |
| 1-2 | Width, unsigned 16-bit little-endian |
| 3-4 | Height, unsigned 16-bit little-endian |
| 5 | Threshold |

The FPGA replies with exactly `width * height` bytes. UART is 8N1 at 3 Mbaud. RX runs at 3,000,000 baud. TX runs at 3,022,500 baud so the result ring drains faster than pixels arrive.

A header with width 0, height 0, width above 1280, or height above 720 is dropped. The FPGA sends no reply and returns to sync hunt.

A bad stop bit in the pixel payload still counts as one pixel, using the sampled data. A bad stop bit in the header returns to sync hunt. If a header or pixel state sees no byte for 500 ms, the frame is aborted and the parser returns to sync hunt. While the result ring drains, one extra received byte is held for the next header.

Result bits sit in a 1-bit ring of 921600 entries. TX expands each bit to `0x00` or `0xFF`.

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

The host always uses 3,000,000 baud. If the image is wider than 1280 or taller than 720, the host downscales it to fit inside 1280x720 and keeps the aspect ratio. It never upscales. The header carries the size that is actually sent.

Optional flags are `--resize WIDTHxHEIGHT` and `--show`. `--resize` cannot enlarge the source image. The host then fits the result inside 1280x720. `--threshold` defaults to 128 and must be in 0..255. `--output` defaults to `edges.png`.

## Project Structure

```
sobel-edge-detection-fpga/
├── rtl/                 # UART, frame parser, Sobel stream, result ring
├── constraints/         # Nexys A7 pin constraints
├── sim/                 # Icarus testbenches and the Python golden model
├── sobel_host.py        # Host that sends an image and saves the edge map
└── requirements.txt     # pyserial and Pillow
```

## RTL Implementation

- **fpga_top**: Board top level. Synchronizes reset, connects UART RX, the frame parser, the Sobel stream, the result ring, and UART TX
- **uart_rx**: 8N1 receiver at 3,000,000 baud with a 2-FF synchronizer, 16x oversampling, and a stop-bit check
- **uart_tx**: 8N1 transmitter at 3,022,500 baud. The fractional NCO keeps phase across bytes
- **frame_ctrl**: Hunts for `0xA5`, parses the header, checks the size limits, and streams `width * height` pixels
- **sobel_stream**: Two line buffers, a 3x3 window, `|Gx| + |Gy|`, and a threshold compare. Borders are forced to 0
- **bit_ring**: 1-bit synchronous block RAM ring that holds one 1280x720 result

## FPGA Implementation (`xc7a100tcsg324-1`)

### Resource Utilization (Vivado post-implementation)

| Resource | Utilization | Available | Utilization % |
| -------- | ----------- | --------- | ------------- |
| LUT      | 1069        | 63400     | 1.69          |
| LUTRAM   | 0           | 19000     | 0.00          |
| FF       | 726         | 126800    | 0.57          |
| BRAM     | 30          | 135       | 22.22         |
| DSP      | 0           | 240       | 0.00          |
| Slice    | 402         | 15850     | 2.54          |

BRAM use is 30 tiles, from 29 RAMB36 and 2 RAMB18.

### Timing (100 MHz clk)

| Metric            | Setup          | Hold           |
| ----------------- | -------------- | -------------- |
| Worst slack       | 0.029 ns (WNS) | 0.045 ns (WHS) |
| Total slack       | 0 ns (TNS)     | 0.000 ns (THS) |
| Failing endpoints | 0              | 0              |
| Total endpoints   | 3122           | 3122           |

### Power

| Metric              | Value   |
| ------------------- | ------- |
| Total on-chip power | 0.111 W |

## Simulation

CI runs the same lint and simulation commands:

```bash
verilator --lint-only -Wall --top-module fpga_top rtl/*.sv
python3 sim/run_tests.py
```

`sim/run_tests.py` builds the golden edge maps and runs the UART testbench at 3 Mbaud timing. The 1280x720 frame is checked on a fast path that injects bytes without serial gaps. The script also runs the protocol test and the ring wrap test. A passing run prints `ALL PASS`.
