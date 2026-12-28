# OS 多工和 vblank 中斷的測試

`sw/tests/os/` 在模擬器上逐項測 OS；這裡是 4 個 task 一起跑的測試，同一份 `.hex` 在兩個地方跑：SLM32 模擬器，和 Icarus 裡的整台機器（`nyancat_top`）。

```bash
nix develop
just os-multitask                   # 全部，約 2 分鐘
just os-multitask order state       # 只跑幾支
just os-multitask --emu-only        # 不跑 RTL
just os-multitask --soft-mul lm_steps   # TinyLM 不用硬體的乘加單元，比快慢用
just os-multitask --real vblank     # RTL 用真的 VGA 時序，一支要好幾分鐘
```

| 測試 | 測什麼 |
| --- | --- |
| `vblank` | 只有一個 task。每次 vblank 剛好進一次中斷；關中斷時先留著，打開後只補一次；一直做系統呼叫也不會漏 |
| `order` | 照 0、1、2、3 輪流：前 16 次用 `yield` 換，後 16 次用 vblank 換 |
| `state` | 在任意一條指令被切走再回來，stack、frame、closure、heap、全域變數都不變 |
| `yield` | 4 個 task 一直 `yield`，vblank 還是進得來，每個 task 輪到的次數差不多 |
| `fault0`–`fault3` | 兩個 task 出錯（一共 8 種錯誤），只結束那兩個，其他繼續跑 |
| `fault_all` | 每個 task 都出錯之後停機，七段顯示最後的 cause 和 `EPC` |
| `sdram` | 4 個 task 一起讀 SDRAM，中間一直被切走；資料要對，搬到畫面上的圖也要對 |
| `delta` | Bad Apple 的解碼程式：2 個 task 各播一段，最後兩張要對；壞掉的資料不會寫到畫面外面；`ticks` 系統呼叫 |
| `lm_steps` | TinyLM 算 6 個 token，每次 512 個分數都要和 Python 的標準答案一樣；包括超過 64 個 token、開始蓋掉舊資料的地方。只在模擬器上跑 |
| `lm_pieces` | TinyLM 的 attention 和一個大矩陣，RTL 也跑 |
| `display` | 畫到一半被切走，也不會畫進別的 task 的 buffer；RTL 上另外測 `SW1`、`SW0` 選顯示的 task |

## 怎麼寫一支

- 一支測試一個 `.lisp`，每個 task 跑同一份原始碼，用 `TASK-ID` 分工。task 0 是裁判。
- 共用的函式在 `lib.lisp`、`lib.asm`。task 之間用 `(sget i)`、`(sset! i v)` 的 32 格傳資料，一格只讓一個 task 寫。
- `(check code ok)` 不成立時停機；全部做完呼叫 `(finish 0)`。`main` 不能回來。
- 加進 `check.py` 的 `TESTS`。

為了跑得快，RTL 上每 2 萬到 6 萬個時脈就來一次 vblank（真的是 42 萬個）。切換一次約 7,000 個時脈，所以間隔太短時，剛換上的 task 可能一條指令都沒跑就又被換走。這是正常的，測試不能假設它一定跑得到。

## 上板

程式停下來時七段顯示 `PASS`（LED 全亮），或 `FAIL` 加兩位十六進位的 `check` 編號。`fault_all` 例外，正確的結果是 `01` 加四位 `EPC`。`LEDR9` 亮表示 CPU 停機。

```bash
cp build/hex/tests/os_multitask/order.hex build/hex/main.hex   # 會蓋掉原本的 main.hex
just build && just program
```

## demo

4 個 task 一直畫自己的畫面，用 `SW1`、`SW0` 選要看哪一個（`00` 是 task 0，`11` 是 task 3）。底色不同，計數器是十六進位；沒有顯示的 task 也在跑，所以切回去時數字已經往前走了。

```bash
just os-multitask --demo
cp build/hex/tests/os_multitask/demo.hex build/hex/main.hex   # 會蓋掉原本的 main.hex
just build && just program
```

## 從 SDRAM 播動畫

```bash
mkdir -p build/sdram && python3 scripts/make_torus_movie.py build/sdram/torus.bin
just os-multitask --demo movie
cp build/hex/tests/os_multitask/movie.hex build/hex/main.hex   # 會蓋掉原本的 main.hex
just build && just program
just load-sdram build/sdram/torus.bin
```

放資料之前螢幕顯示 `LOAD SDRAM`，放好就自己開始播。開關 `SW1`、`SW0` 要在 `00`。斷電或重新燒錄之後要再放一次資料。

在模擬器上看：`emu --min --sdram build/sdram/torus.bin build/hex/tests/os_multitask/movie.hex`。
