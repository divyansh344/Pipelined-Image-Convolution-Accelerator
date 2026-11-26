#!/usr/bin/env python3
"""
Golden reference for tb_image_processing.v  (standard library only)

Computes the Sobel images exactly the way the RTL + testbench do and compares
them byte-for-byte with the BMPs produced by the behavioural simulation.

  * Gx kernel             Gy kernel          (window row 0 = newest streamed row,
      -1  0 +1             -1 -2 -1           column 0 = left-most / oldest pixel)
      -2  0 +2              0  0  0
      -1  0 +1             +1 +2 +1
  * vertical   = min(|Gx|, 255)
  * horizontal = min(|Gy|, 255)
  * combined   = min(|Gx| + |Gy|, 255)
  * 1-pixel image border = 0

Usage:
  python sim/scripts/sobel_reference.py --input sim/input/lena_gray.bmp \
                                        --outdir <folder with output_*.bmp>
  python sim/scripts/sobel_reference.py --input sim/input/lena_gray.bmp \
                                        --write-ref ref_out/
"""
import argparse
import os
import struct
import sys

GX = [-1, 0, 1, -2, 0, 2, -1, 0, 1]
GY = [-1, -2, -1, 0, 0, 0, 1, 2, 1]
NAMES = ("output_vertical.bmp", "output_horizontal.bmp", "output_combined.bmp")


def read_bmp(path):
    data = open(path, "rb").read()
    if data[:2] != b"BM":
        sys.exit(f"{path}: not a BMP file")
    offset = struct.unpack_from("<I", data, 10)[0]
    width, height = struct.unpack_from("<ii", data, 18)
    bpp = struct.unpack_from("<H", data, 28)[0]
    if bpp != 8:
        sys.exit(f"{path}: expected 8-bit grayscale, got {bpp} bpp")
    stride = (width + 3) & ~3
    height = abs(height)
    pixels = []
    for r in range(height):          # stored (bottom-up) order = streaming order
        start = offset + r * stride
        pixels.append(list(data[start:start + width]))
    return data[:offset], width, height, pixels


def sobel(width, height, p):
    v = [[0] * width for _ in range(height)]
    h = [[0] * width for _ in range(height)]
    c = [[0] * width for _ in range(height)]
    for r in range(1, height - 1):
        for col in range(1, width - 1):
            gx = gy = 0
            for y in range(3):           # y = 0 -> newest row = r + 1
                row = p[r + 1 - y]
                for x in range(3):       # x = 0 -> oldest column = col - 1
                    pix = row[col - 1 + x]
                    gx += GX[y * 3 + x] * pix
                    gy += GY[y * 3 + x] * pix
            ax, ay = abs(gx), abs(gy)
            v[r][col] = min(ax, 255)
            h[r][col] = min(ay, 255)
            c[r][col] = min(ax + ay, 255)
    return v, h, c


def to_bytes(img):
    return b"".join(bytes(row) for row in img)


def main():
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--input", required=True, help="input 8-bit grayscale BMP")
    ap.add_argument("--outdir", help="folder containing the simulation output BMPs")
    ap.add_argument("--write-ref", help="also write the reference BMPs to this folder")
    args = ap.parse_args()

    header, w, h, pix = read_bmp(args.input)
    if (w % 4) != 0:
        sys.exit("width must be a multiple of 4 (no row padding) to match the testbench")
    refs = [to_bytes(img) for img in sobel(w, h, pix)]
    print(f"Input: {args.input}  ({w} x {h})")

    if args.write_ref:
        os.makedirs(args.write_ref, exist_ok=True)
        for name, ref in zip(NAMES, refs):
            with open(os.path.join(args.write_ref, name), "wb") as f:
                f.write(header + ref)
        print(f"Reference images written to {args.write_ref}")

    if args.outdir:
        all_ok = True
        for name, ref in zip(NAMES, refs):
            path = os.path.join(args.outdir, name)
            if not os.path.exists(path):
                print(f"  {name:24s} MISSING")
                all_ok = False
                continue
            sim = open(path, "rb").read()[len(header):len(header) + w * h]
            diff = sum(1 for a, b in zip(sim, ref) if a != b) + abs(len(sim) - len(ref))
            match = 100.0 * (len(ref) - diff) / len(ref)
            print(f"  {name:24s} {match:8.4f}% match  ({diff} differing pixels)")
            all_ok &= (diff == 0)
        print("RESULT:", "PASS - bit exact" if all_ok else "FAIL")
        sys.exit(0 if all_ok else 1)


if __name__ == "__main__":
    main()
