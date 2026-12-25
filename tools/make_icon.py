#!/usr/bin/env python3
"""Generate the ShionLocal app icon (1024x1024 PNG, no alpha).

Soft white-to-pale-blue gradient, a light-blue ribbon bow with a deep
blue knot, and two small sparkles. Pure Python standard library so it
runs on the CI macOS runner without Pillow.
"""
import math
import struct
import sys
import zlib

S = 1024
px = bytearray(S * S * 3)


def blend(x, y, rgb, a=1.0):
    if 0 <= x < S and 0 <= y < S:
        i = (y * S + x) * 3
        if a >= 1.0:
            px[i], px[i + 1], px[i + 2] = rgb
        else:
            px[i] = int(px[i] * (1 - a) + rgb[0] * a)
            px[i + 1] = int(px[i + 1] * (1 - a) + rgb[1] * a)
            px[i + 2] = int(px[i + 2] * (1 - a) + rgb[2] * a)


def lerp(c1, c2, t):
    return tuple(int(c1[k] + (c2[k] - c1[k]) * t) for k in range(3))


def in_rotated_ellipse(x, y, cx, cy, rx, ry, degrees):
    rad = math.radians(degrees)
    dx, dy = x - cx, y - cy
    lx = dx * math.cos(rad) + dy * math.sin(rad)
    ly = -dx * math.sin(rad) + dy * math.cos(rad)
    return (lx / rx) ** 2 + (ly / ry) ** 2


def in_triangle(x, y, ax, ay, bx, by, cx, cy):
    def sign(x1, y1, x2, y2, x3, y3):
        return (x1 - x3) * (y2 - y3) - (x2 - x3) * (y1 - y3)
    d1 = sign(x, y, ax, ay, bx, by)
    d2 = sign(x, y, bx, by, cx, cy)
    d3 = sign(x, y, cx, cy, ax, ay)
    has_neg = (d1 < 0) or (d2 < 0) or (d3 < 0)
    has_pos = (d1 > 0) or (d2 > 0) or (d3 > 0)
    return not (has_neg and has_pos)


for y in range(S):
    for x in range(S):
        # Background: diagonal white -> pale blue, soft top-left light.
        t = (x * 0.35 + y * 0.65) / S
        rgb = lerp((250, 252, 255), (166, 204, 246), t)
        d = math.hypot(x - 300, y - 220) / S
        rgb = lerp(rgb, (255, 255, 255), max(0.0, 1 - d * 1.6) * 0.35)
        blend(x, y, rgb)

        # Large soft white disc behind the bow.
        dist_center = math.hypot(x - 512, y - 486)
        if dist_center < 318:
            blend(x, y, (255, 255, 255), 0.55)
        if 318 <= dist_center < 326:
            blend(x, y, (41, 97, 173), 0.35)

        # Ribbon tails (behind the loops).
        if in_triangle(x, y, 452, 540, 516, 566, 424, 776):
            blend(x, y, (120, 178, 238))
        if in_triangle(x, y, 572, 540, 508, 566, 600, 776):
            blend(x, y, (120, 178, 238))

        # Bow loops: light blue with a slightly deeper rim.
        for cx, angle in ((356, -24), (668, 24)):
            outer = in_rotated_ellipse(x, y, cx, 466, 218, 126, angle)
            if outer <= 1.0:
                inner = in_rotated_ellipse(x, y, cx, 466, 196, 106, angle)
                if inner <= 1.0:
                    shade = 0.92 + 0.08 * (1 - abs(y - 466) / 160)
                    blend(x, y, tuple(min(255, int(c * shade)) for c in (140, 196, 250)))
                else:
                    blend(x, y, (92, 158, 232))

        # Knot.
        if math.hypot(x - 512, y - 486) < 82:
            blend(x, y, (41, 97, 173))
        if math.hypot(x - 512, y - 486) < 34:
            blend(x, y, (214, 233, 252))

        # Sparkles.
        for sx, sy, r in ((238, 250, 26), (796, 300, 20), (740, 742, 16)):
            if abs(x - sx) + abs(y - sy) < r:
                blend(x, y, (255, 255, 255), 0.9)


def write_png(path):
    raw = bytearray()
    stride = S * 3
    for y in range(S):
        raw.append(0)
        raw.extend(px[y * stride:(y + 1) * stride])

    def chunk(tag, data):
        out = struct.pack(">I", len(data)) + tag + data
        out += struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)
        return out

    png = b"\x89PNG\r\n\x1a\n"
    png += chunk(b"IHDR", struct.pack(">IIBBBBB", S, S, 8, 2, 0, 0, 0))
    png += chunk(b"IDAT", zlib.compress(bytes(raw), 6))
    png += chunk(b"IEND", b"")
    with open(path, "wb") as f:
        f.write(png)


if __name__ == "__main__":
    write_png(sys.argv[1] if len(sys.argv) > 1 else "AppIcon1024.png")
    print("icon written")
