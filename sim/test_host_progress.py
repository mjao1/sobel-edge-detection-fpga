#!/usr/bin/env python3
"""Check host loopback transfer and progressive result delivery."""

from __future__ import annotations

import errno
import os
import struct
import sys
import tempfile
import threading
import time
from pathlib import Path

try:
    import termios
except ImportError:
    termios = None

from PIL import Image

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
sys.path.insert(0, str(ROOT / "sim"))

import sobel_host  # noqa: E402
from sobel_golden import sobel_rgb_map  # noqa: E402
from sobel_host import partial_edge_image  # noqa: E402


class PacedSerial:
    """Fake UART that returns one result row at a time."""

    def __init__(self, port: str, baudrate: int, timeout: float, row_delay_s: float = 0.02) -> None:
        del port, baudrate, timeout
        self.row_delay_s = row_delay_s
        self._rx = bytearray()
        self._tx = bytearray()
        self._lock = threading.Lock()
        self._width = 0
        self._height = 0
        self._threshold = 0
        self._header = bytearray()
        self._pixels = bytearray()
        self._ready_rows = 0
        self._next_row_at = 0.0
        self._result = b""
        self.written = bytearray()

    def __enter__(self) -> PacedSerial:
        return self

    def __exit__(self, *args: object) -> None:
        return None

    def reset_input_buffer(self) -> None:
        with self._lock:
            self._rx.clear()

    def reset_output_buffer(self) -> None:
        return None

    def write(self, payload: bytes) -> int:
        with self._lock:
            self.written.extend(payload)
            self._tx.extend(payload)
            self._consume_tx()
        return len(payload)

    def flush(self) -> None:
        return None

    @property
    def in_waiting(self) -> int:
        with self._lock:
            self._release_rows()
            return len(self._rx)

    def read(self, size: int) -> bytes:
        deadline = time.time() + 0.05
        while True:
            with self._lock:
                self._release_rows()
                if self._rx:
                    chunk = bytes(self._rx[:size])
                    del self._rx[:size]
                    return chunk
            if time.time() >= deadline:
                return b""
            time.sleep(0.001)

    def _consume_tx(self) -> None:
        data = bytes(self._tx)
        self._tx.clear()
        if len(self._header) < 6:
            need = 6 - len(self._header)
            self._header.extend(data[:need])
            data = data[need:]
            if len(self._header) < 6:
                return
            if self._header[0] != 0xA5:
                raise RuntimeError("missing sync")
            self._width = self._header[1] | (self._header[2] << 8)
            self._height = self._header[3] | (self._header[4] << 8)
            self._threshold = self._header[5]
        self._pixels.extend(data)
        if len(self._pixels) < self._width * self._height * 3:
            return
        self._result = sobel_rgb_map(
            bytes(self._pixels[: self._width * self._height * 3]),
            self._width,
            self._height,
            self._threshold,
        )
        self._next_row_at = time.time()

    def _release_rows(self) -> None:
        if not self._result or self._ready_rows >= self._height:
            return
        now = time.time()
        while self._ready_rows < self._height and now >= self._next_row_at:
            start = self._ready_rows * self._width
            self._rx.extend(self._result[start : start + self._width])
            self._ready_rows += 1
            self._next_row_at += self.row_delay_s


def make_image(path: Path, width: int, height: int) -> Image.Image:
    pix = bytearray(width * height)
    for y in range(height):
        for x in range(width):
            pix[y * width + x] = 20 if x < width // 2 else 200
    rgb = bytearray(width * height * 3)
    for i, value in enumerate(pix):
        rgb[3 * i] = value
        rgb[3 * i + 1] = value
        rgb[3 * i + 2] = value
    img = Image.frombytes("RGB", (width, height), bytes(rgb))
    img.save(path)
    return img


def check_partial_image() -> None:
    width, height = 4, 3
    data = bytes([0xFF] * 4 + [0x00] * 4)
    img, rows = partial_edge_image(data, width, height)
    if rows != 2:
        raise SystemExit(f"expected 2 complete rows, got {rows}")
    raw = img.tobytes()
    if raw[:8] != data or raw[8:] != bytes(4):
        raise SystemExit("partial edge image did not keep unfinished rows black")


def expected_header(width: int, height: int, threshold: int) -> bytes:
    return struct.pack("<BHHB", 0xA5, width, height, threshold)


