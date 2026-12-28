#!/usr/bin/env python3
"""把 Padoru 的影片轉成放進 SDRAM 的檔案，給 task 3 播。需要 ffmpeg，不需要別的套件。

  python3 scripts/make_padoru.py <影片> build/sdram/padoru.bin

檔案格式和播放程式都和 Bad Apple 一樣，見 make_badapple.py。不一樣的只有畫面：
  - 用調色盤的 16 色，不是灰階。每個像素挑 RGB 距離最近的顏色，先加上 4×4 的固定網點，
    中間的顏色才看得出來。網點的位置不動，所以沒變的地方每張都一樣，檔案才小。
    飽和度先調高，不然頭髮會變成灰色。
  - 影片是 16:9，左右裁掉，填滿 4:3 的畫面，人物比較大。
  - 每秒 15 張，不是 30 張，不然會拖慢 Bad Apple。原因和數字見 sw/padoru/README.md。
"""
import argparse
import subprocess
import sys
from concurrent.futures import ProcessPoolExecutor

import make_badapple
from make_badapple import H, W

SDRAM_AT = 0x3000000        # 放在 SDRAM 的第幾個 byte（48 MB）：前面是 Bad Apple 和 TinyLM
SDRAM_BYTES = make_badapple.SDRAM_BYTES - SDRAM_AT

# rtl/display/palette.v，每個分量 4 bit
PALETTE = [0x000, 0x00A, 0x0A0, 0x0AA, 0xA00, 0xA0A, 0xA50, 0xAAA,
           0x555, 0x55F, 0x5F5, 0x5FF, 0xF55, 0xF5F, 0xFF5, 0xFFF]
RGB = [((c >> 8) * 17, (c >> 4 & 15) * 17, (c & 15) * 17) for c in PALETTE]
BAYER = [[0, 8, 2, 10], [12, 4, 14, 6], [3, 11, 1, 9], [15, 7, 13, 5]]
FPS = 15
SPREAD = 48                 # 網點最多讓亮度差多少


def nearest(r, g, b):
    return min(range(16), key=lambda i: (RGB[i][0] - r) ** 2 + (RGB[i][1] - g) ** 2 + (RGB[i][2] - b) ** 2)


def dither_table(level):
    """網點的第 level 階：每個分量取 5 bit，查出顏色編號的十六進位字元。"""
    add = (level + 0.5) / 16 * SPREAD - SPREAD / 2
    v = [i * 255 / 31 + add for i in range(32)]
    return bytes(b"0123456789abcdef"[nearest(r, g, b)] for r in v for g in v for b in v)


def convert(job):
    """job = (一張 rgb24 的畫面, 16 個查表)；回傳 9,600 個 byte，一個像素 4 bit。"""
    rgb, tables = job
    out = bytearray()
    for y in range(H):
        row = rgb[y * W * 3:(y + 1) * W * 3]
        use = [tables[level] for level in BAYER[y % 4]] * (W // 4)
        out += bytes(t[(r >> 3) << 10 | (g >> 3) << 5 | b >> 3]
                     for t, r, g, b in zip(use, row[0::3], row[1::3], row[2::3]))
    return bytes.fromhex(out.decode())


def read_video(path):
    fit = (f"fps={FPS},scale={W}:{H}:force_original_aspect_ratio=increase:flags=area,crop={W}:{H},"
           f"eq=saturation=1.4,format=rgb24")
    r = subprocess.run(["ffmpeg", "-v", "error", "-i", path, "-an", "-vf", fit, "-f", "rawvideo", "-"],
                       stdout=subprocess.PIPE)
    if r.returncode != 0 or not r.stdout:
        sys.exit("ffmpeg could not read the video")
    size = W * H * 3
    frames = [r.stdout[i:i + size] for i in range(0, len(r.stdout), size)]
    with ProcessPoolExecutor() as pool:
        tables = list(pool.map(dither_table, range(16)))
        return b"".join(pool.map(convert, ((f, tables) for f in frames), chunksize=16))


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("video")
    p.add_argument("output")
    args = p.parse_args()

    frames = read_video(args.video)
    data = make_badapple.pack(frames, ticks=60 // FPS)
    if len(data) > SDRAM_BYTES:
        sys.exit(f"{len(data) / 1e6:.1f} MB does not fit in the last {SDRAM_BYTES >> 20} MB of the SDRAM")
    with open(args.output, "wb") as f:
        f.write(data)
    count = len(frames) // (W * H // 2)
    print(f"{count} frames ({count / FPS:.0f} s), {len(data) / 1e6:.1f} MB, {100 * len(data) / len(frames):.0f}% of the raw size")


if __name__ == "__main__":
    main()
