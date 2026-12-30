#!/usr/bin/env python3
"""Send a grayscale image to the FPGA over UART and save the Sobel edge map.

The board UART is fixed at 3_000_000 baud. This script uses that rate only.
Images larger than 1280x720 are downscaled to fit, with aspect ratio preserved.
The script never upscales.
"""

from __future__ import annotations

import argparse
import sys
import threading
import time

from PIL import Image

try:
    import serial
except ImportError:
    print("Install pyserial: pip install pyserial", file=sys.stderr)
    sys.exit(1)

MAX_WIDTH = 1280
MAX_HEIGHT = 720
BAUD = 3_000_000
SYNC_BYTE = 0xA5
PACE_AHEAD = 1000


def parse_resize(text: str) -> tuple[int, int]:
    parts = text.lower().split("x")
    if len(parts) != 2:
        raise argparse.ArgumentTypeError("resize must look like WIDTHxHEIGHT")
    width = int(parts[0])
    height = int(parts[1])
    if width < 1 or height < 1:
        raise argparse.ArgumentTypeError("resize dimensions must be positive")
    return width, height


def fit_size(width: int, height: int) -> tuple[int, int]:
    scale = min(MAX_WIDTH / width, MAX_HEIGHT / height, 1.0)
    new_w = max(1, int(width * scale))
    new_h = max(1, int(height * scale))
    if new_w > MAX_WIDTH:
        new_w = MAX_WIDTH
    if new_h > MAX_HEIGHT:
        new_h = MAX_HEIGHT
    return new_w, new_h


def load_gray(path: str, resize: tuple[int, int] | None) -> Image.Image:
    img = Image.open(path).convert("L")
    if resize is not None:
        img = img.resize(resize)
    if img.width < 1 or img.height < 1:
        raise ValueError("image dimensions must be positive")
    fit_w, fit_h = fit_size(img.width, img.height)
    if (fit_w, fit_h) != (img.width, img.height):
        img = img.resize((fit_w, fit_h))
    return img


def frame_timeout_s(width: int, height: int) -> float:
    nbytes = 6 + 2 * width * height
    bits = nbytes * 10
    return max(2.0, 4.0 * bits / float(BAUD) + 1.0)


def exchange(port: str, payload: bytes, result_len: int, timeout_s: float) -> bytes:
    result = bytearray()
    error: list[BaseException] = []
    lock = threading.Lock()

    with serial.Serial(port, baudrate=BAUD, timeout=0.05) as ser:
        ser.reset_input_buffer()
        ser.reset_output_buffer()

        def reader() -> None:
            deadline = time.time() + timeout_s
            try:
                while True:
                    with lock:
                        got = len(result)
                    if got >= result_len:
                        return
                    if time.time() > deadline:
                        raise TimeoutError(
                            f"timed out after {timeout_s:.2f}s with {got}/{result_len} bytes"
                        )
                    chunk = ser.read(result_len - got)
                    if chunk:
                        with lock:
                            result.extend(chunk)
            except BaseException as exc:  # noqa: BLE001
                error.append(exc)

        thread = threading.Thread(target=reader, daemon=True)
        thread.start()

        sent = 0
        deadline = time.time() + timeout_s
        while sent < len(payload):
            if error:
                raise error[0]
            if time.time() > deadline:
                raise TimeoutError("timed out while sending")
            with lock:
                received = len(result)
            if sent - received >= PACE_AHEAD:
                time.sleep(0.0005)
                continue
            room = PACE_AHEAD - (sent - received)
            chunk = payload[sent : sent + room]
            ser.write(chunk)
            sent += len(chunk)
        ser.flush()

        thread.join(timeout_s + 1.0)
        if thread.is_alive():
            raise TimeoutError("reader thread did not finish")
        if error:
            raise error[0]
        if len(result) != result_len:
            raise TimeoutError(f"got {len(result)}/{result_len} result bytes")
        return bytes(result)


def main() -> int:
    parser = argparse.ArgumentParser(description="UART Sobel host for Nexys A7")
    parser.add_argument("--port", required=True, help="serial port, e.g. /dev/ttyUSB1")
    parser.add_argument("--input", required=True, help="input image path")
    parser.add_argument("--threshold", type=int, default=128, help="edge threshold 0-255")
    parser.add_argument("--output", default="edges.png", help="output edge image path")
    parser.add_argument(
        "--resize",
        type=parse_resize,
        help="optional WIDTHxHEIGHT resize before the 1280x720 fit",
    )
    parser.add_argument("--show", action="store_true", help="show the result image")
    args = parser.parse_args()

    if not 0 <= args.threshold <= 255:
        print("threshold must be in 0..255", file=sys.stderr)
        return 1

    img = load_gray(args.input, args.resize)
    pixels = img.tobytes()
    header = bytes(
        [
            SYNC_BYTE,
            img.width & 0xFF,
            (img.width >> 8) & 0xFF,
            img.height & 0xFF,
            (img.height >> 8) & 0xFF,
            args.threshold,
        ]
    )
    timeout_s = frame_timeout_s(img.width, img.height)
    result = exchange(args.port, header + pixels, img.width * img.height, timeout_s)
    out = Image.frombytes("L", (img.width, img.height), result)
    out.save(args.output)
    print(f"wrote {args.output} ({img.width}x{img.height})")
    if args.show:
        out.show()
    return 0


if __name__ == "__main__":
    sys.exit(main())