def check_progress_callback() -> None:
    width, height, threshold = 8, 6, 40
    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp) / "in.png"
        img = make_image(path, width, height)
        seen: list[int] = []
        ports: list[PacedSerial] = []

        def progress(data: bytes) -> None:
            seen.append(len(data))

        def factory(port: str, baudrate: int, timeout: float) -> PacedSerial:
            if baudrate != sobel_host.BAUD:
                raise SystemExit(f"host opened baud {baudrate}, want {sobel_host.BAUD}")
            serial_port = PacedSerial(port, baudrate, timeout)
            ports.append(serial_port)
            return serial_port

        original = sobel_host.serial.Serial
        sobel_host.serial.Serial = factory  # type: ignore[misc, assignment]
        try:
            result = sobel_host.send_frame("fake", img, threshold, progress=progress)
        finally:
            sobel_host.serial.Serial = original  # type: ignore[misc]

    if len(ports) != 1:
        raise SystemExit(f"expected one fake serial, got {len(ports)}")
    got_header = bytes(ports[0].written[:6])
    want_header = expected_header(width, height, threshold)
    if got_header != want_header:
        raise SystemExit(f"header mismatch: got {got_header.hex()} want {want_header.hex()}")

    expected = sobel_rgb_map(img.tobytes(), width, height, threshold)
    if result != expected:
        raise SystemExit("paced loopback result mismatch")
    if not seen:
        raise SystemExit("progress callback never ran")
    if seen[-1] != width * height:
        raise SystemExit(f"final progress count {seen[-1]} != {width * height}")
    partial = [n for n in seen if 0 < n < width * height]
    if not partial:
        raise SystemExit(f"no intermediate progress counts: {seen}")
    complete = [n for n in partial if n % width == 0]
    if not complete:
        raise SystemExit(f"no complete intermediate rows: {seen}")
    print(f"PROGRESS counts={seen}", flush=True)


def check_loopback() -> None:
    width, height, threshold = 8, 6, 40
    with tempfile.TemporaryDirectory() as tmp:
        src = Path(tmp) / "in.png"
        make_image(src, width, height)
        img = sobel_host.prepare_image(str(src))
        master, slave = os.openpty()
        port = os.ttyname(slave)
        stop = threading.Event()
        buf = bytearray()

        def responder() -> None:
            result = b""
            sent = 0
            try:
                while not stop.is_set():
                    try:
                        chunk = os.read(master, 256)
                    except OSError:
                        return
                    if not chunk:
                        return
                    buf.extend(chunk)
                    if not result and len(buf) >= 6 + width * height * 3:
                        pixels = bytes(buf[6 : 6 + width * height * 3])
                        result = sobel_rgb_map(pixels, width, height, threshold)
                    if result and sent < len(result):
                        n = os.write(master, result[sent:])
                        sent += n
            except OSError:
                return

        thread = threading.Thread(target=responder, daemon=True)
        thread.start()
        try:
            got = sobel_host.send_frame(port, img, threshold)
        finally:
            stop.set()
            os.close(master)
            os.close(slave)
            thread.join(timeout=1)
        if got != sobel_rgb_map(img.tobytes(), width, height, threshold):
            raise SystemExit("loopback image mismatch")
        got_header = bytes(buf[:6])
        want_header = expected_header(width, height, threshold)
        if got_header != want_header:
            raise SystemExit(f"loopback header mismatch: got {got_header.hex()} want {want_header.hex()}")
        print("LOOPBACK matched", flush=True)


def check_header_high_bytes() -> None:
    width, height, threshold = 300, 260, 40
    want_header = expected_header(width, height, threshold)
    if want_header[2] == 0 or want_header[4] == 0:
        raise SystemExit("high-byte header case did not set both u16 high bytes")

    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp) / "in.png"
        img = make_image(path, width, height)
        ports: list[PacedSerial] = []

        def factory(port: str, baudrate: int, timeout: float) -> PacedSerial:
            serial_port = PacedSerial(port, baudrate, timeout, row_delay_s=0.0)
            ports.append(serial_port)
            return serial_port

        original = sobel_host.serial.Serial
        sobel_host.serial.Serial = factory  # type: ignore[misc, assignment]
        try:
            sobel_host.send_frame("fake", img, threshold)
        finally:
            sobel_host.serial.Serial = original  # type: ignore[misc]

    if len(ports) != 1:
        raise SystemExit(f"expected one fake serial, got {len(ports)}")
    got_header = bytes(ports[0].written[:6])
    if got_header != want_header:
        raise SystemExit(f"paced header mismatch: got {got_header.hex()} want {want_header.hex()}")

    master, slave = os.openpty()
    port = os.ttyname(slave)
    stop = threading.Event()
    buf = bytearray()

    def responder() -> None:
        result = b""
        sent = 0
        try:
            while not stop.is_set():
                try:
                    chunk = os.read(master, 4096)
                except OSError:
                    return
                if not chunk:
                    return
                buf.extend(chunk)
                if not result and len(buf) >= 6 + width * height * 3:
                    pixels = bytes(buf[6 : 6 + width * height * 3])
                    result = sobel_rgb_map(pixels, width, height, threshold)
                if result and sent < len(result):
                    n = os.write(master, result[sent:])
                    sent += n
        except OSError:
            return

    thread = threading.Thread(target=responder, daemon=True)
    thread.start()
    try:
        sobel_host.send_frame(port, img, threshold)
    finally:
        stop.set()
        os.close(master)
        os.close(slave)
        thread.join(timeout=1)
    got_header = bytes(buf[:6])
    if got_header != want_header:
        raise SystemExit(f"loopback header mismatch: got {got_header.hex()} want {want_header.hex()}")
    print(f"HEADER high bytes {got_header.hex()}", flush=True)


