# Sobel Edge Detection FPGA
A convolution-based Sobel edge detection system on the Nexys A7 FPGA. A Python host converts an input image to grayscale and streams it over UART. The FPGA runs a 3x3 Sobel filter with two line buffers and returns a binary edge map over the same UART link. Threshold is sent in the frame header.
<p align = "center">
  <img src="https://github.com/user-attachments/assets/eb4df749-3f88-41db-a133-1d473dd258ef" width="49%"/> <img src="https://github.com/user-attachments/assets/365c8a94-5303-476b-af10-55445f00e54d" width="50%"/>
  <img src="https://github.com/user-attachments/assets/eb916cda-808f-4586-93e6-233fbb385ddb" width="49%"/> <img src="https://github.com/user-attachments/assets/a85007ea-1d78-4fa7-bb0d-466dbc1af1d0" width="50%"/>
  <img src="https://github.com/user-attachments/assets/5d11b978-2d57-4616-afa0-b9657485fbc7" width="49%"/> <img src="https://github.com/user-attachments/assets/35e44b44-8a9d-427d-a948-93c538a196d8" width="50%"/>

## UART frame
The host sends a 6-byte header, then `width * height` grayscale pixels, row-major:

| Byte | Field |
| ---- | ----- |
| 0 | Sync `0xA5` |
| 1-2 | Width, little-endian |
| 3-4 | Height, little-endian |
| 5 | Threshold |

The FPGA replies with exactly `width * height` bytes. Each byte is `0x00` or `0xFF`. Border pixels are `0x00`. An interior pixel is an edge when `|Gx| + |Gy|` is greater than the threshold.

Max size is 1280x720. A header with width 0, height 0, width above 1280, or height above 720 is dropped. The FPGA sends nothing for that header and returns to sync hunt. The two Sobel line buffers are 1280 pixels deep. Result bits are stored in a 1-bit ring of 921600 entries, one full frame. Each bit is expanded to `0x00` or `0xFF` on the way to UART TX. The ring uses synchronous block RAM.

UART is 8N1 at 3 Mbaud on the Nexys A7 USB-UART, from the 100 MHz board clock. RX uses a fractional NCO at 3,000,000 baud, so its average baud error is 0. TX uses a fractional NCO at 3,022,500 baud, +0.75% over RX, so the FPGA drains the result ring faster than pixels arrive. That TX offset is inside normal UART tolerance. RX uses a 2-FF synchronizer, 16x oversampling, and a stop-bit check.

A bad stop bit during the pixel payload still counts as one pixel, using the sampled data, so the frame stays aligned. A bad stop bit during the header returns to sync hunt. The parser does not hunt for `0xA5` in the middle of a pixel payload. If a header or pixel state sees no received byte for 500 ms, the frame is aborted and the parser returns to sync hunt. While the result ring drains, one extra received byte is held and then used as the start of the next header.

## Host
```bash
pip install -r requirements.txt
python sobel_host.py --port /dev/ttyUSB1 --input image.png --threshold 128 --output edges.png
```
The host always uses 3,000,000 baud to match the RTL. If the image is wider than 1280 or taller than 720, the host downscales it to fit inside 1280x720 and keeps the aspect ratio. The limiting side is set exactly to 1280 or 720. It never upscales. The header carries the size that is actually sent. Optional flags: `--resize WIDTHxHEIGHT`, `--show`. `--resize` cannot enlarge the source image. The host then fits the result inside 1280x720. The host writes the whole frame at once and reads result bytes as they arrive.

## Simulation
```bash
python3 sim/run_tests.py
```
This builds the golden maps and runs the UART testbench at 3 Mbaud timing. The 1280x720 frame is checked on a fast path that injects bytes without serial gaps.
