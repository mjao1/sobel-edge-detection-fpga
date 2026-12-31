#!/usr/bin/env python3
"""Desktop GUI that sends a grayscale image to the FPGA and shows the Sobel edge map.

The board UART is fixed at 3_000_000 baud. This script uses that rate only.
Images larger than 1280x720 are downscaled to fit, with aspect ratio preserved.
The script never upscales.
"""

from __future__ import annotations

import queue
import sys
import threading
import time
from collections.abc import Callable

try:
    from PIL import Image, ImageTk
except ImportError:
    print("Install Pillow with ImageTk support", file=sys.stderr)
    sys.exit(1)

try:
    import serial
    from serial.tools import list_ports
except ImportError:
    print("Install pyserial: pip install pyserial", file=sys.stderr)
    sys.exit(1)

try:
    import tkinter as tk
    from tkinter import filedialog, messagebox, ttk
except ImportError:
    print("Install tkinter: python3-tk", file=sys.stderr)
    sys.exit(1)

MAX_WIDTH = 1280
MAX_HEIGHT = 720
BAUD = 3_000_000
SYNC_BYTE = 0xA5
PREVIEW_W = 420
PREVIEW_H = 320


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


def load_gray(path: str) -> Image.Image:
    img = Image.open(path).convert("L")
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


def prepare_image(path: str) -> Image.Image:
    return load_gray(path)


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


def list_serial_ports() -> list[str]:
    return [port.device for port in list_ports.comports()]


def fit_preview(img: Image.Image, max_w: int, max_h: int) -> Image.Image:
    scale = min(max_w / img.width, max_h / img.height, 1.0)
    size = (max(1, int(img.width * scale)), max(1, int(img.height * scale)))
    if size == (img.width, img.height):
        return img
    return img.resize(size)