def check_rgb_prepare() -> None:
    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp) / "palette.png"
        pal = Image.new("P", (4, 3))
        pal.putpalette([20, 40, 60] * 256)
        pal.save(path)
        img = sobel_host.prepare_image(str(path))
        if img.mode != "RGB" or img.size != (4, 3):
            raise SystemExit(f"palette prepare got {img.mode} {img.size}")
        path = Path(tmp) / "alpha.png"
        Image.new("RGBA", (5, 2), (9, 8, 7, 128)).save(path)
        img = sobel_host.prepare_image(str(path))
        if img.mode != "RGB" or img.getpixel((0, 0)) != (9, 8, 7):
            raise SystemExit(f"alpha prepare got {img.mode} {img.getpixel((0, 0))}")
        path = Path(tmp) / "big.png"
        Image.new("RGB", (1600, 900), (1, 2, 3)).save(path)
        img = sobel_host.prepare_image(str(path))
        if img.size != (1280, 720):
            raise SystemExit(f"resize got {img.size}")
    print("RGB prepare matched", flush=True)


def check_custom_baud_error() -> None:
    missing = sobel_host.serial.SerialException(2, "could not open port /dev/missing: [Errno 2] No such file or directory")
    denied = sobel_host.serial.SerialException(13, "could not open port /dev/ttyUSB0: [Errno 13] Permission denied")
    if sobel_host.is_custom_baud_failure(missing) or sobel_host.is_custom_baud_failure(denied):
        raise SystemExit("port missing or permission errors were classified as a baud failure")

    failures: list[BaseException] = []
    if termios is not None:
        failures.append(termios.error(errno.EINVAL, "Invalid argument"))
    wrapped = sobel_host.serial.SerialException("Could not configure port: (22, 'Invalid argument')")
    wrapped.__cause__ = OSError(errno.EINVAL, "Invalid argument")
    failures.append(wrapped)
    failures.append(ValueError("Failed to set custom baud rate (6000000): [Errno 22] Invalid argument"))
    for exc in failures:
        if not sobel_host.is_custom_baud_failure(exc):
            raise SystemExit(f"custom baud failure was not classified: {exc!r}")

    class BoomSerial:
        def __init__(self, port: str, baudrate: int, timeout: float) -> None:
            del port, baudrate, timeout
            raise ValueError("Failed to set custom baud rate (6000000): [Errno 22] Invalid argument")

    original = sobel_host.serial.Serial
    sobel_host.serial.Serial = BoomSerial  # type: ignore[misc, assignment]
    try:
        sobel_host.open_serial("fake")
    except RuntimeError as exc:
        message = str(exc)
    else:
        raise SystemExit("open_serial did not raise the baud setup error")
    finally:
        sobel_host.serial.Serial = original  # type: ignore[misc]
    if "can't set 6,000,000 baud" not in message or "pyserial/pyserial" not in message:
        raise SystemExit(f"baud setup message mismatch: {message}")
    print("BAUD setup error matched", flush=True)


def check_gui_partial() -> None:
    if not os.environ.get("DISPLAY"):
        print("GUI partial skipped: no display", flush=True)
        return

    import tkinter as tk

    from sobel_host import SobelGui

    width, height, threshold = 16, 12, 40
    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp) / "in.png"
        img = make_image(path, width, height)
        original = sobel_host.serial.Serial

        def factory(port: str, baudrate: int, timeout: float) -> PacedSerial:
            return PacedSerial(port, baudrate, timeout, row_delay_s=0.05)

        sobel_host.serial.Serial = factory  # type: ignore[misc, assignment]
        root = tk.Tk()
        try:
            gui = SobelGui(root)
            gui.sent_image = img
            gui.source_size = (width, height)
            gui.show_image(gui.input_label, img, "input")
            gui.port_var.set("SIM")
            gui.run()
            partial = ""
            deadline = time.time() + 5
            while time.time() < deadline:
                root.update()
                status = gui.status_var.get()
                if " rows " in status:
                    got, total = status.rsplit(" rows ", 1)[1].split("/")
                    if 0 < int(got) < int(total):
                        partial = status
                        break
                time.sleep(0.02)
            if not partial:
                raise SystemExit(f"GUI never showed a partial frame: {gui.status_var.get()!r}")
            print(f"GUI partial {partial}", flush=True)
            finish = time.time() + 5
            while gui.busy and time.time() < finish:
                root.update()
                time.sleep(0.02)
            if gui.busy:
                raise SystemExit("GUI run did not finish")
        finally:
            sobel_host.serial.Serial = original  # type: ignore[misc]
            root.destroy()


def main() -> int:
    check_partial_image()
    check_custom_baud_error()
    check_rgb_prepare()
    check_progress_callback()
    check_loopback()
    check_header_high_bytes()
    check_gui_partial()
    print("PASS progress", flush=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
