#!/usr/bin/env python3
"""把 OS 和測試程式組成 .hex，在模擬器和 RTL 上跑，檢查結果。說明見 README.md。"""
import argparse
import os
import random
import re
import struct
import subprocess
import sys
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
HERE = Path(__file__).resolve().parent
RT = ROOT / "tools/lispc/rt"
BADAPPLE = ROOT / "sw/badapple"
NYAN = ROOT / "sw/nyan"
TINYLM = ROOT / "sw/tinylm"
sys.path.insert(0, str(ROOT / "scripts"))
sys.dont_write_bytecode = True  # 不要在 scripts/ 留下 __pycache__
import make_badapple  # noqa: E402
import make_padoru  # noqa: E402
import make_tinylm  # noqa: E402

ASM_OUT = ROOT / "build/asm/tests/os_multitask"
HEX_OUT = ROOT / "build/hex/tests/os_multitask"
RUN_OUT = ROOT / "sim/out/tb_os"
TOOLS = ROOT / "build/cargo-min"

# 名稱: (原始檔，或每個 task 各跑哪一支, 幾個 task, VARIANT, RTL 上每隔幾個時脈一次 vblank)
# 一次切換約 6,000 個時脈，間隔要比它長。各支用不同的數字，打斷的位置才會不同。
TINYLM_TASKS = ["idle", None, "tinylm"]  # 只有 task 2 的 heap 夠大（docs/os.md 3e）
TESTS = {
    "vblank": ("vblank", 1, 0, 30011),
    "order": ("order", 4, 0, 60011),
    "state": ("state", 4, 0, 37003),
    "yield": ("yield", 4, 0, 50021),
    "fault0": ("fault", 4, 0, 23017),
    "fault1": ("fault", 4, 1, 24001),
    "fault2": ("fault", 4, 2, 25013),
    "fault3": ("fault", 4, 3, 26003),
    "fault_all": ("fault_all", 2, 0, 27011),
    "display": ("display", 4, 0, 41011),
    "sdram": ("sdram", 4, 0, 33013),
    "delta": ("delta", 2, 0, 29009),
    "lm_steps": (TINYLM_TASKS, 1, 0, 0),
    "lm_pieces": (TINYLM_TASKS, 1, 1, 420011),
}
# 給人看的，不會停，所以不是測試：每個 task 跑哪一支
DEMOS = {
    "demo": ["demo"] * 4,
    "movie": ["movie"],
    "badapple": ["badapple"],
    "nyan": ["nyan"],               # 沒有 OS，reset 後直接跑
    "tinylm": ["idle", None, "tinylm"],
    "padoru": ["idle", None, None, "padoru"],
    "main": ["nyan", "badapple", "tinylm", "padoru"],     # 四支一起跑，就是 docs/os.md 3e 的分法
}
assert not set(TESTS) & set(DEMOS)  # build() 用名稱分是測試還是 demo
# 用 badapple.lisp 播的影片，和它在 SDRAM 的位址
MOVIES = {"badapple": 0x04000000, "padoru": 0x04000000 + make_padoru.SDRAM_AT}
SDRAM_TESTS = ("sdram", "delta", "lm_steps", "lm_pieces")  # 要給 SDRAM 資料檔的
EMU_ONLY = ("lm_steps",)  # 一億多個時脈，RTL 跑不完
TINYLM_AT = make_tinylm.BASE - 0x04000000  # 檔案在 SDRAM 的第幾個 byte；前面是 Bad Apple
TINYLM_STEPS = [(1, 0), (403, 1), (407, 62), (261, 63), (378, 64), (432, 65)]  # (token, 位置)
DELTA_FRAMES = 4  # 和 delta.lisp 一樣
SOFT_MUL = False  # --soft-mul
PASS_WORD = 0x600D
CODE_END = 0xF400  # OS 的 heap 從這裡開始（docs/os.md 3b）


def run(cmd, **kw):
    r = subprocess.run([str(c) for c in cmd], capture_output=True, text=True, **kw)
    return r.returncode, r.stdout + r.stderr


def must(cmd, **kw):
    code, out = run(cmd, **kw)
    if code != 0:
        raise RuntimeError(f"{Path(str(cmd[0])).name} failed:\n{out}")
    return out


