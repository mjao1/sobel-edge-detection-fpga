# Sobel Edge Detection FPGA
A convolution-based Sobel edge detection system on the Nexys A7 FPGA. A Python host converts an input image to grayscale and streams it over UART. The FPGA runs a 3x3 Sobel filter with two line buffers and returns a binary edge map over the same UART link. Threshold is sent in the frame header.
<p align = "center">
  <img src="https://github.com/user-attachments/assets/996b5f9b-7dea-4d06-9649-db518f84a09c">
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

Max width is 1024. Height is 1 to 65535. UART is 8N1 at 3 Mbaud on the Nexys A7 USB-UART, from the 100 MHz board clock. An integer divider of 33 would run at 3,030,303 baud (+1.01%). The RTL uses a fractional NCO instead, so the average baud error is 0. RX uses a 2-FF synchronizer, 16x oversampling, and a stop-bit check.

## Host
```bash
pip install -r requirements.txt
python image_to_mem.py --port /dev/ttyUSB1 --input image.png --threshold 128 --output edges.png
```
Optional flags: `--resize WIDTHxHEIGHT`, `--baud`, `--show`. Width above 1024 is rejected unless `--resize` brings it down.

## Simulation
```bash
python3 sim/run_tests.py
```
This builds the golden maps and runs the UART testbench at 3 Mbaud timing.
