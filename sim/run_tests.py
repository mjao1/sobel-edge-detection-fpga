#!/usr/bin/env python3
"""Generate golden frames, run Icarus UART sims, fail on mismatch."""

from __future__ import annotations

import os
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SIM = ROOT / "sim"
OUT = SIM / "out"
sys.path.insert(0, str(SIM))

from sobel_golden import sobel_edge_map  # noqa: E402


def write_mem(path: Path, data: bytes) -> None:
    path.write_text("".join(f"{b:02X}\n" for b in data), encoding="ascii")


def make_image(width: int, height: int, seed: int) -> bytes:
    pix = bytearray(width * height)
    for y in range(height):
        for x in range(width):
            pix[y * width + x] = (x * 17 + y * 31 + seed * 13 + ((x ^ y) * 7)) & 0xFF
            if 2 <= x < width - 2 and 2 <= y < height - 2 and ((x + y + seed) % 5 == 0):
                pix[y * width + x] = 255 if ((x * y + seed) & 1) else 0
    return bytes(pix)


def run_case(width: int, height: int, threshold: int, seed: int) -> None:
    OUT.mkdir(parents=True, exist_ok=True)
    img = make_image(width, height, seed)
    exp = sobel_edge_map(img, width, height, threshold)
    img_path = OUT / f"img_{width}x{height}_t{threshold}.mem"
    exp_path = OUT / f"exp_{width}x{height}_t{threshold}.mem"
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
    ]
    print(" ".join(cmd), flush=True)
    proc = subprocess.run(cmd, cwd=ROOT, text=True, capture_output=True)
    sys.stdout.write(proc.stdout)
    sys.stderr.write(proc.stderr)
    if proc.returncode != 0 or "Mismatches: 0" not in proc.stdout or "FAIL" in proc.stdout:
        raise SystemExit(f"case {width}x{height} thresh={threshold} failed")
    print(f"PASS {width}x{height} thresh={threshold} bytes={width * height}", flush=True)


def main() -> int:
    OUT.mkdir(parents=True, exist_ok=True)
    rtl = sorted((ROOT / "rtl").glob("*.sv"))
    compile_cmd = [
        "iverilog",
        "-g2012",
        "-o",
        str(OUT / "tb_fpga_top.vvp"),
        str(SIM / "tb_fpga_top.sv"),
        *[str(p) for p in rtl],
    ]
    print(" ".join(compile_cmd), flush=True)
    subprocess.run(compile_cmd, cwd=ROOT, check=True)

    # Non-square, non-default threshold.
    run_case(17, 9, 40, seed=1)
    # Max width, short height.
    run_case(1024, 4, 80, seed=2)
    # Small square with default-ish threshold.
    run_case(8, 8, 128, seed=3)
    print("ALL PASS", flush=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
