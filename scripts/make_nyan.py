#!/usr/bin/env python3
"""把彩虹貓的 GIF 轉成組合語言的圖片資料，給 sw/nyan/nyan.asm 畫。需要 Pillow（nix develop 裡有）。

  python3 scripts/make_nyan.py sw/nyan/original.gif build/asm/nyan_data.asm

GIF 來自 https://www.nyan.cat/index.php?cat=original，只有貓，背景透明，每個像素放大了 8 倍。
彩虹和星星在網頁上是另外疊的，這裡照它的樣子畫。整個場景是 80×60，程式畫的時候放大 2 倍。

動畫有 LOOP 張，會接回第一張。每張只記和前一張不同的地方，格式是很多段，每段：
  控制字      高 16 位元：畫在 frame buffer 的第幾個 byte；低 16 位元：n
  n 個字      每個字是橫向 8 個像素（80×60 的），最左邊在最高 4 bit；放大後是 16×2 個像素
控制字 0 是這一張結束。
"""
import sys

from PIL import Image, ImageSequence

W, H = 80, 60
LOOP = 24                               # 貓 12 張跑兩輪，星星才有兩種速度
CAT_X, CAT_Y = 30, 19
SKY = 1

# GIF 的顏色 → 調色盤（docs/emulator.md「畫面」）。沒有完全一樣的，挑看起來最像的
COLORS = {
    (0, 0, 0): 0,
    (153, 153, 153): 7,                 # 毛
    (255, 204, 153): 14,                # 餅乾邊
    (255, 153, 255): 13,                # 糖霜
    (255, 51, 153): 5,                  # 糖粒
    (255, 153, 153): 12,                # 臉頰
    (255, 255, 255): 15,
}
RAINBOW = [12, 6, 14, 10, 9, 5]         # 紅、橙、黃、綠、藍、紫
BAND, WAVE = 3, 8                       # 一條彩虹高 3；每 8 個像素上下錯開 1

# 星星的 6 個樣子，照網頁 CSS 的 frame-1 到 frame-6 簡化：(dx, dy)
PLUS = [(0, 1), (0, -1), (1, 0), (-1, 0)]
FAR = [(0, 2), (0, -2), (2, 0), (-2, 0)]
DIAGONAL = [(1, 1), (1, -1), (-1, 1), (-1, -1)]
STAR = [[(0, 0)], PLUS, PLUS + FAR, FAR + DIAGONAL, FAR, []]
# (一開始的 x, y, 每張往左幾格, 第幾個樣子開始)。每張 7 格的 12 張繞一圈，4 格的 24 張繞一圈
STARS = [(6, 4, 7, 0), (52, 8, 4, 2), (28, 12, 7, 4), (75, 15, 4, 1), (66, 30, 7, 3),
         (72, 41, 4, 5), (14, 46, 7, 1), (44, 47, 4, 3), (60, 52, 7, 5), (22, 56, 4, 0)]


def load_cat(path):
    gif = Image.open(path)
    frames = []
    for f in ImageSequence.Iterator(gif):
        f = f.convert("RGBA")
        small = [[f.getpixel((x, y)) for x in range(4, f.width, 8)] for y in range(4, f.height, 8)]
        frames.append([[None if p[3] == 0 else COLORS[p[:3]] for p in row] for row in small])
    if len(frames) != 12 or gif.size != (272, 168):
        sys.exit("this is not the 272x168, 12 frame GIF that the layout is made for")
    return frames


def scene(cat, n):
    """第 n 張：60 行，每行 80 個顏色編號。"""
    img = [[SKY] * W for _ in range(H)]

    def put(x, y, c):
        if 0 <= x < W and 0 <= y < H:
            img[y][x] = c

    for x0, y0, speed, look in STARS:
        x = (x0 + 2 - speed * n) % (LOOP * speed if speed == 4 else 12 * speed) - 2
        for dx, dy in STAR[(look + n) % 6]:
            put(x + dx, y0 + dy, 15)
    # 彩虹往左跑，到餅乾的後面為止
    for x in range(CAT_X + 9):
        top = CAT_Y + 1 + (x + 4 * n) // WAVE % 2
        for y in range(6 * BAND):
            put(x, top + y, RAINBOW[y // BAND])
    for y, row in enumerate(cat[n % 12]):
        for x, c in enumerate(row):
            if c is not None:
                put(CAT_X + x, CAT_Y + y, c)
    return img


def words(img):
    return [int("".join(f"{c:x}" for c in row[x:x + 8]), 16) for row in img for x in range(0, W, 8)]


def delta(new, old):
    """每行 10 個字。一段不會跨行。"""
    out = []
    for y in range(H):
        x = 0
        while x < 10:
            i = y * 10 + x
            if new[i] == old[i]:
                x += 1
                continue
            end = x
            while end < 10 and new[y * 10 + end] != old[y * 10 + end]:
                end += 1
            out.append((y * 160 + x * 8) << 16 | (end - x))
            out += new[i:i + end - x]
            x = end
    return out + [0]


def main():
    if len(sys.argv) != 3:
        sys.exit("usage: make_nyan.py <gif> <output .asm>")
    cat = load_cat(sys.argv[1])
    frames = [words(scene(cat, n)) for n in range(LOOP)]
    sky = [SKY * 0x11111111] * (W * H // 8)
    parts = {"nyan.first": delta(frames[0], sky), "nyan.frames": []}
    for n in range(LOOP):
        parts["nyan.frames"] += delta(frames[(n + 1) % LOOP], frames[n])
    with open(sys.argv[2], "w") as f:
        f.write("; scripts/make_nyan.py 產生的，不要改\n")
        for label, data in parts.items():
            f.write(f"{label}:\n")
            for i in range(0, len(data), 8):
                f.write("        .word " + ", ".join(f"0x{w:08X}" for w in data[i:i + 8]) + "\n")
        f.write(f"nyan.frames.end:\n        .equ nyan.sky, 0x{SKY * 0x1111:04X}\n")
    print(f"{LOOP} frames, {4 * sum(map(len, parts.values()))} bytes")


if __name__ == "__main__":
    main()
