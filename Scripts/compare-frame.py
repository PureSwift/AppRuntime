#!/usr/bin/env python3
"""Compares a frame a test host drew, a binary PPM (P6), with a reference
PNG, as Scripts/test-gl-mesa.sh does with ExampleSprites' frames.

Two software renderers, or one on two architectures, may round a few
pixels differently, so a pixel matches when no channel is more than
--tolerance apart, and the frame matches when at most --differing of its
pixels don't. With --update, the PNG is written from the frame instead.

Usage: compare-frame.py FRAME.ppm REFERENCE.png [--update]
           [--tolerance 8] [--differing 0.005]

Only the standard library: the PNG is 8-bit RGB, written here, or any
8-bit RGB or RGBA PNG without interlacing.
"""
import argparse
import struct
import sys
import zlib


def read_ppm(path):
    with open(path, "rb") as file:
        data = file.read()
    fields = []
    index = 0
    while len(fields) < 4:
        while data[index:index + 1].isspace():
            index += 1
        if data[index:index + 1] == b"#":
            index = data.index(b"\n", index)
            continue
        end = index
        while not data[end:end + 1].isspace():
            end += 1
        fields.append(data[index:end])
        index = end
    if fields[0] != b"P6" or fields[3] != b"255":
        sys.exit(f"error: {path} isn't an 8-bit binary PPM")
    width, height = int(fields[1]), int(fields[2])
    pixels = data[index + 1:index + 1 + width * height * 3]
    if len(pixels) != width * height * 3:
        sys.exit(f"error: {path} ends early")
    return width, height, pixels


def write_png(path, width, height, pixels):
    rows = b"".join(b"\0" + pixels[y * width * 3:(y + 1) * width * 3] for y in range(height))

    def chunk(kind, body):
        return struct.pack(">I", len(body)) + kind + body + struct.pack(">I", zlib.crc32(kind + body))

    with open(path, "wb") as file:
        file.write(b"\x89PNG\r\n\x1a\n"
                   + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
                   + chunk(b"IDAT", zlib.compress(rows, 9))
                   + chunk(b"IEND", b""))


def read_png(path):
    with open(path, "rb") as file:
        data = file.read()
    if data[:8] != b"\x89PNG\r\n\x1a\n":
        sys.exit(f"error: {path} isn't a PNG")
    index, compressed = 8, b""
    width = height = channels = None
    while index < len(data):
        length, = struct.unpack(">I", data[index:index + 4])
        kind, body = data[index + 4:index + 8], data[index + 8:index + 8 + length]
        index += 12 + length
        if kind == b"IHDR":
            width, height, depth, color, _, _, interlace = struct.unpack(">IIBBBBB", body)
            if depth != 8 or color not in (2, 6) or interlace:
                sys.exit(f"error: {path} isn't an 8-bit RGB or RGBA PNG without interlacing")
            channels = 3 if color == 2 else 4
        elif kind == b"IDAT":
            compressed += body
    raw = zlib.decompress(compressed)
    stride = width * channels
    previous = bytearray(stride)
    pixels = bytearray()
    for y in range(height):
        start = y * (stride + 1)
        kind, row = raw[start], bytearray(raw[start + 1:start + 1 + stride])
        for x in range(stride):
            left = row[x - channels] if x >= channels else 0
            up, corner = previous[x], previous[x - channels] if x >= channels else 0
            if kind == 1:
                row[x] = (row[x] + left) & 255
            elif kind == 2:
                row[x] = (row[x] + up) & 255
            elif kind == 3:
                row[x] = (row[x] + (left + up) // 2) & 255
            elif kind == 4:
                estimate = left + up - corner
                a, b, c = abs(estimate - left), abs(estimate - up), abs(estimate - corner)
                row[x] = (row[x] + (left if a <= b and a <= c else up if b <= c else corner)) & 255
        previous = row
        for x in range(width):
            pixels += row[x * channels:x * channels + 3]
    return width, height, bytes(pixels)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("frame")
    parser.add_argument("reference")
    parser.add_argument("--update", action="store_true", help="write the reference from the frame")
    parser.add_argument("--tolerance", type=int, default=8, help="most a channel may differ")
    parser.add_argument("--differing", type=float, default=0.005, help="share of pixels that may differ")
    options = parser.parse_args()

    width, height, frame = read_ppm(options.frame)
    if options.update:
        write_png(options.reference, width, height, frame)
        print(f"ok: wrote {options.reference}")
        return
    reference_width, reference_height, reference = read_png(options.reference)
    if (width, height) != (reference_width, reference_height):
        sys.exit(f"FAIL {options.frame} is {width}x{height}, {options.reference} {reference_width}x{reference_height}")
    differing = sum(
        1 for i in range(0, len(frame), 3)
        if max(abs(frame[i + c] - reference[i + c]) for c in range(3)) > options.tolerance
    )
    allowed = int(width * height * options.differing)
    if differing > allowed:
        sys.exit(f"FAIL {differing} pixels differ from {options.reference}, more than {allowed}")
    print(f"ok: {options.frame} matches {options.reference} ({differing} pixels differ)")


if __name__ == "__main__":
    main()
