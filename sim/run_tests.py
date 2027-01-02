#!/usr/bin/env python3
"""Generate golden frames, run Icarus UART sims, fail on mismatch."""

from __future__ import annotations

import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SIM = ROOT / "sim"
OUT = SIM / "out"
sys.path.insert(0, str(SIM))

from sobel_golden import pack_header, rgb_to_gray, sobel_rgb_map  # noqa: E402


def write_mem(path: Path, data: bytes) -> None:
    path.write_text("".join(f"{b:02X}\n" for b in data), encoding="ascii")


def gray_to_rgb(pixels: bytes) -> bytes:
    rgb = bytearray(len(pixels) * 3)
    for i, pix in enumerate(pixels):
        rgb[3 * i] = pix
        rgb[3 * i + 1] = pix
        rgb[3 * i + 2] = pix
    return bytes(rgb)


def make_image(width: int, height: int, seed: int) -> bytes:
    pix = bytearray(width * height)
    for y in range(height):
        for x in range(width):
            pix[y * width + x] = (x * 17 + y * 31 + seed * 13 + ((x ^ y) * 7)) & 0xFF
    return gray_to_rgb(bytes(pix))


def make_mixed(width: int, height: int) -> bytes:
    pix = bytearray(width * height)
    for y in range(height):
        for x in range(width):
            pix[y * width + x] = 20 if x < width // 2 else 200
    return gray_to_rgb(bytes(pix))


def make_color(width: int, height: int) -> bytes:
    rgb = bytearray(width * height * 3)
    for y in range(height):
        for x in range(width):
            i = 3 * (y * width + x)
            rgb[i] = (x * 13 + y * 7) & 0xFF
            rgb[i + 1] = (x * 3 + y * 29) & 0xFF
            rgb[i + 2] = (x * 19 + y * 5 + 40) & 0xFF
    return bytes(rgb)


def make_threshold_equal() -> tuple[bytes, int, int, int]:
    # Interior mag equals 40, so mag > threshold is false and the pixel stays 0.
    width, height, threshold = 5, 5, 40
    pix = bytearray([10] * (width * height))
    # Center window: left column 10, right column 20. |Gx|=40, |Gy|=0, mag=40.
    for y in range(height):
        pix[y * width + 3] = 20
        pix[y * width + 4] = 20
    return gray_to_rgb(bytes(pix)), width, height, threshold


def sim_failed(proc: subprocess.CompletedProcess[str]) -> bool:
    text = f"{proc.stdout}\n{proc.stderr}".upper()
    return proc.returncode != 0 or "FAIL" in text or "ERROR" in text or "FATAL" in text


def run_case(width: int, height: int, threshold: int, img: bytes, tag: str, reject: int = 0) -> None:
    OUT.mkdir(parents=True, exist_ok=True)
    exp = sobel_rgb_map(img, width, height, threshold)
    img_path = OUT / f"img_{tag}.mem"
    exp_path = OUT / f"exp_{tag}.mem"
    write_mem(img_path, img)
    write_mem(exp_path, exp)

    cmd = [
        "vvp",
        str(OUT / "tb_fpga_top.vvp"),
        f"+WIDTH={width}",
        f"+HEIGHT={height}",
        f"+THRESH={threshold}",
        f"+IMG={img_path}",
        f"+EXP={exp_path}",
        f"+REJECT={reject}",
    ]
    print(" ".join(cmd), flush=True)
    proc = subprocess.run(cmd, cwd=ROOT, text=True, capture_output=True)
    sys.stdout.write(proc.stdout)
    sys.stderr.write(proc.stderr)
    if sim_failed(proc) or "Mismatches: 0" not in proc.stdout:
        raise SystemExit(f"case {tag} failed")
    print(f"PASS {tag} bytes={width * height}", flush=True)


def compile_tb(tb: Path, out: Path) -> None:
    rtl = sorted((ROOT / "rtl").glob("*.sv"))
    cmd = ["iverilog", "-g2012", "-o", str(out), str(tb), *[str(p) for p in rtl]]
    print(" ".join(cmd), flush=True)
    proc = subprocess.run(cmd, cwd=ROOT, text=True, capture_output=True)
    sys.stdout.write(proc.stdout)
    sys.stderr.write(proc.stderr)
    if proc.returncode != 0:
        raise SystemExit(f"compile failed for {tb.name}")


