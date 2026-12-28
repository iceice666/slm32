# 專案結構與工具流程

模擬用 Icarus Verilog，合成用 Quartus Prime Lite。Quartus 不支援 macOS，所以模擬要在 macOS 和 Linux 上都能跑，合成和燒錄只在 Linux（或 Windows）上做。兩邊讀同一份 `rtl/`，不需要各自維護一份程式。規格見 [spec.md](spec.md)。

## 目錄

```text
slm32/
├── rtl/                 手寫、可合成的 Verilog，Icarus 和 Quartus 都讀
│   ├── top/             頂層 nyancat_top、clk_gen、reset 產生
│   ├── cpu/             CPU 核心、主記憶體
│   ├── display/         vga_timing、frame buffer 和交換、調色盤
│   ├── mac/             乘加單元，給 TinyLM 用（X3）
│   ├── sdram/           SDRAM 控制器、CPU 讀取的路徑、JTAG 載入器（X2）
│   └── io/              I/O 周邊、匯流排解碼器
├── ip/                  只給 Quartus 的：產生的 PLL，和 Intel 原語的手寫外殼 `jtag_vjtag`
├── sim/
│   ├── tb/              testbench，檔名 tb_<模組>.v
│   ├── lib/             共用的 testbench 工具（.ppm 輸出這類）
│   ├── models/          只給模擬用的替身：取代 ip/ 裡的模組，模組名稱和 IP 一樣
│   ├── ip-models.f      （需要時才建）要拿來模擬的 Quartus 產生模型清單
│   ├── golden/          標準答案：答案圖（.ppm）和 testbench 讀的測資檔（.csv），進版控
│   └── out/             模擬輸出（.vvp、.vcd、.ppm），不進版控
├── tools/               電腦上跑的 Rust 工具，一個 Cargo workspace（Cargo.toml 在這一層）
│   ├── isa/             SLM32 指令集的共用定義（opcode、指令編解碼、tag），下面三個工具都用
│   ├── asm/             assembler
│   ├── emu/             SLM32 模擬器（不叫 sim，因為 sim/ 是 testbench）
│   ├── lispc/           Lisp compiler
│   ├── ide/             SLM32 IDE：網頁上的編輯器和除錯器，呼叫 asm、emu 的函式庫
│   └── target/          cargo 的編譯輸出，不進版控
├── sw/                  在 SLM32 上跑的程式
│   ├── os/core/         OS 核心（開機、排程器、task 切換、系統呼叫），Lisp 和組合語言
│   ├── os/io/           OS 的 I/O 程式（按鈕、七段），還沒寫
│   ├── nyan/            彩虹貓，組合語言
│   ├── tinylm/          TinyLM，Lisp；最內層的迴圈是組合語言
│   ├── badapple/        Bad Apple 播放程式，Lisp
│   ├── padoru/          Padoru 的說明；播放程式用 badapple/ 的
│   └── tests/           測試用的程式
│       ├── cpu/         CPU 指令測試程式：每條指令、每種 trap 各一支，各自組譯成一份 .hex
│       ├── os/          OS 的測試：假的彩虹貓加上真的 OS，在模擬器上跑
│       ├── os_multitask/ 多工的測試，在模擬器和 RTL 上都跑
│       └── bench/       量硬體乘法的程式：矩陣乘法，軟體乘法和 `fxmul` 各一版
├── scripts/             轉檔工具：GIF 轉組合語言（`make_nyan.py`）、Bad Apple 壓縮（`make_badapple.py`）、語言模型轉檔（`make_tinylm.py`）、Padoru 轉檔（`make_padoru.py`）；`load_sdram.tcl` 把檔案寫進板子的 SDRAM
├── build/               assembler、compiler、轉檔工具產生的檔案，不進版控
│   ├── asm/             中間產物：GIF 工具和 Lisp compiler 輸出的組合語言
│   └── hex/             main.hex（OS 加所有程式）；tests/cpu/<名稱>.hex（每支指令測試程式一份）
├── playground/spade/    Spade 草稿區：先用 Spade 驗證想法再手動翻成 Verilog
├── quartus/             nyancat.qpf、nyancat.qsf、nyancat.sdc；建置輸出不進版控
├── docs/
├── justfile             常用指令
└── flake.nix            開發環境（Icarus、GTKWave、Surfer、Verilator、Python、just，以及給 assembler、模擬器用的 Rust）；`.#spade` 另外加 Spade 工具
```

`rtl/` 照功能分資料夾：`top/` 放把各部分接起來的頂層和時脈、reset，`cpu/` 放 CPU 和主記憶體。

## 軟體的目錄

- **OS 核心和 OS 的 I/O 程式分開**：`sw/os/core/` 和 `sw/os/io/`。
- **Rust 工具的測試放在每個工具的 `tests/` 資料夾**，不寫成 `src/` 裡的 `#[cfg(test)]`。代價是測試只能用 crate 公開的函式庫介面，呼叫不到私有的函式，所以工具寫成 `src/lib.rs` 加一個很薄的 `main.rs`，要測的部分設成 `pub`。
- **工具放在同一個 workspace**：[assembler](assembler.md)、[模擬器](emulator.md)、[Lisp compiler](lispc/README.md) 共用 SLM32 指令集的定義，所以那段程式自己是一個 crate（`isa`）：opcode、指令的編碼和解碼、tag 這些型別。目前是手寫的，從規格檔讀編碼還沒做。workspace 放在 `tools/` 底下而不是 repo 最上層，最上層才不會多出 `Cargo.toml`、`Cargo.lock`、`target/`，和 Quartus、Icarus 的檔案混在一起。