def lispc(name, text, folder):
    """編一個 Lisp 檔。label 的前綴是檔名，所以每個 task 用自己的檔名。"""
    src = folder / f"{name}.lisp"
    src.write_text(text)
    must([TOOLS / "debug/lispc", "-o", folder / f"{name}.s", src])
    return folder / f"{name}.s"


def build(name, os_dir):
    if name in DEMOS:
        sources, variant = DEMOS[name], 0
    else:
        source, count, variant, _ = TESTS[name]
        sources = source if isinstance(source, list) else [source] * count
    folder = ASM_OUT / name
    folder.mkdir(parents=True, exist_ok=True)

    apps = [BADAPPLE / "decode.asm"]
    if set(sources) - {"nyan", "tinylm", *MOVIES}:
        apps.append(HERE / "lib.asm")
    if "nyan" in sources:
        data = folder / "nyan_data.asm"
        must([sys.executable, ROOT / "scripts/make_nyan.py", NYAN / "original.gif", data])  # 要有 Pillow
        apps += [NYAN / "nyan.asm", data, NYAN / "idle_os.asm"]
    if "tinylm" in sources:
        kernel = folder / "tinylm_kernel.asm"
        mat_mul = "mat_mul_soft.asm" if SOFT_MUL else "mat_mul.asm"
        kernel.write_text(make_tinylm.expand((TINYLM / mat_mul).read_text() + (TINYLM / "kernel.asm").read_text(), SOFT_MUL))
        apps += [kernel, RT / "math.asm", RT / "vector.asm"]
    if name == "nyan":
        return assemble(name, [RT / "handlers.asm", NYAN / "bare.asm", NYAN / "nyan.asm", data,
                               RT / "fb.asm", RT / "hex7seg.asm"])

    os_text = (os_dir / "os.lisp").read_text() + "\n" + (os_dir / "task.lisp").read_text()
    first = re.search(r"^\(define ([^( ]+)", os_text, re.M)
    if not first or first[1] != "ticks":
        raise RuntimeError("ticks is not the first global of os.lisp: fix test.ticks in lib.asm")
    os_s = lispc("os", os_text, folder)

    task_s, entries = [], []
    for i, source in enumerate(sources):
        if source == "nyan":
            entries.append("nyan.start")
            continue
        if source in ("idle", None):
            entries.append("test.idle" if source else "0")
            continue
        if name in DEMOS and source in MOVIES:      # 真的程式，不用測試的函式庫
            text = f"(define MOVIE {MOVIES[source]})\n" + (BADAPPLE / "badapple.lisp").read_text()
        elif name in DEMOS and source == "tinylm":
            text = (TINYLM / "model.lisp").read_text() + (TINYLM / "tinylm.lisp").read_text()
        else:
            text = f"(define TASK-ID {i})\n(define VARIANT {variant})\n"
            if source == "tinylm":
                text += tinylm_answers(variant) + (TINYLM / "model.lisp").read_text()
            else:
                text += (HERE / "lib.lisp").read_text()
            text += (HERE / f"{source}.lisp").read_text()
        task_s.append(lispc(f"t{i}", text, folder))
        entries.append(f"t{i}.start")
    table = folder / "programs.asm"
    entries += ["0"] * (4 - len(entries))
    table.write_text("programs.table:\n" + "".join(f"    .word {e}\n" for e in entries))

    # 順序見 docs/os.md 3d
    return assemble(name, [
        RT / "handlers.asm", os_dir / "bootstrap.asm", os_s, os_dir / "sys.asm", table, *task_s, *apps,
        *(RT / f"{f}.asm" for f in ("syscall", "make_vector", "io", "fb", "text", "hex7seg"))])


def assemble(name, files):
    hex_file = HEX_OUT / f"{name}.hex"
    must([TOOLS / "debug/asm", "-o", hex_file, *files])
    words = sum(1 for line in hex_file.read_text().splitlines() if line.split("//")[0].strip())
    if words * 4 > CODE_END:
        raise RuntimeError(f"{name}: {words * 4:#x} bytes of code reach the OS heap at {CODE_END:#x}")
    return hex_file


