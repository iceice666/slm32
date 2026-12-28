# TinyLM

在 CPU 上跑一個 26 萬參數的語言模型，一個 token 一個 token 寫英文小故事，寫到哪顯示到哪。標題右邊是上一個 token 花了幾秒。寫完一篇等 4 秒，再寫下一篇。

| 檔案 | 做什麼 |
| --- | --- |
| `tinylm.lisp` | 主程式：選下一個 token、排版、顯示 |
| `model.lisp` | 模型的計算 |
| `mat_mul.asm` | 矩陣乘法，用硬體的乘加單元（`rtl/mac/`） |
| `kernel.asm` | attention 的迴圈，也用乘加單元 |
| `mat_mul_soft.asm` | 不用乘加單元的矩陣乘法，只用來比快慢（`--soft-mul`） |
| `stories260K.bin`、`tok512.bin` | 模型和詞表，來自 https://huggingface.co/karpathy/tinyllamas （MIT） |
| `../../scripts/make_tinylm.py` | 把模型轉成放進 SDRAM 的檔案。裡面的 `class Model` 是標準答案，每一步在算什麼、檔案格式都寫在那裡 |

## 怎麼跑

```bash
just os-multitask --demo main      # OS：彩虹貓、Bad Apple、TinyLM、Padoru；`--demo tinylm` 只有 TinyLM
cp build/hex/tests/os_multitask/main.hex build/hex/main.hex   # 會蓋掉原本的 main.hex
just build && just program
just tinylm-data                   # 轉檔並放進 SDRAM 的 32 MB 處，Bad Apple 在它前面
```

`SW1`、`SW0` 撥到 `10`。還沒放權重時顯示 `LOAD SDRAM`，放好就自己開始。斷電或重新燒錄後要再放一次。

## 做法

- **全部用整數**。權重是 int8，每一列有自己的位移。和浮點數的原版比，選出的第一名有 96% 相同，loss 從 0.779 變成 0.793。
- **權重在 SDRAM 裡是 int8，一個字放 4 個**，由乘加單元自己讀。一次乘加平均不到 2 拍；用 CPU 的 `fxmul` 要約 53 拍。
- **只記得前面 64 個 token**，loss 多 0.03。記得的 key、value 共 20 KB，已經是主記憶體放得下的上限：7 塊在程式碼那 64 KB 裡，3 塊在 heap。
- **`setup` 之後不配置記憶體**，因為 OS 還沒有 GC。
- 要當 task 2：只有它的 heap 夠大（12 KB，見 `docs/os.md` 3e）。
- 下一個 token 照機率抽（溫度 0.8），機率不到第一名 5% 的不選。亂數的種子是權重放好的時間，所以每次的故事不同。

測試是 `just os-multitask lm_steps lm_pieces`：512 個分數要和 `class Model` 完全一樣。

## 多快

一個 token 要幾個時脈（2026-12-27，RTL 模擬量的；已經記得 64 個 token，也就是最慢的情況；只有這一支在跑）：

| | 改之前的 compiler | 12/27 的 compiler |
| --- | --- | --- |
| 軟體乘法（`--soft-mul`） | 23,655,349 | 21,238,726 |
| 硬體的乘加單元 | 6,485,223 | 4,321,300 |

兩個一起快 5.5 倍：25 MHz 下從 0.95 秒變成 0.17 秒。三支程式一起跑時 TinyLM 分到約四成的 CPU，所以估計一個 token 約 0.4 秒。

現在的時間花在：attention 的分數 33%、加權 18%、矩陣乘法 12%、`norm!` 9%、`gate!` 9%。矩陣乘法從 1,363 萬拍變成 53 萬拍，不是瓶頸了。

FPGA 多用的資源：邏輯 6,607 → 7,719 個 LE，9-bit 乘法器 8 → 18，M9K 172 → 173；最慢情況的 setup slack 7.0 ns。