### 產生的檔案不進版控

assembler 產生的 `.hex`，和 GIF 工具、Lisp compiler 產生的組合語言，都不進版控，放在 `build/`，要用時由 `just` 現場產生。

- 好處：產生的檔案永遠和原始碼一致。OS 和所有程式組成同一份 `main.hex`，如果進版控，幾乎每次改動都會動到這份檔案。
- 代價：每台要模擬或合成的電腦都要能編譯 assembler。Linux 上的 Quartus 機器要有 nix（或 Rust）；在 Windows 上跑 Quartus 要自己裝 Rust。`just sim`、`just build` 之前要先跑一次 assembler（見「還沒做的事」）。

沒選的做法：`.hex` 進版控。拿到 repo 就能模擬和合成，不需要 Rust；但改了程式忘記重新組譯時，`.hex` 會和原始碼對不上。

### CPU 指令測試程式

CPU 的指令測試程式放在 `sw/tests/cpu/`，一支程式一個檔案，各自組譯成 `build/hex/tests/cpu/<名稱>.hex`，不和 OS、其他程式合在一起。模擬器和 CPU 的 testbench 都讀這份 `.hex`。

放在 `sw/` 而不是 `sim/` 旁邊：所有在 SLM32 上跑的原始碼都在 `sw/`，用同一條 `just` 指令組譯；`sim/` 裡只有 Verilog。代價是 testbench 和它讀的程式在不同的資料夾。

testbench 用 `$readmemh` 讀 `build/hex/...` 的路徑，相對於 repo 根目錄（見「指令」最後一段）。

## 兩邊通用的規則

| 規則 | 原因 |
| --- | --- |
| 一個檔案一個模組，檔名和模組名稱一樣（`vga_timing` 放在 `vga_timing.v`） | 找檔案、寫 `.qsf` 檔案清單都靠檔名 |
| 只用 Verilog-2001 | Quartus Lite 預設用 Verilog-2001 解析；`just` 呼叫 Icarus 時加 `-g2001`，Icarus 接受的語法 Quartus 也接受 |
| `rtl/` 不直接例化 Intel 原語（`altpll`、`altsyncram` 這類） | Icarus 沒有 Intel 的模擬庫。IP 一律放在 `ip/`，模擬時由 `sim/models/` 的同名替身取代；記憶體用 HDL 寫法讓 Quartus 推斷成 M9K |
| `rtl/` 不放只能模擬的語法（`#` 延遲、`$display`） | Quartus 合成時會忽略，模擬和上板的行為就不一樣 |
| `sim/` 的東西不加進 `.qsf` | 替身和 testbench 不能合成 |

### IP 和模擬替身

Quartus 的 IP 放 `ip/<名稱>/`，由 Quartus 產生，`.qsf` 用 `QIP_FILE` 引入產生出來的 `.qip`。現在只有 PLL；`jtag_vjtag` 是手寫的外殼。產生的檔案全部進版控，因為 macOS 沒有 Quartus，不能重新產生。

