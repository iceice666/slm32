# SLM32

在 Terasic DE10-Lite（MAX 10 10M50）上用 Verilog 實作的 32 位元堆疊機 CPU，指令集是自己設計的 SLM32。CPU 上跑一個小 OS，用 vblank 中斷輪流執行最多 4 個程式：彩虹貓、Bad Apple、TinyLM、Padoru。每個程式有自己的畫面，經 VGA 輸出，用開關切換要看哪一個。

軟體工具也在這個 repo 裡：assembler、模擬器、Lisp compiler，和網頁上的 IDE。

不用板子也能試：打開 [SLM32 IDE](https://slm32.justaslime.dev/ide/)，在瀏覽器裡寫組合語言、Lisp 或積木，逐步執行。

## 有什麼

- **CPU**：多週期 FSM、兩格 TOS cache、trap 和 vblank 中斷、硬體乘法（`fxmul`）。
- **顯示**：VGA 640×480 @ 60 Hz；每個 task 有兩張 160×120、16 色的 frame buffer，放大 4×4。
- **SDRAM**：自己寫的控制器，資料從電腦經過 USB-Blaster 放進去。
- **乘加單元**：自己從 SDRAM 讀權重做矩陣乘法，給 TinyLM 用。
- **OS**：搶占式多工，最多 4 個 task；一個 task 出錯只結束它自己。
- **程式**：[彩虹貓](sw/nyan/README.md)、[Bad Apple](sw/badapple/README.md)（160×120、30 fps）、[TinyLM](sw/tinylm/README.md)（26 萬個參數的語言模型）、[Padoru](sw/padoru/README.md)（160×120、15 fps、16 色）。
- **工具**：Rust 寫的 assembler、模擬器、Lisp compiler 和 [IDE](tools/ide/README.md)。

前三支程式一起在板子上跑過，Padoru 只在模擬裡跑過。還沒做的是 GC、stack 的哨兵、模擬硬體沒做的指令，以及中斷裡的按鈕和七段，進度見 [docs/os.md](docs/os.md)。

## 開發環境

模擬用 Icarus Verilog，合成和燒錄用 Quartus Prime Lite。

- 模擬：macOS 和 Linux 都可以，工具的版本由 `flake.nix` 鎖定。
- 合成、燒錄：只在 Linux（或 Windows）上做，Quartus 要在 `PATH` 裡。

```bash
nix develop      # 裝了 direnv 的話，改用 direnv allow
```

Intel Mac 不在 flake 支援範圍內，請用 Homebrew 裝 Icarus Verilog。

## 在板子上跑

```bash
just os-multitask --demo main      # 編譯 OS 和四支程式
mkdir -p build/hex
cp build/hex/tests/os_multitask/main.hex build/hex/main.hex
just build && just program         # 需要 Quartus
```

Bad Apple、TinyLM 和 Padoru 的資料要另外放進 SDRAM，做法見它們的 README。

`SW1`、`SW0` 選要看哪個程式的畫面，`KEY0` 是 reset。

## 常用指令

指令都寫在 [justfile](justfile)，在 repo 根目錄執行。

| 指令 | 做什麼 |
| --- | --- |
| `just` | 列出所有指令 |
| `just sim tb_vga_timing` | 編譯並執行一個 testbench，輸出在 `sim/out/tb_vga_timing/` |
| `just sim-all` | 跑 `sim/tb/` 裡所有 testbench |
| `just os-multitask` | 在模擬器和 RTL 上跑 OS 的測試 |
| `just lint` | 用 Icarus 檢查 `rtl/` 的語法；`just lint 1` 再加跑 Verilator |
| `just wave tb_vga_timing` | 用 GTKWave 開波形；最後加 `surfer` 改用 Surfer |
| `just build` | Quartus 完整編譯 |
| `just program` | 用 USB-Blaster 燒錄 |
| `just clean`、`just clean-quartus` | 刪模擬輸出、刪 Quartus 建置輸出 |

工具的測試在 `tools/` 裡用 `cargo test` 跑。

## 目錄

```text
rtl/            Verilog：cpu、display、sdram、mac、io、top
ip/             Quartus 產生的 IP
sim/            testbench、共用工具、模擬替身、標準答案
tools/          assembler、模擬器、Lisp compiler、IDE（Rust workspace）
sw/             在 SLM32 上跑的程式：OS、彩虹貓、Bad Apple、TinyLM、Padoru、測試
scripts/        轉檔工具
quartus/        Quartus 專案檔、腳位、時序約束
playground/     Spade 草稿區
docs/           規格與文件
```

每個資料夾放什麼、檔案命名、寫法規則，見 [docs/project-structure.md](docs/project-structure.md)。

## 文件

| 文件 | 內容 |
| --- | --- |
| [docs/spec.md](docs/spec.md) | 功能、模組規格、OS 和程式、時脈與記憶體、驗證 |
| [docs/slm32-v0.2.4.toml](docs/slm32-v0.2.4.toml) | SLM32 指令集的正式定義 |
| [docs/interfaces.md](docs/interfaces.md) | 模組之間每一條線的名稱、寬度和方向 |
| [docs/cpu/](docs/cpu/cpu-internals.md) | CPU 的 [FSM](docs/cpu/cpu-fsm.md)、[內部模組](docs/cpu/cpu-internals.md)、[接線](docs/cpu/cpu-interfaces.md)、[選擇碼](docs/cpu/cpu-codes.md) |
| [docs/os.md](docs/os.md) | OS 的設計和進度 |
| [docs/assembler.md](docs/assembler.md)、[docs/emulator.md](docs/emulator.md)、[docs/lispc/](docs/lispc/README.md) | 各工具的設計 |

## 致謝

- [f74146149](https://github.com/F74146149)：主記憶體、時脈和 reset（`main_ram`、`clk_gen`、`reset_gen`）。
- [vcbdj](https://github.com/kevinde4u5wshrs)：匯流排解碼器和 I/O 周邊（`bus_decoder`、`io_periph`）。
- SoL_Papaver：VGA 時序（`vga_timing`）。
- Nyan Cat 原作：Chris Torres。
- TinyLM 的模型和詞表：[karpathy/tinyllamas](https://huggingface.co/karpathy/tinyllamas)（MIT）。
