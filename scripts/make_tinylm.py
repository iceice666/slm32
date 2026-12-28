#!/usr/bin/env python3
"""把 stories260K 轉成放進 SDRAM 的檔案，給 sw/tinylm/ 用。只用標準函式庫。

  python3 scripts/make_tinylm.py sw/tinylm/stories260K.bin sw/tinylm/tok512.bin build/sdram/tinylm.bin

模型：https://huggingface.co/karpathy/tinyllamas（MIT）。26 萬個參數，llama2 的架構：
5 層、寬 64、8 個 head（key、value 是 4 個）、FFN 寬 172、512 個 token。

class Model 是整數運算的標準答案：SLM32 上的程式每一步都要和它一樣。
Qn 的意思是「真正的值 × 2^n」。除了表裡的常數，中間沒有浮點數。

檔案放在 SDRAM 的 0x0600_0000，全部是 32 位元小端的字。「FIXNUM」是值 × 8，CPU 讀進來就能直接乘。
開頭是 16 個字的表頭，1 到 8 是 CPU 的位址：
  0  0x04D5C4E5（認這個檔案用）      1 第一層（後面每層接著放）    2 最後的 norm，後面是分類矩陣
  3  embedding（Q12，不是 FIXNUM）   4 cos、sin（Q12，不是 FIXNUM） 5 exp 表（FIXNUM）
  6  silu 表（不是 FIXNUM）          7 token 的文字                8 檔案結尾
一層依序是：attention 的 norm（64 個字，Q10，不是 FIXNUM）、wq、wk、wv、wo、FFN 的 norm、w1、w3、w2。
矩陣的一列是給硬體 mac_unit 讀的：一個字的位移，然後每個字 4 個 int8，低位元組在前。

--soft-mul：做給軟體乘法（sw/tinylm/mat_mul_soft.asm）的檔案，只用來比快慢。第 0 個字是 0x04D4C4E5，
矩陣的一列是 Lisp 的 environment 物件，`ldenv i` 一條指令就能讀一個權重：
  header、位移（raw）、每個權重一個 FIXNUM。
token 的文字：每個 token 16 個字，一個字一個字元，0 結束。

expand() 展開 sw/tinylm/kernel.asm 裡的 ;%repeat，check.py 會用。
"""
import math
import re
import struct
import sys
from operator import mul

DIM, HIDDEN, LAYERS, HEADS, VOCAB, HEAD = 64, 172, 5, 8, 512, 8
WINDOW = 64             # 記得前面幾個 token
MAX_POS = 512
EXP_STEPS = 1024        # exp 表：第 i 格是 e^(−i / EXP_UNIT)，Q14
EXP_UNIT = 2 ** 10 * math.sqrt(HEAD) / 2 ** 5
BASE = 0x06000000
MAGIC, MAGIC_SOFT = 0x04D5C4E5, 0x04D4C4E5
TEXT_CHARS = 16


def clamp(x, limit):
    return max(-limit, min(limit, x))


def reciprocal(r):
    """(m, t)：m = floor(2^t / r)，有 11 或 12 個位元。r 是 1 到 2^17 − 1。"""
    t = r.bit_length() + 10
    m = 0
    for i in range(11, -1, -1):
        if (m + (1 << i)) * r <= 1 << t:
            m += 1 << i
    return m, t


class Matrix:
    """int8 的矩陣。每列有自己的 2^e，輸出是 (Σ w × x) >> shift。"""

    def __init__(self, rows, in_q, out_q):
        self.shift, self.rows = [], []
        for row in rows:
            e = min(9, math.floor(math.log2(127.4 / max(map(abs, row)))))
            self.rows.append([clamp(round(w * 2 ** e), 127) for w in row])
            self.shift.append(in_q + e - out_q)
        assert min(self.shift) >= 0

    def times(self, x):
        return [sum(map(mul, row, x)) >> s for row, s in zip(self.rows, self.shift)]

    def words(self, soft_mul):
        if not soft_mul:
            return [w for s, row in zip(self.shift, self.rows)
                    for w in [s, *struct.unpack(f"<{len(row) // 4}I", struct.pack(f"{len(row)}b", *row))]]
        header = 5 << 24 | (len(self.rows[0]) + 1)      # environment，格數
        return [w for s, row in zip(self.shift, self.rows) for w in [header, s, *(8 * v for v in row)]]


