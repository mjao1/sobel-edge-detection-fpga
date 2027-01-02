#!/usr/bin/env python3
"""Desktop GUI that sends an RGB image to the FPGA and shows the Sobel edge map.

The board UART is fixed at 6_000_000 baud. This script uses that rate only.
Images larger than 1280x720 are downscaled to fit, with aspect ratio preserved.
The script never upscales. The FPGA converts RGB to grayscale.
"""

from __future__ import annotations

import errno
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
BAUD = 6_000_000
SYNC_BYTE = 0xA5
PREVIEW_W = 420
PREVIEW_H = 320
PANE_PAD_X = 4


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


def load_rgb(path: str) -> Image.Image:
    img = Image.open(path).convert("RGB")
    if img.width < 1 or img.height < 1:
        raise ValueError("image dimensions must be positive")
    fit_w, fit_h = fit_size(img.width, img.height)
    if (fit_w, fit_h) != (img.width, img.height):
        img = img.resize((fit_w, fit_h))
    return img


def frame_timeout_s(width: int, height: int) -> float:
    nbytes = 6 + 4 * width * height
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
    return load_rgb(path)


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


BAUD_SETUP_ERROR = (
    "pyserial can't set 6,000,000 baud. "
    "Install pyserial from git with "
    "`pip install git+https://github.com/pyserial/pyserial` "
    "until a release includes the fix from pyserial PR #808."
)


def _errno_of(exc: BaseException) -> int | None:
    value = getattr(exc, "errno", None)
    if isinstance(value, int):
        return value
    if exc.args and isinstance(exc.args[0], int):
        return exc.args[0]
    return None


def is_custom_baud_failure(exc: BaseException) -> bool:
    seen: set[int] = set()
    current: BaseException | None = exc
    while current is not None and id(current) not in seen:
        seen.add(id(current))
        if _errno_of(current) == errno.EINVAL:
            text = str(current).lower()
            if (
                current.__class__.__name__ == "error"
                or "baud" in text
                or "configure port" in text
                or "invalid argument" in text
            ):
                return True
        text = str(current).lower()
        if "custom baud" in text and (
            "invalid argument" in text or "errno 22" in text or "[errno 22]" in text
        ):
            return True
        current = current.__cause__ or current.__context__
    return False


def open_serial(port: str) -> serial.Serial:
    try:
        return serial.Serial(port, baudrate=BAUD, timeout=0.05)
    except Exception as exc:
        if is_custom_baud_failure(exc):
            raise RuntimeError(BAUD_SETUP_ERROR) from exc
        raise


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

    with open_serial(port) as ser:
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


def pane_size_for(img: Image.Image | None) -> tuple[int, int]:
    if img is None:
        return PREVIEW_W, PREVIEW_H
    if img.width < 1 or img.height < 1:
        return 1, 1
    scale = min(PREVIEW_W / img.width, PREVIEW_H / img.height, 1.0)
    return max(1, int(img.width * scale)), max(1, int(img.height * scale))