def full_frame_image() -> bytes:
    width, height = 1280, 720
    pix = bytearray(width * height)
    for i in range(width * height):
        pix[i] = 20 if (i % width) < (width // 2) else 200
    return gray_to_rgb(bytes(pix))


def run_full_frame() -> None:
    img = full_frame_image()
    exp = sobel_rgb_map(img, 1280, 720, 40)
    write_mem(OUT / "exp_1280x720.mem", exp)
    vvp = OUT / "tb_full_frame.vvp"
    compile_tb(SIM / "tb_full_frame.sv", vvp)
    proc = subprocess.run(["vvp", str(vvp)], cwd=ROOT, text=True, capture_output=True)
    sys.stdout.write(proc.stdout)
    sys.stderr.write(proc.stderr)
    if sim_failed(proc) or "Mismatches: 0" not in proc.stdout or "PASS: full frame" not in proc.stdout:
        raise SystemExit("full frame failed")


def main() -> int:
    OUT.mkdir(parents=True, exist_ok=True)
    hdr = pack_header(17, 9, 40)
    if hdr != bytes([0xA5, 17, 0, 9, 0, 40]):
        raise SystemExit("pack_header mismatch")
    if rgb_to_gray(bytes([0, 0, 0, 255, 255, 255, 255, 0, 0, 0, 255, 0, 0, 0, 255])) != bytes(
        [0, 255, 76, 149, 28]
    ):
        raise SystemExit("rgb_to_gray extremes mismatch")

    compile_tb(SIM / "tb_fpga_top.sv", OUT / "tb_fpga_top.vvp")

    run_case(17, 9, 40, make_mixed(17, 9), "17x9_mixed_t40")
    run_case(1024, 4, 80, make_image(1024, 4, 2), "1024x4_t80")
    run_case(8, 8, 128, make_image(8, 8, 3), "8x8_reject_then_valid", reject=1)
    run_case(1280, 4, 80, make_image(1280, 4, 9), "1280x4_t80")
    run_case(8, 720, 50, make_image(8, 720, 10), "8x720_t50")
    run_case(1, 1, 10, make_image(1, 1, 4), "1x1_t10")
    run_case(2, 2, 10, make_image(2, 2, 5), "2x2_t10")
    run_case(1, 4, 10, make_image(1, 4, 6), "1x4_t10")
    run_case(4, 1, 10, make_image(4, 1, 7), "4x1_t10")
    run_case(4, 300, 60, make_mixed(4, 300), "4x300_mixed_t60")
    run_case(17, 9, 40, make_color(17, 9), "17x9_color_t40")
    eq_img, eq_w, eq_h, eq_t = make_threshold_equal()
    eq = sobel_rgb_map(eq_img, eq_w, eq_h, eq_t)
    if eq[2 * eq_w + 2] != 0x00:
        raise SystemExit("threshold equality golden is not 0")
    if sobel_rgb_map(eq_img, eq_w, eq_h, eq_t - 1)[2 * eq_w + 2] != 0xFF:
        raise SystemExit("threshold equality golden does not flip below mag")
    run_case(eq_w, eq_h, eq_t, eq_img, "5x5_thresh_eq")

    run_full_frame()
    proto_pix = gray_to_rgb(bytes(20 if (i % 8) < 4 else 200 for i in range(64)))
    write_mem(OUT / "proto_exp.mem", sobel_rgb_map(proto_pix, 8, 8, 40))
    proto = OUT / "tb_proto.vvp"
    compile_tb(SIM / "tb_proto.sv", proto)
    proc = subprocess.run(["vvp", str(proto)], cwd=ROOT, text=True, capture_output=True)
    sys.stdout.write(proc.stdout)
    sys.stderr.write(proc.stderr)
    if sim_failed(proc) or "PASS proto" not in proc.stdout:
        raise SystemExit("protocol tests failed")
    wrap = OUT / "tb_fifo_wrap.vvp"
    compile_tb(SIM / "tb_fifo_wrap.sv", wrap)
    proc = subprocess.run(["vvp", str(wrap)], cwd=ROOT, text=True, capture_output=True)
    sys.stdout.write(proc.stdout)
    sys.stderr.write(proc.stderr)
    if sim_failed(proc) or "PASS fifo wrap" not in proc.stdout:
        raise SystemExit("fifo wrap test failed")

    short_img = make_mixed(1280, 8)
    write_mem(OUT / "exp_1280x8.mem", sobel_rgb_map(short_img, 1280, 8, 40))
    short = OUT / "tb_serial_short.vvp"
    compile_tb(SIM / "tb_serial_short.sv", short)
    proc = subprocess.run(["vvp", str(short)], cwd=ROOT, text=True, capture_output=True)
    sys.stdout.write(proc.stdout)
    sys.stderr.write(proc.stderr)
    if sim_failed(proc) or "PASS: serial short frame" not in proc.stdout:
        raise SystemExit("serial short frame failed")

    serial_wh = OUT / "tb_serial_wh.vvp"
    compile_tb(SIM / "tb_serial_wh.sv", serial_wh)
    for width, height in ((3, 5), (4, 6), (5, 8)):
        img = make_color(width, height)
        tag = f"{width}x{height}"
        write_mem(OUT / f"img_{tag}.mem", img)
        write_mem(OUT / f"exp_{tag}.mem", sobel_rgb_map(img, width, height, 40))
        proc = subprocess.run(
            [
                "vvp",
                str(serial_wh),
                f"+WIDTH={width}",
                f"+HEIGHT={height}",
                "+THRESH=40",
                f"+IMG={OUT / f'img_{tag}.mem'}",
                f"+EXP={OUT / f'exp_{tag}.mem'}",
            ],
            cwd=ROOT,
            text=True,
            capture_output=True,
        )
        sys.stdout.write(proc.stdout)
        sys.stderr.write(proc.stderr)
        if sim_failed(proc) or f"PASS: serial {width}x{height}" not in proc.stdout:
            raise SystemExit(f"serial {tag} failed")
    unit = OUT / "tb_rgb_units.vvp"
    compile_tb(SIM / "tb_rgb_units.sv", unit)
    proc = subprocess.run(["vvp", str(unit)], cwd=ROOT, text=True, capture_output=True)
    sys.stdout.write(proc.stdout)
    sys.stderr.write(proc.stderr)
    if sim_failed(proc) or "PASS rgb units" not in proc.stdout:
        raise SystemExit("rgb unit tests failed")
    print("ALL PASS", flush=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