def picture(task):
    """sdram 這支的第 task 張圖：2,400 個字，每個字都不同。"""
    return [(0x01234567 * (task + 1) + w * 0x00100401) & 0xFFFFFFFF for w in range(2400)]


def write_sdram_data():
    words = []
    for k in range(16384):
        a = 0x04000000 + 4 * k
        words.append((a ^ (a << 16) ^ 0x9E370000) & 0xFFFFFFFF)
    for task in range(4):
        words += picture(task)
    RUN_OUT.mkdir(parents=True, exist_ok=True)
    (RUN_OUT / "sdram.bin").write_bytes(struct.pack(f"<{len(words)}I", *words))

    # delta：每個 task 的影片從第幾個 byte 開始，然後是一個會畫到畫面外面的控制字
    clips = [make_badapple.encode_chunk((struct.pack(f">{2400 * DELTA_FRAMES}I", *sum(clip(task), [])), True)) for task in range(2)]
    starts = [12 + sum(map(len, clips[:task])) for task in range(2)]
    (RUN_OUT / "delta.bin").write_bytes(struct.pack("<3I", *starts, 0xFFFC0001) + b"".join(clips))


def clip(task):
    """delta 這支的影片：全黑、全白、一堆零散的字，照抄和填的段落、頭尾的字都會用到。"""
    rng = random.Random(task)
    frames, now = [], [0] * 2400
    for n in range(DELTA_FRAMES):
        now = list(now)
        if n == 1:
            now = [0xFFFFFFFF] * 2400
        elif n == 2:
            now[:1000] = [rng.getrandbits(32) for _ in range(1000)]
        for _ in range(60):
            at, size = rng.randrange(2400), rng.randrange(1, 12)
            word, same = rng.getrandbits(32), rng.random() < 0.5
            for i in range(at, min(2400, at + size)):
                now[i] = word if same else rng.getrandbits(32)
        now[0], now[-1] = rng.getrandbits(32), rng.getrandbits(32)
        frames.append(now)
    return frames


def checksum(values):
    h = 0
    for v in values:
        h = (h * 31 + v) & 0x3FFFFF
    return h


def tinylm_model():
    return make_tinylm.Model(TINYLM / "stories260K.bin")


def tinylm_answers(variant):
    """tinylm.lisp 要的 TOKEN-n 和 EXPECT-n"""
    model = tinylm_model()
    if variant == 1:
        h = model.gate([i * 23 - 2000 for i in range(172)], [1500 - i * 17 for i in range(172)])
        expect = [checksum(model.attention(0, model.emb[0], 2)), checksum(model.w2[0].times(h)[:16]), 0, 0, 0, 0]
        # 第一層：norm、4 個矩陣（共 192 列）、norm、w1 和 w3，然後才是 w2
        row = 66 if SOFT_MUL else 17
        w2 = make_tinylm.BASE + 4 * (16 + 64 + 192 * row + 64 + 344 * row)
        return f"(define W2-ROWS {w2})\n" + "".join(
            f"(define TOKEN-{i} 0)\n(define EXPECT-{i} {e})\n" for i, e in enumerate(expect))
    return "(define W2-ROWS 0)\n" + "".join(f"(define TOKEN-{i} {token})\n(define EXPECT-{i} {checksum(model.step(token, pos))})\n"
                   for i, (token, pos) in enumerate(TINYLM_STEPS))


def write_tinylm_data():
    words = tinylm_model().words(make_tinylm.read_texts(TINYLM / "tok512.bin"), SOFT_MUL)
    for name in ("lm_steps", "lm_pieces"):
        with open(RUN_OUT / f"{name}.bin", "wb") as f:
            f.seek(TINYLM_AT)
            f.write(struct.pack(f"<{len(words)}I", *words))
    (RUN_OUT / "lm.part.bin").write_bytes(struct.pack(f"<{len(words)}I", *words))


def verdict(top, cause):
    """停機時 stack 最上面的字是不是 finish 0 留下的。"""
    if top == PASS_WORD:
        return None
    if top is not None and top & 0xFF00 == 0xBA00:
        return f"check {top & 0xFF:#04x} failed"
    return f"stopped without a verdict (top of stack {top and hex(top)}, cause {cause:#x})"