模擬時有兩種做法，同一個模組只能選一種：

- 手寫替身：`sim/models/` 放一個同名、只描述行為的替身。例如 `clk_gen` 裡例化 PLL 模組 `pll_main`：合成時這個名字對到 `ip/pll_main/`，模擬時對到 `sim/models/pll_main.v`（直接產生 25 MHz 時脈的行為模型）。PLL 用這種。
- 用 Quartus 產生的模擬模型：把要用的檔案路徑（相對於 repo 根目錄，一行一個，`#` 開頭是註解）寫進 `sim/ip-models.f`，`just sim` 會一起編。目前沒有模組用這種。

### 檔案清單

| 工具 | 怎麼知道要編哪些檔 |
| --- | --- |
| Icarus | `just sim` 自動抓 `rtl/`、`sim/lib/`、`sim/models/` 底下所有 `.v` 和 `sim/ip-models.f` 列的檔案，再加上指定的 testbench；用 `-s` 指定 testbench 為最上層，沒用到的模組不會展開。新增檔案不用改任何清單 |
| Quartus | `quartus/nyancat.qsf` 的「Source files」區塊，一個檔案一行 `VERILOG_FILE`，路徑相對於 `quartus/`。新增 `.v` 時在同一個 commit 加這一行 |

## Spade 草稿區

`playground/spade/` 是選用的草稿區：可以先用 Spade 寫模組、跑測試確認會動，再翻譯成 Verilog 放進 `rtl/`。它不在 `rtl/`、`sim/` 底下，所以 `just sim`、`just lint` 和 Quartus 都不會讀到。編譯器產生的 `build/spade.sv` 不進版控，也不要複製到 `rtl/`。細節見 [playground/spade/README.md](../playground/spade/README.md)。

## 指令

先進模擬環境：`nix develop`，或裝了 direnv 就 `direnv allow`。

| 指令 | 做什麼 | 平台 |
| --- | --- | --- |
| `just` | 列出所有指令 | 全部 |
| `just sim tb_vga_timing` | 編譯並執行 `sim/tb/tb_vga_timing.v`，輸出在 `sim/out/tb_vga_timing/` | macOS、Linux |
| `just sim-all` | 跑 `sim/tb/` 裡每個 `tb_*.v` | macOS、Linux |
| `just lint` | 用 Icarus 檢查 `rtl/` 全部的語法；`just lint 1` 再加跑 Verilator | macOS、Linux |
| `just wave tb_vga_timing` | 用 GTKWave 開波形；`just wave tb_vga_timing surfer` 改用 Surfer | macOS、Linux |
| `just clean` | 刪模擬輸出 | 全部 |
| `just spade test` | 在 `playground/spade/` 跑 `swim test`（`just spade build` 只編譯）；要先進 `nix develop .#spade` | macOS、Linux |
| `just build` | Quartus 完整編譯 | Linux（需要 Quartus 在 PATH） |
| `just program` | 用 USB-Blaster 燒錄 `output_files/nyancat.sof` | Linux（需要 Quartus 在 PATH） |
| `just clean-quartus` | 刪 Quartus 建置輸出 | 全部 |

testbench 裡的檔案路徑（`$dumpfile`、`$fopen` 寫 `.ppm`、`$readmemh`）都相對於 repo 根目錄，因為 `just sim` 在根目錄執行 `vvp`。輸出請寫到 `sim/out/<testbench>/`。

## 還沒做的事

- `justfile` 加組譯的指令，讓 `just sim`、`just build` 先跑 assembler。`just clean` 也要一起刪 `build/`。
- 腳位取自第三方 GitHub 上的 Terasic System Builder `.qsf` 副本，還沒逐一對照 DE10-Lite User Manual 的腳位表。

記憶體初始化檔用 `.hex`，是 `$readmemh` 的格式（一行一個十六進位值，可以用 `//` 註解），不是 Intel HEX；不要在 Quartus 的 IP 設定裡把它當成 memory initialization file 指定。Icarus 讀不了 `.mif`，Quartus 合成支援 `$readmemh`（[Intel 文件](https://www.intel.com/content/www/us/en/docs/programmable/683283/18-1/initial-constructs-and-memory-system-tasks.html)），所以同一份檔案兩邊都能用。
