#!/usr/bin/env python3
"""做一段會循環的動畫（旋轉的甜甜圈），存成放進 SDRAM 的檔案，給 sw/tests/os_multitask/movie.lisp 播。

檔案格式（32 位元小端的字）：
  第 0 個字      0x564F4D53（檔案開頭的位元組是 "SMOV"）
  第 1 個字      幾張
  第 2、3 個字   0
  第 4 個字開始  一張 2,400 個字，和 frame buffer 的內容一樣（8 個像素一個字，最左邊在最高 4 bit）
"""
import math
import random
import struct
import sys
from concurrent.futures import ProcessPoolExecutor

W, H, FRAMES = 160, 120, 150
RAMP = [1, 1, 9, 9, 11, 15]             # 暗到亮：深藍、亮藍、青、白
BAYER = [[0, 8, 2, 10], [12, 4, 14, 6], [3, 11, 1, 9], [15, 7, 13, 5]]
R, r = 1.0, 0.45                        # 大圈、小圈的半徑

rng = random.Random(1)
STARS = [(rng.randrange(W), rng.randrange(H), rng.choice((7, 8, 8, 15))) for _ in range(70)]


def frame(n):
    # 兩個軸轉的都是整數圈，最後一張接得回第一張
    a, b = 2 * math.pi * n / FRAMES, 4 * math.pi * n / FRAMES
    ca, sa, cb, sb = math.cos(a), math.sin(a), math.cos(b), math.sin(b)
    pixels = [[0] * W for _ in range(H)]
    for x, y, c in STARS:
        pixels[y][(x - n * W // FRAMES) % W] = c
    depth = [[0.0] * W for _ in range(H)]

    def turn(x, y, z):
        y, z = y * ca - z * sa, y * sa + z * ca
        return x * cb - y * sb, x * sb + y * cb, z

    for i in range(420):
        u = 2 * math.pi * i / 420
        cu, su = math.cos(u), math.sin(u)
        for j in range(170):
            v = 2 * math.pi * j / 170
            cv, sv = math.cos(v), math.sin(v)
            x, y, z = turn((R + r * cv) * cu, r * sv, (R + r * cv) * su)
            near = 1 / (z + 3.6)
            px, py = int(80 + 125 * x * near), int(60 - 125 * y * near)
            if not (0 <= px < W and 0 <= py < H) or near <= depth[py][px]:
                continue
            depth[py][px] = near
            nx, ny, nz = turn(cv * cu, sv, cv * su)
            light = max(0.0, 0.45 * nx + 0.6 * ny - 0.66 * nz)
            level = light * (len(RAMP) - 1) + BAYER[py % 4][px % 4] / 16
            pixels[py][px] = RAMP[min(int(level), len(RAMP) - 1)]
    words = []
    for row in pixels:
        for x in range(0, W, 8):
            words.append(int("".join(f"{c:x}" for c in row[x:x + 8]), 16))
    return struct.pack("<2400I", *words)


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit("usage: make_torus_movie.py <output file>")
    with ProcessPoolExecutor(8) as pool:
        frames = list(pool.map(frame, range(FRAMES)))
    with open(sys.argv[1], "wb") as f:
        f.write(b"SMOV" + struct.pack("<3I", FRAMES, 0, 0) + b"".join(frames))