def band_ok(rows, task, color):
    """rows 是 120 行、每行 160 個顏色編號：只有第 task 條橫帶是 color，其他是 0。"""
    return all(all(p == (color if y // 30 == task else 0) for p in row) for y, row in enumerate(rows))


def check_emu(name, hex_file):
    folder = RUN_OUT / name
    folder.mkdir(parents=True, exist_ok=True)
    for old in folder.glob("frame_*.ppm"):
        old.unlink()
    # --min：和 CPU 一樣，沒做的指令觸發 UNIMPL
    code, out = run([TOOLS / "debug/emu", "--min", "--max-steps", 100_000_000,
                     *(["--sdram", RUN_OUT / f"{name}.bin"] if name in SDRAM_TESTS else []), hex_file], cwd=folder)
    (folder / "emu.log").write_text(out)
    if not out.startswith("halt at"):
        return next((l for l in out.splitlines() if l.strip()), f"exit code {code}")
    cause = int(re.search(r"^cause\s+(0x\w+)", out, re.M | re.I)[1], 16)
    stack = re.findall(r"0x\w+", re.search(r"^stack(.*)", out, re.M)[1])
    top = int(stack[-1], 16) if stack else None

    if name == "fault_all":
        return None if cause == 1 and not stack else f"cause {cause:#x}, stack {stack}"
    error = verdict(top, cause)
    if error or name != "display":
        return error
    # 開關是 0，顯示 task 0：畫了兩張，顏色 1（00A）、2（0A0）
    frames = sorted(folder.glob("frame_*.ppm"))
    if len(frames) != 2:
        return f"{len(frames)} frames, expected 2"
    for frame, rgb in zip(frames, (b"\0\0\xaa", b"\0\xaa\0")):
        data = frame.read_bytes()[-57600:]
        rows = [[data[i:i + 3] for i in range(y * 480, y * 480 + 480, 3)] for y in range(120)]
        index = {b"\0\0\0": 0, rgb: 1}
        if not band_ok([[index.get(p, -1) for p in row] for row in rows], 0, 1):
            return f"{frame.name} is wrong"
    return None


def build_rtl():
    RUN_OUT.mkdir(parents=True, exist_ok=True)
    sources = [f for d in ("rtl", "sim/models", "sim/lib") for f in sorted((ROOT / d).rglob("*.v"))]
    must(["iverilog", "-g2001", "-s", "tb_os", "-o", RUN_OUT / "tb_os.vvp", *sources,
          ROOT / "sim/tb/tb_os.v"], cwd=ROOT)


def rtl_sdram(name):
    if name == "lm_pieces":       # 只給有資料的那一段：前面 32 MB 是空的，模型也只存 2 MB
        return [f"+SDRAM={RUN_OUT / 'lm.part.bin'}", f"+SDRAM_AT={TINYLM_AT}"]
    return [f"+SDRAM={RUN_OUT / f'{name}.bin'}"] if name in SDRAM_TESTS else []


def check_rtl(name, hex_file, real):
    folder = RUN_OUT / name
    folder.mkdir(parents=True, exist_ok=True)
    period = 0 if real else TESTS[name][3]
    _, out = run(["vvp", "-n", RUN_OUT / "tb_os.vvp", f"+HEX={hex_file}", f"+VBLANK={period}",
                  f"+FB={folder / 'fb.hex'}",
                  *(["+SW_STEP"] if name == "display" else []),
                  *rtl_sdram(name)], cwd=ROOT)
    (folder / "rtl.log").write_text(out)
    m = re.search(r"^halted cause=(\w+) epc=(\w+) top=(\w+) hex=(\w+) front=(\w+)", out, re.M)
    if not m:
        return out.strip().splitlines()[-1] if out.strip() else "no output"
    cause, epc, top, front = (int(m[i], 16) for i in (1, 2, 3, 5))
    segments = m[4]

    digits = ["c0", "f9", "a4", "b0", "99", "92", "82", "f8", "80", "90", "88", "83", "c6", "a1", "86", "8e"]
    if name == "fault_all":
        want = "".join(digits[int(d, 16)] for d in f"{cause:02x}{epc & 0xFFFF:04x}")
        return None if cause == 1 and segments == want else f"cause {cause:#x}, HEX {segments}, expected {want}"
    error = verdict(top, cause)
    if error:
        return error
    if segments != "8c889292ffff":
        return f"HEX shows {segments}, not PASS"
    if m := re.search(r"^sdram errors=([1-9]\d*)", out, re.M):
        return f"{m[1]} SDRAM timing errors, see {folder / 'rtl.log'}"
    if name in SDRAM_TESTS:
        words = [int(w, 16) for w in (folder / "fb.hex").read_text().split() if re.fullmatch(r"[0-9a-f]{8}", w)]
        for task in range(TESTS[name][1]):
            side = (front >> task) & 1
            shown, hidden = (words[(task * 2 + s) * 2400:][:2400] for s in (side, 1 - side))
            if name == "sdram" and shown != picture(task):
                return f"task {task} does not show its picture"
            if name == "delta" and (hidden, shown) != tuple(clip(task)[-2:]):
                return f"the last two frames of task {task} are wrong"
    if name == "display":
        checked, wrong = map(int, re.search(r"^switches checked=(\d+) wrong=(\d+)", out, re.M).groups())
        if wrong or checked < 5:
            return f"SW1-SW0 did not select the displayed task: {wrong} wrong of {checked}"
        words = [w for w in (folder / "fb.hex").read_text().split() if re.fullmatch(r"[0-9a-f]{8}", w)]
        for n in range(8):
            task, side = n // 2, n % 2
            color = task * 4 + (2 if side == (front >> task) & 1 else 1)
            rows = [[int(d, 16) for d in "".join(words[n * 2400 + y * 20:][:20])] for y in range(120)]
            if not band_ok(rows, task, color):
                return f"buffer {side} of task {task} is wrong"
    return None


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("tests", nargs="*", help=f"預設全部：{' '.join(TESTS)}")
    p.add_argument("--emu-only", action="store_true", help="不跑 RTL")
    p.add_argument("--real", action="store_true", help="RTL 用真的 VGA 時序（420,000 個時脈一次 vblank），很慢")
    p.add_argument("--demo", nargs="?", const="demo", choices=list(DEMOS), help="只編這支 demo（預設 demo），不跑測試")
    p.add_argument("--soft-mul", action="store_true", help="TinyLM 不用硬體的矩陣乘法，給比快慢用")
    p.add_argument("--os-dir", type=Path, default=ROOT / "sw/os/core", help="換一份 OS 原始碼")
    p.add_argument("-j", type=int, default=min(8, max(1, (os.cpu_count() or 2) // 2)), help="同時跑幾支")
    args = p.parse_args()
    global SOFT_MUL
    SOFT_MUL = args.soft_mul
    names = args.tests or list(TESTS)
    if unknown := set(names) - set(TESTS):
        p.error(f"no such test: {', '.join(sorted(unknown))}")

    try:
        must(["cargo", "build", "-q", "-p", "asm", "-p", "emu", "-p", "lispc", "--features", "lispc/min-profile"],
             cwd=ROOT / "tools", env={**os.environ, "CARGO_TARGET_DIR": str(TOOLS)})
        HEX_OUT.mkdir(parents=True, exist_ok=True)
        if args.demo:
            print(build(args.demo, args.os_dir))
            return 0
        write_sdram_data()
        if {"lm_steps", "lm_pieces"} & set(names):
            write_tinylm_data()
        if not args.emu_only:
            build_rtl()
        with ThreadPoolExecutor(args.j) as pool:
            hexes = dict(zip(names, pool.map(lambda n: build(n, args.os_dir), names)))
            jobs = {("emu", n): pool.submit(check_emu, n, hexes[n]) for n in names}
            if not args.emu_only:
                jobs |= {("rtl", n): pool.submit(check_rtl, n, hexes[n], args.real) for n in names if n not in EMU_ONLY}
            failed = 0
            for (where, name), job in jobs.items():
                error = job.result()
                failed += error is not None
                print(f"{where} {name:10} {'ok' if error is None else 'FAIL: ' + error}", flush=True)
    except (RuntimeError, FileNotFoundError) as e:
        sys.exit(f"{e}\n（要在 nix develop 裡執行）" if isinstance(e, FileNotFoundError) else str(e))
    print("PASS" if not failed else f"FAIL: {failed} of {len(jobs)}")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