class Model:
    def __init__(self, path):
        with open(path, "rb") as f:
            raw = f.read()
        if struct.unpack("<7i", raw[:28]) != (64, 172, 5, 8, 4, 512, 512):
            sys.exit("this is not stories260K.bin")
        floats = iter(struct.unpack(f"<{len(raw) // 4 - 7}f", raw[28:]))

        def table(rows, columns):
            return [[next(floats) for _ in range(columns)] for _ in range(rows)]

        def layers(rows, columns):
            return [table(rows, columns) for _ in range(LAYERS)]

        def gains(rows):
            return [[round(g * 1024) for g in row] for row in rows]

        emb = table(VOCAB, DIM)
        self.att_norm = gains(table(LAYERS, DIM))
        wq, wk, wv, wo = layers(DIM, DIM), layers(32, DIM), layers(32, DIM), layers(DIM, DIM)
        self.ffn_norm = gains(table(LAYERS, DIM))
        w1, w2, w3 = layers(HIDDEN, DIM), layers(DIM, HIDDEN), layers(HIDDEN, DIM)
        self.last_norm = gains(table(1, DIM))[0]

        self.emb = [[round(v * 4096) for v in row] for row in emb]                  # Q12
        self.wq = [Matrix(m, 10, 8) for m in wq]
        self.wk = [Matrix(m, 10, 8) for m in wk]
        self.wv = [Matrix(m, 10, 5) for m in wv]
        self.wo = [Matrix(m, 10, 12) for m in wo]
        self.w1 = [Matrix(m, 10, 10) for m in w1]
        self.w3 = [Matrix(m, 10, 10) for m in w3]
        self.w2 = [Matrix(m, 10, 12) for m in w2]
        self.head = Matrix(emb, 10, 8)
        self.rope = [[(round(4096 * math.cos(p * 100 ** (-i / 2))), round(4096 * math.sin(p * 100 ** (-i / 2))))
                      for i in range(HEAD // 2)] for p in range(MAX_POS)]
        self.exp = [round(16384 * math.exp(-i / EXP_UNIT)) for i in range(EXP_STEPS)]
        self.silu = [round(1024 * v / (1 + math.exp(-v))) for v in ((i - 1024) / 128 for i in range(2048))]
        self.reset()

    def reset(self):
        self.keys = [[[0] * 32 for _ in range(WINDOW)] for _ in range(LAYERS)]
        self.values = [[[0] * 32 for _ in range(WINDOW)] for _ in range(LAYERS)]

    @staticmethod
    def norm(x, gain):
        """x 是 Q12，回傳 Q10：x / rms(x) × gain"""
        r = max(1, math.isqrt(sum(v * v for v in (v >> 5 for v in x))))     # rms × 2^10
        m, t = reciprocal(r)
        return [((v * m >> (t - 8)) * g) >> 10 for v, g in zip(x, gain)]

    def rotate(self, v, pos):
        out = []
        for i in range(0, len(v), 2):
            c, s = self.rope[pos][i // 2 % 4]
            out += [(v[i] * c - v[i + 1] * s) >> 12, (v[i] * s + v[i + 1] * c) >> 12]
        return out

    def step(self, token, pos):
        """餵一個 token，回傳 512 個 logit（Q8）"""
        x = self.emb[token]
        for n in range(LAYERS):
            x = self.ffn(n, self.attention(n, x, pos))
        return self.head.times(self.norm(x, self.last_norm))

    def attention(self, n, x, pos):
        """第 n 層的前半：看前面的 token。x 是 Q12"""
        slot, filled = pos % WINDOW, min(pos + 1, WINDOW)
        y = self.norm(x, self.att_norm[n])
        q = self.rotate(self.wq[n].times(y), pos)
        self.keys[n][slot] = [clamp(v >> 6, 127) for v in self.rotate(self.wk[n].times(y), pos)]
        self.values[n][slot] = [clamp(v, 127) for v in self.wv[n].times(y)]
        out = []
        for h in range(HEADS):
            kv = h // 2 * 8
            scores = [sum(map(mul, q[h * 8:h * 8 + 8], k[kv:kv + 8])) for k in self.keys[n][:filled]]
            top = max(scores)
            e = [self.exp[d] if d < EXP_STEPS else 0 for d in ((top - s) >> 5 for s in scores)]
            m, t = reciprocal(sum(e) >> 4)
            a = [v * m >> (t - 10) for v in e]                              # Q14，加起來約 1
            for d in range(kv, kv + 8):
                out.append(sum(p * v[d] for p, v in zip(a, self.values[n])) >> 9)
        return [a + b for a, b in zip(x, self.wo[n].times(out))]

    def gate(self, a, b):
        a = [self.silu[max(0, min(2047, (v >> 3) + 1024))] for v in a]
        return [u * v >> 10 for u, v in zip(a, b)]

    def ffn(self, n, x):
        """第 n 層的後半：每個 token 自己算"""
        y = self.norm(x, self.ffn_norm[n])
        h = self.gate(self.w1[n].times(y), self.w3[n].times(y))
        return [a + b for a, b in zip(x, self.w2[n].times(h))]

    def words(self, texts, soft_mul=False):
        """整個檔案"""
        layers = []
        for n in range(LAYERS):
            layers += self.att_norm[n]
            for m in (self.wq, self.wk, self.wv, self.wo):
                layers += m[n].words(soft_mul)
            layers += self.ffn_norm[n]
            for m in (self.w1, self.w3, self.w2):
                layers += m[n].words(soft_mul)
        parts = [layers, self.last_norm + self.head.words(soft_mul), sum(self.emb, []),
                 [v for row in self.rope for pair in row for v in pair],
                 [8 * v for v in self.exp], self.silu,
                 [c for t in texts for c in (list(t) + [0] * TEXT_CHARS)[:TEXT_CHARS]]]
        head, body = [MAGIC_SOFT if soft_mul else MAGIC], []
        for part in parts:
            head.append(BASE + 4 * (16 + len(body)))
            body += part + [0] * (len(part) % 2)        # 物件要對齊 8 個 byte
        head.append(BASE + 4 * (16 + len(body)))
        return [w & 0xFFFFFFFF for w in head + [0] * (16 - len(head)) + body]


def read_texts(path):
    """每個 token 的文字，bytes"""
    with open(path, "rb") as f:
        raw = f.read()
    at, texts = 4, []
    for _ in range(VOCAB):
        size = struct.unpack("<i", raw[at + 4:at + 8])[0]
        text = raw[at + 8:at + 8 + size]
        at += 8 + size
        if m := re.fullmatch(rb"<0x(..)>", text):
            text = bytes([int(m[1], 16)])
        assert len(text) < TEXT_CHARS
        texts.append(text)
    texts[0] = texts[1] = texts[2] = b""                # <unk>、開頭、結尾
    return texts


def expand(text, soft_mul=False):
    """;%repeat i a b 到 ;%end 之間重複，i 從 a 到 b（可以倒數），{算式} 換成它的值。不能巢狀。
    ;%soft 到 ;%hard 只給軟體乘法，;%hard 到 ;%both 只給硬體。"""
    text = re.sub(r"^;%soft\n(.*?)(?:^;%hard\n(.*?))?^;%both\n",
                  lambda m: m[1] if soft_mul else m[2] or "", text, flags=re.M | re.S)

    def block(m):
        name, a, b = m[1], int(m[2]), int(m[3])
        return "".join(re.sub(r"\{(.+?)\}", lambda e: str(eval(e[1], {name: i})), m[4])
                       for i in range(a, b + (1 if b >= a else -1), 1 if b >= a else -1))
    return re.sub(r"^ *;%repeat (\w+) (\d+) (\d+)\n(.*?)^ *;%end\n", block, text, flags=re.M | re.S)


def main():
    args = [a for a in sys.argv[1:] if a != "--soft-mul"]
    if len(args) != 3:
        sys.exit(__doc__)
    words = Model(args[0]).words(read_texts(args[1]), "--soft-mul" in sys.argv)
    with open(args[2], "wb") as f:
        f.write(struct.pack(f"<{len(words)}I", *words))
    print(f"{args[2]}: {4 * len(words)} bytes, goes to {BASE:#010x}")


if __name__ == "__main__":
    main()
