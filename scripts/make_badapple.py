#!/usr/bin/env python3
"""把影片轉成放進 SDRAM 的檔案，給 sw/badapple/ 播。需要 ffmpeg，不需要別的套件。

  python3 scripts/make_badapple.py <影片> build/sdram/badapple.bin

畫面是 160×120、每秒 30 張、4 種灰階（調色盤裡的 0 黑、8 深灰、7 淺灰、15 白）。

檔案是 32 位元小端的字：
  第 0 個字      0x44414221（檔案開頭的位元組是 "!BAD"）
  第 1 個字      幾張
  第 2 個字      一張停留幾次 vblank（60 Hz）
  第 3 個字      0
  第 4 個字開始  一張接一張。每張只記和「上上張」不同的字，因為程式畫的是背面，
                 背面剛好是上上張（開始播之前兩張 buffer 都是黑的）。一張是很多段，每段：
      控制字     高 16 位元：從上一段的結尾跳過幾個 byte
                 bit 15：1 是「同一個字填 n 次」，後面一個字；0 是「照抄 n 個字」，後面 n 個字
                 bit 14–0：n
      控制字 0   這一張結束
"""
import argparse
import struct
import subprocess
import sys
from concurrent.futures import ProcessPoolExecutor

W, H, WORDS = 160, 120, 2400
MAGIC = b"!BAD"
SDRAM_BYTES = 64 * 1024 * 1024
MIN_FILL = 4            # 連續幾個一樣的字才值得用填的
CHUNK = 200             # 一次交給一個 process 幾張

# 亮度（0–255）→ 顏色編號的十六進位字元。四種灰是 0、85、170、255，取最近的
GRAY = bytes(b"087f"[min(3, (v + 42) // 85)] for v in range(256))
MONO = bytes(b"0f"[v >= 128] for v in range(256))


def encode(words, old):
    """words 和 old 都是 2,400 個字；回傳這一張的控制字和資料。"""
    out = []
    end = 0                                     # 上一段的結尾
    i = 0
    while i < WORDS:
        if words[i] == old[i]:
            i += 1
            continue
        start = i
        # 這一段延伸到後面連續兩個字都沒變為止；只隔一個字時，照抄它比多一個控制字划算
        while i < WORDS and (words[i] != old[i] or (i + 1 < WORDS and words[i + 1] != old[i + 1])):
            i += 1
        stop = i
        copy = start
        k = start
        while k < stop:
            same = k + 1
            while same < stop and words[same] == words[k]:
                same += 1
            if same - k >= MIN_FILL:
                if copy < k:
                    out.append((copy - end) * 4 << 16 | (k - copy))
                    out += words[copy:k]
                    end = k
                out += [(k - end) * 4 << 16 | 0x8000 | (same - k), words[k]]
                end = copy = same
            k = same
        if copy < stop:
            out.append((copy - end) * 4 << 16 | (stop - copy))
            out += words[copy:stop]
            end = stop
    return out + [0]


def encode_chunk(job):
    """job = (前兩張和這一批的畫面, 是不是第一批)"""
    data, first = job
    frames = [struct.unpack_from(f">{WORDS}I", data, i) for i in range(0, len(data), WORDS * 4)]
    if first:
        frames = [(0,) * WORDS] * 2 + frames
    out = []
    for n in range(2, len(frames)):
        out += encode(frames[n], frames[n - 2])
    return struct.pack(f"<{len(out)}I", *out)


def pack(packed_frames, ticks=2):
    """packed_frames：每張 9,600 個 byte，最左邊的像素在最前面。回傳整個檔案。"""
    size = WORDS * 4
    count = len(packed_frames) // size
    jobs = [(packed_frames[max(0, n - 2) * size:(n + CHUNK) * size], n == 0) for n in range(0, count, CHUNK)]
    with ProcessPoolExecutor(min(8, len(jobs) or 1)) as pool:
        body = b"".join(pool.map(encode_chunk, jobs))
    return MAGIC + struct.pack("<3I", count, ticks, 0) + body


def read_video(path, table):
    fit = (f"fps=30,scale={W}:{H}:force_original_aspect_ratio=decrease:flags=area,"
           f"pad={W}:{H}:(ow-iw)/2:(oh-ih)/2,format=gray")
    cmd = ["ffmpeg", "-v", "error", "-i", path, "-an", "-vf", fit, "-f", "rawvideo", "-"]
    r = subprocess.run(cmd, stdout=subprocess.PIPE)
    if r.returncode != 0 or not r.stdout:
        sys.exit("ffmpeg could not read the video")
    return bytes.fromhex(r.stdout.translate(table).decode())


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("video")
    p.add_argument("output")
    p.add_argument("--mono", action="store_true", help="只用黑和白，檔案比較小，邊緣比較粗")
    args = p.parse_args()

    frames = read_video(args.video, MONO if args.mono else GRAY)
    count = len(frames) // (WORDS * 4)
    data = pack(frames)
    if len(data) > SDRAM_BYTES:
        sys.exit(f"{len(data) / 1e6:.1f} MB does not fit in the 64 MB SDRAM; try --mono or a shorter video")
    with open(args.output, "wb") as f:
        f.write(data)
    print(f"{count} frames ({count / 30:.0f} s), {len(data) / 1e6:.1f} MB, {100 * len(data) / len(frames):.0f}% of the raw size")


if __name__ == "__main__":
    main()