def pane_image(img: Image.Image, size: tuple[int, int]) -> Image.Image:
    pane_w, pane_h = size
    shown = img if img.mode in ("L", "RGB") else img.convert("L")
    if shown.size != size:
        scale = min(pane_w / shown.width, pane_h / shown.height, 1.0)
        fit = (max(1, int(shown.width * scale)), max(1, int(shown.height * scale)))
        shown = shown if fit == shown.size else shown.resize(fit)
    if shown.size == size:
        return shown
    fill = 0 if shown.mode == "L" else (0, 0, 0)
    canvas = Image.new(shown.mode, size, fill)
    canvas.paste(shown, ((pane_w - shown.width) // 2, (pane_h - shown.height) // 2))
    return canvas


class SobelGui:
    def __init__(self, root: tk.Tk) -> None:
        self.root = root
        self.root.title("Sobel host")
        self.root.resizable(False, False)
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
        self.progress_image: Image.Image | None = None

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
        views.pack()
        self.input_label = tk.Label(views, bg="black", bd=0, highlightthickness=0)
        self.input_label.pack(side=tk.LEFT, padx=PANE_PAD_X)
        self.edge_label = tk.Label(views, bg="black", bd=0, highlightthickness=0)
        self.edge_label.pack(side=tk.LEFT, padx=PANE_PAD_X)

        self.status_var = tk.StringVar(value="")
        self.status_label = ttk.Label(root, textvariable=self.status_var, padding=8)

        self.refresh_ports()
        self.refresh_previews()
        self.root.after_idle(self.snap_window)
        self.root.after(100, self.poll_results)

    def set_controls(self, enabled: bool) -> None:
        state = tk.NORMAL if enabled else tk.DISABLED
        for widget in (
            self.open_button,
            self.refresh_button,
            self.threshold_box,
            self.run_button,
            self.save_button,
        ):
            widget.configure(state=state)
        self.port_box.configure(state="readonly" if enabled else tk.DISABLED)

    def set_status(self, text: str) -> None:
        self.status_var.set(text)
        if text:
            self.status_label.pack(fill=tk.X)
        else:
            self.status_label.pack_forget()
        self.snap_window()

    def snap_window(self) -> None:
        self.root.update_idletasks()
        self.root.geometry(f"{self.root.winfo_reqwidth()}x{self.root.winfo_reqheight()}")

    def refresh_ports(self) -> None:
        ports = list_serial_ports()
        self.port_box["values"] = ports
        if ports and self.port_var.get() not in ports:
            self.port_var.set(ports[0])
        if not ports:
            self.port_var.set("")

    def refresh_previews(self) -> None:
        size = pane_size_for(self.sent_image)
        if self.sent_image is None:
            blank = Image.new("L", size, 0)
            self.show_image(self.input_label, blank, "input")
            self.show_image(self.edge_label, blank, "edge")
            return
        self.show_image(self.input_label, self.sent_image, "input")
        edge = self.progress_image if self.progress_image is not None else self.edge_image
        self.show_image(
            self.edge_label, edge if edge is not None else Image.new("L", size, 0), "edge"
        )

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
            self.set_status(f"Error: {exc}")
            return
        self.sent_image = sent
        self.edge_image = None
        self.progress_image = None
        self.refresh_previews()
        self.set_status(self.size_text(sent))

    def size_text(self, sent: Image.Image) -> str:
        text = f"Size sent {sent.width}x{sent.height}"
        if self.source_size and self.source_size != (sent.width, sent.height):
            text += f" (downscaled from {self.source_size[0]}x{self.source_size[1]})"
        return text

    def show_image(self, label: tk.Label, img: Image.Image, which: str) -> None:
        photo = ImageTk.PhotoImage(pane_image(img, pane_size_for(self.sent_image)))
        if which == "input":
            self.input_photo = photo
        else:
            self.edge_photo = photo
        label.configure(image=photo)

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
            self.set_status("Error: open an image first")
            return
        port = self.port_var.get().strip()
        if not port:
            self.set_status("Error: choose a serial port")
            return
        try:
            threshold = self.read_threshold()
        except ValueError as exc:
            self.set_status(f"Error: {exc}")
            return

        self.busy = True
        self.set_controls(False)
        with self.progress_lock:
            self.progress_bytes = b""
            self.progress_size = (self.sent_image.width, self.sent_image.height)
        self.progress_rows = -1
        self.progress_image = None
        self.show_progress()
        thread = threading.Thread(
            target=self.worker, args=(port, self.sent_image, threshold), daemon=True
        )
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
        self.progress_image = edge
        self.show_image(self.edge_label, edge, "edge")
        assert self.sent_image is not None
        self.set_status(f"{self.size_text(self.sent_image)}  rows {rows}/{height}")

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
            self.progress_image = None
            self.refresh_previews()
            self.set_status(f"Error: {payload}")
        else:
            result, width, height, elapsed = payload  # type: ignore[misc]
            edge = Image.frombytes("L", (width, height), result)
            self.edge_image = edge
            self.progress_image = None
            self.show_image(self.edge_label, edge, "edge")
            assert self.sent_image is not None
            self.set_status(f"{self.size_text(self.sent_image)}  {elapsed:.2f} s")
        self.root.after(100, self.poll_results)

    def save_edges(self) -> None:
        if self.edge_image is None:
            self.set_status("Error: run a frame before saving")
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
        self.set_status(self.status_var.get() + f"  saved {path}")


def main() -> None:
    root = tk.Tk()
    SobelGui(root)
    root.mainloop()


if __name__ == "__main__":
    main()
