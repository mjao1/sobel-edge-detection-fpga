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
from collections.abc import Callable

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
    if width <= MAX_WIDTH and height <= MAX_HEIGHT:
        return width, height
    if width * MAX_HEIGHT >= height * MAX_WIDTH:
        new_w = MAX_WIDTH
        new_h = max(1, (height * MAX_WIDTH) // width)
    else:
        new_h = MAX_HEIGHT
        new_w = max(1, (width * MAX_HEIGHT) // height)
    return new_w, new_h


def load_gray(path: str, resize: tuple[int, int] | None) -> Image.Image:
    img = Image.open(path).convert("L")
    src_w, src_h = img.width, img.height
    if resize is not None:
        req_w, req_h = resize
        if req_w > src_w or req_h > src_h:
            raise ValueError("--resize cannot upscale beyond the source image")
        img = img.resize((req_w, req_h))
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


def validate_threshold(threshold: int) -> int:
    if not 0 <= threshold <= 255:
        raise ValueError("threshold must be in 0..255")
    return threshold


def pack_header(width: int, height: int, threshold: int) -> bytes:
    return bytes(
        [
            SYNC_BYTE,
            width & 0xFF,
            (width >> 8) & 0xFF,
            height & 0xFF,
            (height >> 8) & 0xFF,
            threshold,
        ]
    )


def prepare_image(path: str, resize: tuple[int, int] | None = None) -> Image.Image:
    return load_gray(path, resize)


def partial_edge_image(data: bytes, width: int, height: int) -> tuple[Image.Image, int]:
    rows = min(height, len(data) // width) if width else 0
    canvas = bytearray(width * height)
    canvas[: rows * width] = data[: rows * width]
    return Image.frombytes("L", (width, height), bytes(canvas)), rows


def send_frame(
    port: str,
    img: Image.Image,
    threshold: int,
    progress: Callable[[bytes], None] | None = None,
) -> bytes:
    threshold = validate_threshold(threshold)
    payload = pack_header(img.width, img.height, threshold) + img.tobytes()
    timeout_s = frame_timeout_s(img.width, img.height)
    return exchange(port, payload, img.width * img.height, timeout_s, progress)


def exchange(
    port: str,
    payload: bytes,
    result_len: int,
    timeout_s: float,
    progress: Callable[[bytes], None] | None = None,
) -> bytes:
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
                    waiting = ser.in_waiting
                    chunk = ser.read(waiting if waiting else 1)
                    if chunk:
                        with lock:
                            result.extend(chunk)
                            snapshot = bytes(result) if progress is not None else b""
                        if progress is not None:
                            progress(snapshot)
            except BaseException as exc:  # noqa: BLE001
                error.append(exc)

        thread = threading.Thread(target=reader, daemon=True)
        thread.start()
        ser.write(payload)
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
        help="optional WIDTHxHEIGHT resize; cannot upscale, then fit inside 1280x720",
    )
    parser.add_argument("--show", action="store_true", help="show the result image")
    args = parser.parse_args()

    try:
        validate_threshold(args.threshold)
    except ValueError as exc:
        print(str(exc), file=sys.stderr)
        return 1

    img = prepare_image(args.input, args.resize)
    result = send_frame(args.port, img, args.threshold)
    out = Image.frombytes("L", (img.width, img.height), result)
    out.save(args.output)
    print(f"wrote {args.output} ({img.width}x{img.height})")
    if args.show:
        out.show()
    return 0


if __name__ == "__main__":
    sys.exit(main())
