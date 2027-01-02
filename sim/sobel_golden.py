#!/usr/bin/env python3
"""Golden RGB-to-gray and Sobel model matching the FPGA."""

from __future__ import annotations


def rgb_to_gray(rgb: bytes) -> bytes:
    if len(rgb) % 3 != 0:
        raise ValueError(f"rgb length {len(rgb)} is not a multiple of 3")
    gray = bytearray(len(rgb) // 3)
    for i in range(0, len(rgb), 3):
        gray[i // 3] = (77 * rgb[i] + 150 * rgb[i + 1] + 29 * rgb[i + 2]) >> 8
    return bytes(gray)


def sobel_edge_map(pixels: bytes, width: int, height: int, threshold: int) -> bytes:
    if width < 1 or height < 1:
        raise ValueError("width and height must be nonzero")
    if len(pixels) != width * height:
        raise ValueError(f"expected {width * height} pixels, got {len(pixels)}")

    out = bytearray(width * height)
    for y in range(height):
        for x in range(width):
            if x == 0 or y == 0 or x == width - 1 or y == height - 1:
                out[y * width + x] = 0x00
                continue
            p11 = pixels[(y - 1) * width + (x - 1)]
            p12 = pixels[(y - 1) * width + x]
            p13 = pixels[(y - 1) * width + (x + 1)]
            p21 = pixels[y * width + (x - 1)]
            p23 = pixels[y * width + (x + 1)]
            p31 = pixels[(y + 1) * width + (x - 1)]
            p32 = pixels[(y + 1) * width + x]
            p33 = pixels[(y + 1) * width + (x + 1)]
            gx = (p13 + 2 * p23 + p33) - (p11 + 2 * p21 + p31)
            gy = (p31 + 2 * p32 + p33) - (p11 + 2 * p12 + p13)
            mag = abs(gx) + abs(gy)
            out[y * width + x] = 0xFF if mag > threshold else 0x00
    return bytes(out)


def sobel_rgb_map(rgb: bytes, width: int, height: int, threshold: int) -> bytes:
    if len(rgb) != width * height * 3:
        raise ValueError(f"expected {width * height * 3} rgb bytes, got {len(rgb)}")
    return sobel_edge_map(rgb_to_gray(rgb), width, height, threshold)


def pack_header(width: int, height: int, threshold: int) -> bytes:
    return bytes(
        [
            0xA5,
            width & 0xFF,
            (width >> 8) & 0xFF,
            height & 0xFF,
            (height >> 8) & 0xFF,
            threshold & 0xFF,
        ]
    )