class SobelGui:
    def __init__(self, root: tk.Tk) -> None:
        self.root = root
        self.root.title("Sobel host")
        self.input_path: str | None = None
        self.source_size: tuple[int, int] | None = None
        self.sent_image: Image.Image | None = None
        self.edge_image: Image.Image | None = None
        self.input_photo: ImageTk.PhotoImage | None = None
        self.edge_photo: ImageTk.PhotoImage | None = None
        self.busy = False
        self.results: queue.Queue[tuple[str, object]] = queue.Queue()
        self.progress_lock = threading.Lock()
        self.progress_bytes = b""
        self.progress_size = (0, 0)
        self.progress_rows = -1

        controls = ttk.Frame(root, padding=8)
        controls.pack(fill=tk.X)

        ttk.Label(controls, text="Port").pack(side=tk.LEFT)
        self.port_var = tk.StringVar()
        self.port_box = ttk.Combobox(controls, textvariable=self.port_var, width=18, state="readonly")
        self.port_box.pack(side=tk.LEFT, padx=4)
        self.refresh_button = ttk.Button(controls, text="Refresh", command=self.refresh_ports)
        self.refresh_button.pack(side=tk.LEFT)

        self.open_button = ttk.Button(controls, text="Open image", command=self.open_image)
        self.open_button.pack(side=tk.LEFT, padx=8)
        ttk.Label(controls, text="Threshold").pack(side=tk.LEFT)
        self.threshold_var = tk.StringVar(value="128")
        self.threshold_box = ttk.Spinbox(
            controls, from_=0, to=255, textvariable=self.threshold_var, width=5
        )
        self.threshold_box.pack(side=tk.LEFT, padx=4)

        self.run_button = ttk.Button(controls, text="Run", command=self.run)
        self.run_button.pack(side=tk.LEFT, padx=4)
        self.save_button = ttk.Button(controls, text="Save edges", command=self.save_edges)
        self.save_button.pack(side=tk.LEFT)

        views = ttk.Frame(root, padding=8)
        views.pack(fill=tk.BOTH, expand=True)
        self.input_label = ttk.Label(views, text="Input", anchor=tk.CENTER)
        self.input_label.pack(side=tk.LEFT, fill=tk.BOTH, expand=True, padx=4)
        self.edge_label = ttk.Label(views, text="Edges", anchor=tk.CENTER)
        self.edge_label.pack(side=tk.LEFT, fill=tk.BOTH, expand=True, padx=4)

        self.status_var = tk.StringVar(value="Open an image and choose a serial port.")
        ttk.Label(root, textvariable=self.status_var, padding=8).pack(fill=tk.X)

        self.refresh_ports()
        self.root.after(100, self.poll_results)

    def set_controls(self, enabled: bool) -> None:
        state = tk.NORMAL if enabled else tk.DISABLED
        self.open_button.configure(state=state)
        self.refresh_button.configure(state=state)
        self.threshold_box.configure(state=state)
        self.run_button.configure(state=state)
        self.save_button.configure(state=state)
        self.port_box.configure(state="readonly" if enabled else tk.DISABLED)

    def refresh_ports(self) -> None:
        ports = list_serial_ports()
        self.port_box["values"] = ports
        if ports and self.port_var.get() not in ports:
            self.port_var.set(ports[0])
        if not ports:
            self.port_var.set("")

    def open_image(self) -> None:
        path = filedialog.askopenfilename(
            title="Open image",
            filetypes=[("Images", "*.png *.jpg *.jpeg *.bmp *.gif"), ("All files", "*.*")],
        )
        if not path:
            return
        try:
            source = Image.open(path)
            self.source_size = (source.width, source.height)
            sent = prepare_image(path)
        except Exception as exc:  # noqa: BLE001
            self.status_var.set(f"Error: {exc}")
            return
        self.input_path = path
        self.sent_image = sent
        self.edge_image = None
        self.show_image(self.input_label, sent, "input")
        self.edge_label.configure(image="", text="Edges")
        self.status_var.set(self.size_text(sent))

    def size_text(self, sent: Image.Image) -> str:
        text = f"Size sent {sent.width}x{sent.height}"
        if self.source_size and self.source_size != (sent.width, sent.height):
            text += f" (downscaled from {self.source_size[0]}x{self.source_size[1]})"
        return text

    def show_image(self, label: ttk.Label, img: Image.Image, which: str) -> None:
        preview = fit_preview(img.convert("L"), PREVIEW_W, PREVIEW_H)
        photo = ImageTk.PhotoImage(preview)
        if which == "input":
            self.input_photo = photo
        else:
            self.edge_photo = photo
        label.configure(image=photo, text="")

    def read_threshold(self) -> int:
        text = self.threshold_var.get().strip()
        if not text.isascii() or not text.isdigit():
            raise ValueError("threshold must be an integer from 0 to 255")
        try:
            value = int(text)
        except ValueError as exc:
            raise ValueError("threshold must be an integer from 0 to 255") from exc
        return validate_threshold(value)

    def run(self) -> None:
        if self.busy:
            return
        if self.sent_image is None:
            self.status_var.set("Error: open an image first")
            return
        port = self.port_var.get().strip()
        if not port:
            self.status_var.set("Error: choose a serial port")
            return
        try:
            threshold = self.read_threshold()
        except ValueError as exc:
            self.status_var.set(f"Error: {exc}")
            return

        self.busy = True
        self.set_controls(False)
        with self.progress_lock:
            self.progress_bytes = b""
            self.progress_size = (self.sent_image.width, self.sent_image.height)
        self.progress_rows = -1
        self.show_progress()
        img = self.sent_image
        thread = threading.Thread(target=self.worker, args=(port, img, threshold), daemon=True)
        thread.start()

    def note_progress(self, data: bytes) -> None:
        with self.progress_lock:
            self.progress_bytes = data

    def show_progress(self) -> None:
        with self.progress_lock:
            data = self.progress_bytes
            width, height = self.progress_size
        if width < 1 or height < 1:
            return
        edge, rows = partial_edge_image(data, width, height)
        if rows == self.progress_rows:
            return
        self.progress_rows = rows
        self.show_image(self.edge_label, edge, "edge")
        assert self.sent_image is not None
        self.status_var.set(f"{self.size_text(self.sent_image)}  rows {rows}/{height}")

    def worker(self, port: str, img: Image.Image, threshold: int) -> None:
        started = time.time()
        try:
            result = send_frame(port, img, threshold, progress=self.note_progress)
            self.results.put(("ok", (result, img.width, img.height, time.time() - started)))
        except Exception as exc:  # noqa: BLE001
            self.results.put(("error", str(exc)))

    def poll_results(self) -> None:
        try:
            kind, payload = self.results.get_nowait()
        except queue.Empty:
            if self.busy:
                self.show_progress()
            self.root.after(100, self.poll_results)
            return
        self.busy = False
        self.set_controls(True)
        if kind == "error":
            self.edge_image = None
            self.edge_photo = None
            self.edge_label.configure(image="", text="Edges")
            self.status_var.set(f"Error: {payload}")
        else:
            result, width, height, elapsed = payload  # type: ignore[misc]
            edge = Image.frombytes("L", (width, height), result)
            self.edge_image = edge
            self.show_image(self.edge_label, edge, "edge")
            assert self.sent_image is not None
            self.status_var.set(f"{self.size_text(self.sent_image)}  {elapsed:.2f} s")
        self.root.after(100, self.poll_results)

    def save_edges(self) -> None:
        if self.edge_image is None:
            self.status_var.set("Error: run a frame before saving")
            return
        path = filedialog.asksaveasfilename(
            title="Save edges",
            defaultextension=".png",
            initialfile="edges.png",
            filetypes=[("PNG", "*.png"), ("All files", "*.*")],
        )
        if not path:
            return
        try:
            self.edge_image.save(path)
        except Exception as exc:  # noqa: BLE001
            messagebox.showerror("Save edges", str(exc))
            return
        self.status_var.set(self.status_var.get() + f"  saved {path}")


def main() -> None:
    root = tk.Tk()
    SobelGui(root)
    root.mainloop()


if __name__ == "__main__":
    main()
