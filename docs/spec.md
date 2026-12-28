# SLM32 堆疊機與多工 OS：規格

[Brian Duan](https://github.com/iceice666)

本檔是硬體、OS 和程式的規格。寫「還沒定」的地方都還沒決定。

相關文件：

- [介面關係圖與接線表](interfaces.md)：每一條線的名稱、寬度、方向
- [SLM32 v0.2.4](slm32-v0.2.4.toml)：指令集的正式定義
- [Assembler 設計](assembler.md)：組合語言的寫法、指示詞、怎麼產生 `.hex`
- [SLM32 模擬器設計](emulator.md)：模擬到多細、和 CPU 怎麼比對、畫面和按鈕怎麼進出
- [Lisp compiler 設計](lispc/README.md)：接受哪些寫法、各自變成哪些指令、最佳化的規定
- [專案結構與工具流程](project-structure.md)：目錄和指令

## 目標

在 DE10-Lite 上用自己寫的 Verilog 實作一顆 32 位元的堆疊機（stack machine），指令集以 SLM32 為基礎。CPU 上跑一個小 OS，用 vblank 中斷輪流執行最多 4 個程式：彩虹貓、Bad Apple、TinyLM、Padoru。每個程式有自己的畫面，用開關切換要看哪一個。

### 設計原則

- 分層：核心可以單獨運作，其他寫成延伸，依順序疊上去。
- 核心功能只用 FPGA 內部記憶體（M9K），不依賴 SDRAM。SDRAM 從 X2 才出現。
- 硬體只做軟體做不到或太慢的事：CPU、顯示、同步、暫存器。控制邏輯、七段解碼、按鈕的邊緣偵測都改由程式做。
- 每個模組都有 testbench，上板前先模擬。
- 模組之間的介面先定好，各模組可以分開開發和測試。

## 功能清單

核心 N1–N4 全部不用 SDRAM；延伸 X1–X3 依順序做。

| 編號 | 層級 | 內容 | 完成條件 |
| --- | --- | --- | --- |
| N1 | 核心 | SLM32 CPU（min profile）：多週期 FSM、TOS cache、trap。程式和資料放在 M9K | 指令測試程式在模擬和上板都通過；錯誤會觸發正確的 trap |
| N2 | 核心 | 顯示：VGA 640×480 @ 60 Hz；frame buffer 是 160×120、每像素 4-bit 調色盤索引，放大成 4×4 輸出；ping-pong 交換 | 畫面穩定，沒有撕裂 |
| N3 | 核心 | I/O：SW、KEY、HEX、LED 都對應到記憶體位址，由程式控制 | 程式能讀開關和按鈕，也能控制七段和 LED |
| N4 | 核心 | 彩虹貓程式：reset 後直接執行（bare metal），畫出會動的彩虹貓 | 貓的動畫連續播放 |
| X1 | 延伸 1 | OS 和搶占式多工：先做 OS v1，只有一個 task，開機後啟動彩虹貓；每次 vblank 中斷讀按鈕、更新七段，再回到彩虹貓；程式出錯觸發 trap 時，在七段顯示 `CAUSE`。再加排程器，最多 4 個 task，每個 task 有自己的 ping-pong frame buffer，用 2 個開關選要看哪個 | OS v1：貓的動畫播放時，按按鈕七段會跟著變；故意觸發一個錯誤，七段顯示對的 `CAUSE`。多工：切換後看到不同 task 的畫面；切回來時，背景 task 的動畫已經往前走 |
| X2 | 延伸 2 | Bad Apple：影格存在 SDRAM，由程式讀出來播放 | 影片連續播放；160×120、30 fps |
| X3 | 延伸 3 | TinyLM：用 Lisp 寫的很小的語言模型，把產生的文字顯示在畫面上 | 能產生並顯示文字。26 萬個參數 |

只做到核心，是「自己的 CPU 跑彩虹貓」；做到 X1 才有 OS 和多工。彩虹貓等交換時是自己讀記號，不靠中斷（[interfaces.md](interfaces.md) 的 P6），所以不開中斷也能直接跑。

程式用什麼語言寫：

- **Bad Apple 播放程式和 TinyLM 用 Lisp**，最內層的迴圈用組合語言。
- **核心的程式用組合語言**：彩虹貓（N4）、N3 的 I/O 程式。核心不靠 Lisp compiler。
- **在 trap 裡執行的程式可以用 Lisp 寫，但只能用一部分寫法**：trap 的 handler、UNIMPL 的模擬、GC、排程器可以用 Lisp；trap 的進出（包括換到 OS 的 stack、存下和讀回暫存器）和幾個讀寫暫存器的小函式仍用組合語言（`tools/lispc/rt/handlers.asm` 和 OS 的小函式）；切換 task 由 Lisp 改寫存下的暫存器（[os.md](os.md) 第 9c 題）。為什麼：想在模擬器上寫、測 OS，也能用 IDE 的積木，少掉手寫組合語言的麻煩。
  - 有兩件事要特別處理：
    - 在 trap 裡再觸發一次 trap，CPU 會 HALT。所以 trap 裡的 Lisp 不能配置記憶體（`cons`、會抓變數的 `lambda`、被抓又被 `set!` 的變數、用到外面變數的 named let 都會配置），要用 `min-profile` 編、不能用 `/`、`mod`（這些 `[opt]` 指令 CPU 沒做，會觸發 UNIMPL；`*` 可以用），也不能出現型別錯誤或 overflow。違反時模擬器會 double fault（狀態碼 1），用 `emu --min` 跑和 min 版 CPU 一樣；但只抓得到測試有跑到的路徑。
    - 切換 task 要換掉整個 stack。trap 一進來、還沒推東西之前，組合語言先存下被中斷的 task 的狀態、換到 OS 的 stack，Lisp 的 frame 都在 OS 的 stack 上；切換 task 時 Lisp 改寫存下的狀態，trap 的出口再把它換上去。
  - 代價：寫 handler 的人要記得這些限制，compiler 不檢查；handler 用到 OS 的全域變數時要自己換 `GB`（[os.md](os.md) 第 9b 題）；比手寫的組合語言慢。
  - 沒選的做法：一律用組合語言。限制最少、最快，但 OS 只能手寫組合語言，也不能用積木。
- 代價：Lisp 程式比手寫的組合語言慢；FIXNUM 只有 29 位元，Lisp 程式不能直接拿一個完整的 32 位元的字（8 個像素），要拆成兩個 16 位元來讀寫，寫法見 [lispc/codegen.md](lispc/codegen.md) 的「32 位元的字」。

## 使用的 I/O

核心用到開關、按鈕、七段、LED 和 VGA。X2 再加上 SDRAM。

| 裝置 | 訊號 | 用途 |
| --- | --- | --- |
| 滑動開關 | `SW[9:0]` | 程式從記憶體位址讀。X1 用 `SW1`、`SW0` 選 VGA 顯示哪個 task |
| 按鈕 | `KEY0` | 硬體 reset（按下為低電位）：整台機器從頭開機 |
| 按鈕 | `KEY1` | 程式從記憶體位址讀（按下為低電位）。邊緣偵測由軟體做 |
| 七段顯示器 | `HEX5`–`HEX0` | 程式寫記憶體位址來控制，每個七段一個暫存器。七段編碼、二進位轉十進位都由軟體做 |
| LED | `LEDR[9:0]` | 程式寫記憶體位址來控制 |
| VGA | `VGA_R/G/B[3:0]`、`VGA_HS`、`VGA_VS` | 畫面輸出，每個顏色 4 bit |
| SDRAM | `DRAM_*`（16-bit 資料、13-bit 位址、2-bit bank） | 唯讀的大資料：Bad Apple 影格（X2）、TinyLM 權重（X3） |

各個程式用哪些開關和按鈕、七段和 LED 顯示什麼，由程式決定，見各程式的 README。

## 系統方塊圖

![系統方塊圖 · 框線顏色代表模組所屬的部分，虛線框內是延伸功能 X2、X3](block-diagram.svg)

每一條線的名稱、寬度和方向見[介面關係圖與接線表](interfaces.md)。

資料怎麼流：

1. CPU 從主記憶體（M9K）取指令執行。程式碼、stack、heap 都在 M9K。
2. 程式需要影格或權重時，CPU 從 SDRAM 讀，讀的時候停下來等。
3. 程式透過 I/O 周邊讀 SW、KEY，寫 HEX、LED。
4. 程式把像素寫進目前 task 的背面 buffer，一次寫入是橫向相鄰的 8 個像素。8 張 frame buffer 是 4 個 task × ping-pong。
5. 顯示端把 `vga_timing` 的螢幕座標除以 4，讀出「顯示中的 task」的正面 buffer，經過調色盤送到 VGA。
6. 每張畫面掃完時，`vga_timing` 送出 vblank。frame buffer 在這時候把請求交換的 task 對調；I/O 周邊記下「vblank 待處理」，CPU 進入中斷。

## 模組規格與介面

最重要的介面只有一個：**CPU 對外只有一組記憶體匯流排，再加上中斷的兩條線。** 主記憶體、frame buffer、SDRAM、開關和七段，對程式來說都是記憶體位址，用一般的 load、store 指令存取。所以每個周邊只要回答同一個問題：「CPU 讀或寫我的位址時，我要做什麼」。

| 模組 | 主要輸入 | 主要輸出 | 說明 |
| --- | --- | --- | --- |
| `clk_gen` | `CLOCK_50` | `clk`（25 MHz）、`locked` | 包一個 Intel PLL IP |
| `cpu` | 讀回資料、「等一下」、vblank 待處理 | 位址、寫入資料、讀取請求、寫入請求、「已接受中斷」、「已停機」 | SLM32-min。多週期 FSM，不做 pipeline；兩格、可以是空的 TOS cache（見 [cpu-internals.md](cpu/cpu-internals.md)）；trap、`status` 暫存器、中斷進入。加法器不限定數量，需要的地方就放一個；全機一個 barrel shifter，固定量的移位直接用接線。`in`、`out` 不實作，當成 UNIMPL |
| `main_ram` | 位址、寫入資料、寫入請求 | 讀回資料 | M9K。程式碼、stack、heap、全域區共用同一個位址空間。用 `$readmemh` 讀 assembler 產生的 `.hex` 當初始內容。M9K 是同步讀取，資料晚一拍出來 |
| `reset_gen` | `KEY0`、`locked`（都是非同步） | reset | 把「`KEY0` 按下或 PLL `locked` 還沒拉高」用 2 級正反器同步成內部的 reset |
| `bus_decoder` | CPU 的位址和讀寫請求；各對象的讀回資料；`sdram_bridge` 的「等一下」 | 給各對象的讀寫請求；給 CPU 的讀回資料和「等一下」 | 看位址決定這次讀寫是給主記憶體、frame buffer、SDRAM 還是 I/O，並把被選到的對象的資料送回 CPU。資料晚一拍，所以「選誰」也要記一拍 |
| `io_periph` | `SW`、`KEY1`（非同步）、匯流排、vblank 脈波、「已接受中斷」、「已停機」、4 個交換記號 | 讀回資料、`HEX0`–`HEX5`、`LEDR`、vblank 待處理、「目前 task」、「顯示中的 task」、「請交換」 | 程式讀寫的暫存器全部在這裡：SW、KEY 的 2 級正反器同步；HEX、LED 暫存器；vblank 待處理位元；和畫面有關的三個暫存器，用線接到 `frame_buffer`。讀回資料和 M9K 一樣晚一拍 |
| `vga_timing` | reset | `x[9:0]`、`y[9:0]`、`active`、`hsync`、`vsync`、vblank 脈波 | sync 為負極性；vblank 在可見區域結束時（第 480 行畫完、進入垂直遮沒區）出一個脈波，和舊版的 `frame_tick` 是同一個時間點 |
| `frame_buffer` | 寫像素的位址和資料、「目前 task」、「顯示中的 task」、「請交換」、vblank 脈波、`x`、`y` | 調色盤索引 `idx[3:0]`、4 個交換記號 | 8 張 M9K buffer（4 個 task × ping-pong），每張 160×120 × 4 bit，排成 2,400 個 32 位元的字，一個字是橫向相鄰的 8 個像素。寫入一律進「目前 task」的背面；讀出一律讀「顯示中的 task」的正面，座標是螢幕座標右移 2 位（每個邏輯像素放大成 4×4）。收到「請交換」只記下記號，等 vblank 脈波才把正面和背面對調。在匯流排上只能寫，不能讀 |
| `palette` | `idx[3:0]` | `rgb[11:0]` | 一組固定的 16 色，寫死在硬體裡，所有 task 共用。輸出到 `VGA_R/G/B`，非 active 區域輸出黑色。M9K 讀取會晚一拍，`hsync`、`vsync`、`active` 要延遲同樣的拍數再送出去，這個對齊在 `vga_display` 裡處理 |
| `sdram_ctrl`（X2） | 32 位元字的編號、讀寫請求（`sdram_bridge` 和 `sdram_loader` 兩邊） | 32 位元的資料、`done`、`DRAM_*` | 自己寫的控制器，因為 Quartus 25.1 拿掉了 Intel SDRAM Controller IP。負責初始化、refresh、一次讀寫兩格 16 位元。和 CPU 同一個 25 MHz |
| `sdram_loader`（X2） | JTAG（`ip/jtag_vjtag` 包 Intel 的 `sld_virtual_jtag`） | 給 `sdram_ctrl` 的讀寫請求 | 電腦用 `just load-sdram` 把資料放進 SDRAM，再讀回來比對 |
| `sdram_bridge`（X2） | SDRAM 讀取請求和位址；`sdram_ctrl` 的資料和 `done` | 32 位元的資料、「等一下」；給 `sdram_ctrl` 的讀取請求 | 把 CPU 的讀取交給 `sdram_ctrl`。資料回來之前拉著「等一下」，CPU 停住。不做 cache |
| 頂層 `nyancat_top` | 板上腳位 | 板上腳位 | 把上面的模組接起來；腳位對應 |

共同規則：

- 核心的模組全部用同一個 25 MHz 的時脈 `clk`，它同時是 VGA 的像素時脈。核心功能沒有跨時脈域的訊號。
- 匯流排的節奏：CPU 送出讀取請求，下一拍看「等一下」。是 0 就拿讀回資料；是 1 就停在原地，等它變 0 的那一拍再拿。主記憶體和 I/O 永遠下一拍就給資料，不用管這條線。只有 `sdram_bridge` 會拉它。
- 匯流排只做 32 位元整字的讀寫，沒有 byte enable。8、16 位元的存取（`load_8`、`store_16` 這類）在 min profile 是 UNIMPL，由軟體模擬。
- 硬體沒實作的指令一律觸發 UNIMPL trap，由軟體模擬。這樣同一份 binary 在 min 和完整版 CPU 上都能跑，差別只有速度。
- reset：內部 reset 為高電位有效、同步 reset。`reset_gen` 把「`KEY0` 按下或 PLL `locked` 還沒拉高」合成 reset 請求，用 2 級正反器同步後給所有模組。
- 非同步的輸入（SW、`KEY1`）只在 `io_periph` 裡同步一次，其他模組拿到的都是同步後的值。

### SLM32 為這個專案補的部分

指令集以 SLM32 v0.2 為基礎，用 SLM32-min profile。下面的修改已寫成 [SLM32 v0.2.4](slm32-v0.2.4.toml)（前七點是 v0.2.1 加的，接著兩點是 v0.2.2 加的，再一點是 v0.2.3 加的，最後八點是 v0.2.4 加的），encoding 不變，也沒有新增 opcode。指令的細節以那份檔案為準。

1. **新增 cause `vblank` = `00010000`**：進入點照舊是 `TVEC + 4 × cause`。
2. **新增系統暫存器 `status` = `1001`**：bit 0 是 IE（中斷開關），可讀可寫，reset 後是 0；bit 1 唯讀地顯示 `in_trap`。開關中斷用現有的 `rdreg`、`wrreg`。
3. **接受中斷的條件**：一條指令做完、下一條還沒開始時，「vblank 待處理」、「IE = 1」、「`in_trap = 0`」三個條件都成立。
4. **進入中斷**：`CAUSE = vblank`；`EPC` 指向下一條還沒執行的指令；`PC = TVEC + 4 × vblank`；`in_trap = 1`；同時通知周邊清掉「vblank 待處理」。用 `iret` 返回。
5. **在 trap 裡時，vblank 先等**：GC 或 UNIMPL 模擬執行時，vblank 只記下來，等 `iret` 後再處理。這不算巢狀錯誤，不會 HALT。真正的巢狀錯誤照舊 HALT。
6. **`HL`、`GB` 必須可寫**：v0.2 允許 min profile 把它們做成唯讀常數，但每個 task 有自己的 heap 和全域區，切換 task 時要換掉這兩個暫存器。`TVEC` 全系統只有一個，可以維持唯讀。
7. **TOS cache 對軟體不可見**：`rdreg sp`、`wrreg sp` 的一致性由硬體負責。

下面兩點是 v0.2.2 加的：

1. **reset 後的狀態**：`TVEC` 固定是 0，做成唯讀。reset 後 `PC` = 0，也就是把 reset 當成第 0 號進入點；位址 0 放一條 `jmp` 跳到開機程式。`SP` 的 reset 值是 `0x0001_0000`，stack 往高位址長。IE 和 `in_trap` 都是 0。其他暫存器由開機程式自己設。
2. **`in`、`out`**：硬體不實作，觸發 UNIMPL。之後 OS 可以在 handler 裡給它們意義，例如讓 `out` 變成「在畫面上印一個字」。

下面一點是 v0.2.3 加的：

1. **`pushi` 的運算元改標 `S16`**：`pushi` 的立即值本來就是有號數，原本標的 `U16` 只表示寬度。assembler 把規格檔當指令表讀，改標之後才分得出 `pushi -1` 合法、`jmp -4` 不合法。只改標示，CPU 不受影響。理由見 [assembler.md](assembler.md)。

下面八點是 v0.2.4 加的。它們補的是規格檔原本沒寫清楚的地方；CPU 和模擬器要做得一模一樣，所以每一點都要有確定的答案：

1. **`SP` 指下一個空格**：push 是「寫在 `SP`，然後 `SP` 加 4」，stack 最上面的值在 `SP − 4`。reset 值 `0x0001_0000` 就是第一個值的位置；stack 的範圍是「底到 `SP`，不含 `SP`」，GC 照這個範圍掃；`call` 時新的 `FP` 就是當時的 `SP`。`rdreg sp` 讀到的是這條指令執行前的 `SP`。沒選的做法是 `SP` 指最上面的值：比較直覺，但 `0x0001_0000` 那格永遠空著，範圍的兩端都要加 4。CPU 內部有 TOS cache，用哪種指法都可以，只要 `rdreg sp`、`wrreg sp` 給出約定的值。
2. **`FP` = 0 代表沒有 frame**：reset 後 `FP` = 0，OS 啟動新 task 時也設成 0。`ret` 先看 `FP`，是 0 就觸發 BAD_FRAME，什麼都不動。`call` 會把舊的 `FP` 存進 frame，所以最外層的函式回傳後 `FP` 自動變回 0。代價是一個「是不是全 0」的比較。OS 可以把 BAD_FRAME 當成「這個 task 做完了」。沒選的做法是硬體不檢查：`main` 回傳時 CPU 會把不相干的資料當成位址跳過去。
3. **`ldarg`、`starg` 每次讀 `argc` 來檢查**：`argc` 存在 frame 裡，所以這兩條指令各讀兩次記憶體。這是最單純的 FSM，先這樣做。之後再讓 CPU 自己記一份 `argc`（軟體看不到，和 TOS cache 一樣），省掉一次讀取；那份副本在 `call`、`ret`、`wrreg fp` 時都要更新，`tailcall` 的 handler 用軟體改了記憶體裡的 `argc` 時也要跟上。沒選的做法是硬體不檢查：參數個數不對時板子上不會 trap。
4. **不認得的 opcode 一律 UNIMPL**：規格檔沒定義的 opcode 和沒實作的 `[opt]` 指令走同一條路。解碼器只要一條規則；handler 本來就要讀出指令來解碼，認得的就模擬，不認得的就結束那個 task。代價是 `CAUSE` 分不出「不是指令」和「沒實作」。沒選的做法是另外觸發 INVALID：解碼器要多一張「有定義但沒做」的清單。
5. **其他沒寫到的錯誤情況**：`rplaca`、`objref`、`closureenv` 這類指令拿到型別不對的值，觸發 TYPE_ERROR，和 `car`、`cdr` 一樣；在 trap 裡執行 `trap` 指令和在 trap 裡出錯一樣，HALT；不在 trap 裡執行 `iret` 不檢查，等於跳到 `EPC`；保留的系統暫存器編號觸發 INVALID；指令裡沒用到的 bit 硬體不看。
6. **`ldenv`、`stenv`、`makeclosure` 硬體只檢查 tag**：`ENV` 是不是 object 看最低 3 bit 就知道，不用讀記憶體；是不是 environment 這一種 object 寫在 header 裡，要多讀一次。常見的錯誤是環境是 NIL，只看 tag 就抓得到。種類不對只會來自 compiler 或 OS 的 bug，由模擬器檢查。代價是板子上 `ENV` 裡放了別種 object 時不會 trap。
7. **位元組順序是小端**：一格 32 位元佔 4 個位址，最低的位址對應最低的 8 位元，和 x86、ARM、RISC-V 一樣。`load_8` 這類指令在 min 版是 UNIMPL，硬體現在不受影響；模擬器、OS 的 handler 和之後做進硬體的人要用同一個答案。SDRAM 的兩格 16 位元也是低位址放低位，整台機器一致。
8. **`tailcall` 時 `FP` 跟著 frame header 移**：參數放在 `FP` 下面，header 在 `FP` 上面。規格檔原本同時寫了「`FP` 保持不變」和「新的 argc 可以和原本不同，header 整體位移」，參數變多時兩句不能同時成立。改成：frame 的底（`FP − 4 × 舊 argc`）不變；先讀出 saved FP、saved ENV、return PC，再由低往高把新參數搬到底開始的位置；`FP` = 底 + 4 × 新 argc，在那裡寫回 header，argc 改成新的；`SP` = `FP` + 16；`ENV` 不變。header 裡的值不變，所以 `ret` 照樣退回底、回到原本的呼叫者。理由是 Lisp compiler 只有呼叫別的函式（互相遞迴、把下一步當參數傳）才用 `tailcall`，自己呼叫自己用 `starg` 加 `jmp`，所以 argc 通常不同。代價是每次要搬「新參數 + 3 格 header」。沒選的做法：規定新舊 argc 一樣，`FP` 真的不變，但 compiler 的用法大多不能用 `tailcall`；每個 frame 預留最多的參數格數，不用搬 header，但每次 `call` 都浪費 stack，`call`、`ret` 也要改。min 版的 CPU 把 `tailcall` 當 UNIMPL，由 OS 的 handler 照同一個定義搬。

stack 滿了硬體不擋：CPU 不知道每個 task 的 stack 到哪裡為止，push 太多會寫進相鄰的記憶體。做法是 OS 在每段 stack 的頂端放一格固定的值（哨兵），每次切換 task 時檢查它還在不在，不在就結束那個 task；記憶體排成每個 task 的 stack 上面接它自己的 heap，先被蓋掉的就是它自己的資料。代價是最晚要到下一次切換才發現。沒選的做法是加一個「stack 上限」的系統暫存器，硬體每次 push 都比：錯誤當場抓到，但要改指令集、多一個比較器，handler 開始執行時 stack 還是滿的。核心的 OS v1 只有一支程式，X1 多工才需要這個。

CPU 的指令分兩批做：

- **第一批**：組合語言程式用得到的全部。包括 stack 和常數、raw 和 FIXNUM 的算術、tag 的操作、跳躍、`call` 和 `ret`、讀寫記憶體、frame 和全域變數、系統暫存器、trap 和中斷。彩虹貓只需要這一批。
- **第二批**：只有 Lisp 程式會用的 18 條。配置和讀寫 heap 的 `cons`、`car`、`cdr`、`rplaca`、`rplacd`、`alloc`、`allocv`、`objref`、`objset`、`objlen`、`objtype`；closure 和環境的 `makeenv`、`makeclosure`、`closureenv`、`closurecode`、`ldenv`、`stenv`、`callc`。

兩批都做好了。只有第一批的 CPU 碰到第二批的指令會觸發 UNIMPL，所以分批不用多寫任何硬體；測試程式也照這兩批分開。

設計代價：

- GC 執行超過一張畫面的時間（約 16.8 ms）時，這段時間不會切換 task，畫面會停住一下。允許在 GC 中被中斷就要保存兩份 `EPC`、`CAUSE`，trap 機制會複雜很多，所以不做。
- 切換 task 時要用 `wrreg sp` 換掉整個 stack。換之前，TOS cache 裡的值要先寫回記憶體，否則新 task 會看到舊 task 的 stack 頂端。這件事由硬體在 `wrreg sp` 裡自動處理，代價是 `wrreg sp` 最多多一次寫入（TOS cache 可以是空的，所以寫回舊 stack 就好，不用重新載入，也不用多的 FSM state）。testbench 要專門測這一點。
- `jmp`、`call`、`pushraw`、`load_abs`、`store_abs` 的立即值只有 16 位元。程式碼要放在前 64 KB。所以 I/O 暫存器排在前 64 KB 的最後一小段，一條 `load_abs` 或 `store_abs` 就碰得到；frame buffer 和 SDRAM 在 64 KB 以上，程式要先把位址放上 stack。

### 模組之間的介面

CPU 只接 `bus_decoder` 和中斷的兩條線，其他對象都接在解碼器後面。訊號的細節見 [interfaces.md](interfaces.md)。

- **`cpu` ↔ `bus_decoder`**：整組匯流排：位址、寫入資料、讀寫請求、讀回資料、「等一下」。
- **`cpu` ↔ `io_periph`**：「vblank 待處理」、「CPU 已接受，請清除」兩條訊號。待處理位元屬於周邊，要不要接受（IE、`in_trap`）屬於 CPU。兩條同一拍來時，待處理位元留著。
- **`bus_decoder`、`io_periph` ↔ `frame_buffer`**：寫像素的位址和資料從 `bus_decoder` 接到 `frame_buffer`；「目前 task」、「顯示中的 task」、「請交換」從 `io_periph` 接到 `frame_buffer`，4 個交換記號接回來。
- **`bus_decoder` ↔ `sdram_bridge`**：SDRAM 讀取請求和位址；32 位元的資料和「等一下」。
- **`vga_timing` → `io_periph`**：vblank 脈波。

### 硬體與軟體的邊界

寫程式的人可以假設下面這些事，不用處理硬體的時序問題：

- 所有 I/O 都是記憶體位址，位址見「記憶體配置」。I/O 暫存器用一條 `load_abs` 或 `store_abs` 就能讀寫。
- 程式只能寫「目前 task」的背面 buffer，不能讀回，也碰不到別的 task 的畫面。實際寫到 8 張裡的哪一張由硬體決定。
- 一次寫入是橫向相鄰的 8 個像素，不能只改其中一個。圖的位置對齊 8 的倍數最好畫；畫在任意位置的小圖，程式要自己把那 8 個像素的顏色都算出來再寫。
- 畫完一張後寫「請交換」，然後讀同一個暫存器，等記號消失再畫下一張。交換在 vblank 才生效，所以不管什麼時候寫都不會撕裂。
- 交換後拿到的背面是上上張的內容，不是剛畫好的那張。所以每張都要整張重畫，不能只改有變動的地方。
- 每個七段有自己的暫存器，互不影響。10 顆 LED 共用一個暫存器，多個 task 都要寫的話，要先約定由誰寫。OS 和程式各用哪些七段和 LED 還沒定。
- SDRAM 對程式是唯讀的。讀的時候 CPU 會停住等資料，程式看起來只是一條比較慢的 load。
- 程式看不到 TOS cache。
- SW、`KEY1` 讀到的是同步後的值。KEY 板上已有硬體防彈跳，硬體不做邊緣偵測；OS 在每次 vblank 中斷讀一次，用軟體比較前後兩次的值。一秒讀 60 次不會漏按。
- 「vblank 待處理」只有 1 bit。中斷來不及處理時，連續兩次 vblank 只會記成一次，所以 OS 不能用進中斷的次數來算時間。
- operand stack 上的 raw value 不能跨過可能觸發 GC 的指令（SLM32 的 raw value liveness rule）。這由 compiler 和寫組合語言的人保證，硬體不檢查。

## 軟體

### OS

OS 分兩步做。這一節只寫 OS 要做到什麼；怎麼做、做到哪裡見 [os.md](os.md)。

**OS v1（X1 的第一步）**：只有一個 task，就是彩虹貓。

- **開機**：reset 後先進 OS，OS 準備好彩虹貓要用的 stack，打開中斷，再讓彩虹貓開始執行。「目前 task」和「顯示中的 task」都是 0。
- **vblank 中斷**：每張畫面進一次 OS。OS 讀按鈕、做邊緣偵測、更新七段，然後用 `iret` 回到彩虹貓。不切換 task。
- **出錯**：彩虹貓觸發 trap（型別錯誤、overflow 這類）時，OS 在七段顯示 `CAUSE`，不再回到彩虹貓。
- **UNIMPL 當成錯誤**：碰到硬體沒做的指令時，和其他錯誤一樣在七段顯示 `CAUSE`，不模擬那條指令。彩虹貓只用 CPU 的第一批指令，正常執行時不會碰到 UNIMPL；碰到了就是程式或 CPU 有 bug，停下來顯示原因比較好查。代價是 OS v1 跑不了用到 `[opt]` 指令的程式，例如 compiler 輸出的 `tailcall`、乘除法。沒選的做法是 OS v1 就附上模擬指令的 handler：之後的程式直接能用，但第一版要多寫一塊。
- **不做**：排程器、切換 task、GC、stack 的哨兵、模擬 UNIMPL 指令。彩虹貓不用 heap，只有一支程式也不會有別的 task 被蓋掉。

**X1 的 OS**：在 OS v1 上加下面這些。

- **task**：最多 4 個，程式都放在 M9K 裡，OS 的 task 表記錄每個 task 的起始位址和保存下來的狀態。
- **排程**：每次 vblank（每秒約 60 次）換下一個 task，輪流執行（round-robin）。
- **切換 task 時保存的狀態**：`SP`、`FP`、`HP`、`HL`、`ENV`、`GB`、`EPC`。TOS cache 由硬體在 `wrreg sp` 時處理，OS 不用管。
- **heap 和 GC**：每個 task 有自己的 heap 區段，GC 只掃自己的 stack 和 heap，時間比較短，出問題也只影響自己。不用 heap 的程式可以分到 0。代價是每個 task 的 heap 大小固定，不能互相借用。
- **畫面**：每個 task 畫自己的背面 buffer，畫完自己請求交換。OS 在切換 task 時寫「目前 task」暫存器，並依 SW 寫「顯示中的 task」暫存器。
- **I/O**：按鈕在 vblank 中斷裡用軟體讀，用軟體做邊緣偵測。

**UNIMPL 的 handler**：讓 OS 模擬硬體沒做的指令，例如 Lisp 程式的 `tailcall` 和除法。`fxmul` 由硬體做，不用 handler。

### 程式

| 程式 | 層級 | 語言 | 說明 |
| --- | --- | --- | --- |
| 彩虹貓 | N4 | 組合語言 | 畫出會動的彩虹貓。圖塊資料由 GIF 轉組合語言工具產生 |
| OS 核心 | X1 | 組合語言、Lisp | 見上一節。先做 OS v1 的開機、trap 和中斷的進出、出錯時顯示 `CAUSE`，再做 UNIMPL 的 handler、排程器、切換 task、GC。在 trap 裡執行：trap 的進出（含換 stack、存下和讀回暫存器）用組合語言，其他（含切換 task）可以用 Lisp，但只能用「程式用什麼語言寫」列的那部分寫法 |
| OS 的 I/O 程式 | X1 | 組合語言 | 讀按鈕、七段的二進位轉十進位、切換顯示的 task。在 vblank 中斷裡執行。核心的 N3 只要程式能直接讀寫 I/O 暫存器 |
| Bad Apple 播放程式 | X2 | Lisp | 從 SDRAM 讀影格畫到 frame buffer，160×120、30 fps。解碼的內圈是組合語言（`sw/badapple/`）。Padoru 用同一支，15 fps、16 色（`sw/padoru/`） |
| TinyLM | X3 | Lisp | 很小的語言模型，權重放 SDRAM，把產生的文字畫到畫面上。26 萬個參數（`stories260K`） |

### 工具

| 工具 | 說明 |
| --- | --- |
| assembler | 用 Rust 寫，把多個組合語言檔一次組成一份 Quartus 和 Icarus 都能讀的 `.hex`。設計見 [assembler.md](assembler.md) |
| SLM32 模擬器 | 在電腦上跑的普通程式，不是 Verilog。讀 assembler 產生的同一份 `.hex`，一條一條執行指令，把 frame buffer 存成圖檔。不管時脈和 TOS cache，只管每條指令做完的結果。用 Rust 寫，當作 CPU 的行為對照。設計和實作進度見 [emulator.md](emulator.md) |
| Lisp compiler | 用 Rust 寫；先建 AST，再跑幾個 pass 做最佳化（算術用 egg，tail call 另一個 pass），最佳化不能改變程式會不會觸發 trap；每一種 Lisp 寫法對應一段固定的堆疊機指令；輸出組合語言，再交給 assembler。設計見 [lispc/README.md](lispc/README.md) |
| GIF 轉組合語言工具 | 產生彩虹貓要用的圖塊資料（`scripts/make_nyan.py`），輸出組合語言檔，和程式一起交給 assembler |
| Bad Apple 壓縮工具（X2） | 把影片轉成放進 SDRAM 的資料（`scripts/make_badapple.py`）：每張只記和上上張不同的字 |

模擬器有兩個用途：

- 只要有 assembler 和模擬器就能寫程式，不用等 CPU，也不用板子。
- 當 CPU 的對照組：同一支程式在模擬器和 CPU 上各跑一次，結果不一樣就是其中一邊有 bug。

代價是多一個工具要寫，而且指令集有兩份實作，規格改了兩邊都要改。兩邊不一致時以 [SLM32 的規格檔](slm32-v0.2.4.toml)為準。沒選的做法是不寫模擬器、程式直接在 Icarus 裡跑 CPU；那樣程式要等 CPU 寫好才能測，出錯時也分不出是程式錯還是 CPU 錯。

## 時脈與記憶體規劃

### 時脈域

整台機器只有一個時脈：CPU 和 VGA 共用 25 MHz 的 `clk`。

為什麼不讓 CPU 跑快一點：CPU 跑 50 MHz 的話指令數是兩倍，但 vblank 脈波、frame buffer、暫存器的線都要處理兩個時脈之間的關係，加法器和 barrel shifter 也要在 20 ns 內做完。單一時脈讓模組之間完全沒有跨時脈的問題。速度不夠時，先靠「一次寫 8 個像素」解決。

| 時脈 | 頻率 | 使用者 |
| --- | --- | --- |
| `CLOCK_50` | 50 MHz | 只給 PLL 用 |
| `clk` | 25 MHz（標準是 25.175 MHz，多數螢幕接受 25.000 MHz） | 所有模組 |
| SDRAM 時脈、`DRAM_CLK`（X2） | 25 MHz，就是 `clk`；`DRAM_CLK` 反相 | `sdram_ctrl`、SDRAM 晶片 |

需要同步的地方：

- 按鈕、開關 → `clk`：2 級正反器，在 `io_periph` 裡。
- reset 請求（`KEY0`、`locked`）→ `clk`：2 級正反器，在 `reset_gen`。

frame buffer 用 M9K 的兩個埠，一個埠給 CPU 寫，一個埠給顯示端讀，兩個埠是同一個時脈。

### VGA 640×480 @ 60 Hz 時序

| 方向 | 可見 | front porch | sync | back porch | 總數 |
| --- | --- | --- | --- | --- | --- |
| 水平（像素） | 640 | 16 | 96 | 48 | 800 |
| 垂直（行） | 480 | 10 | 2 | 33 | 525 |

25 MHz ÷ (800 × 525) ≈ 59.5 Hz，一張畫面約 16.8 ms。這也是 vblank 中斷的間隔，也就是每個 task 一次能跑的時間。

vblank 在第 480 行畫完時發出。之後的 45 行（約 1.4 ms）是垂直遮沒區，螢幕上沒有東西在畫。

### 內部記憶體（M9K）預算

10M50 的 M9K 共約 1,638 Kbit（182 個 block）。下表是粗估：

| 用途 | 大小 | 計算 |
| --- | --- | --- |
| 8 張 frame buffer | 約 614 Kbit | 4 個 task × 2 張 × 160×120 × 4 bit；每張 76.8 Kbit |
| 主記憶體：程式碼、stack、heap、全域區（4 個 task 一起分） | 剩下約 1,000 Kbit（約 125 KB） | 1,638 − 614 |

換算成 block 會再少一點。一個 M9K block 是 9,216 bit，但資料寬度是 4 或 32 位元時只用得到 8,192 bit。一張 frame buffer（2,400 個字 × 32 bit）約要 10 個 block，8 張約 80 個；剩下約 100 個 block，當 32 位元寬的主記憶體約 100 KB。這是手算的估計，實際的 block 數以 Quartus 的 fitter report 為準。

為什麼 frame buffer 放 M9K：每張只有 76.8 Kbit，放得下；而且 M9K 有兩個埠，CPU 寫和 VGA 讀可以同時進行，不用排隊。

為什麼大資料一定要 SDRAM：Bad Apple 原片約 6,500 張，160×120 黑白不壓縮約 126 Mbit（約 16 MB）；TinyLM 如果是 26 萬個參數 × 8 bit 約 2 Mbit。兩個都超過 M9K 的 1.6 Mbit。

### 記憶體配置

位址空間是 32 位元。限制：

- 程式碼和資料共用同一個位址空間（von Neumann），這是 SLM32 原本的假設：UNIMPL 的 handler 要從 `[EPC]` 讀出指令來模擬。
- 程式碼放在前 64 KB，因為 `jmp`、`call` 只帶 16 位元位址。
- 每個 task 有自己的 stack、heap（`HP`–`HL`）和全域區（`GB`）。
- 所有位址都排在 256 MB 以下。SLM32 的 FIXNUM 只有 29 位元，最大到 `0x0FFF_FFFF`；位址超過這個數字，Lisp 程式就不能把位址當成一般的數字來算。
- I/O 暫存器放在前 64 KB 的最後 256 bytes，因為 `load_abs`、`store_abs` 只碰得到前 64 KB。

四個區域：

| 位址範圍 | 內容 | 讀寫 |
| --- | --- | --- |
| `0x0000_0000` – `0x000F_FFFF` | 主記憶體。實際裝多大看 fitter report，約 100 KB | 讀、寫 |
| 其中 `0x0000_FF00` – `0x0000_FFFF` | I/O 暫存器。主記憶體在這裡挖掉 256 bytes | 看暫存器 |
| `0x0010_0000` – `0x0010_257F` | frame buffer 視窗：2,400 個字 | 只能寫 |
| `0x0400_0000` – `0x07FF_FFFF` | SDRAM，64 MB（X2） | 只能讀 |

解碼只看三個地方：bit 26 是 1 就是 SDRAM；否則 bit 20 是 1 就是 frame buffer；否則看是不是落在 `0xFFxx`，是就是 I/O，不是就是主記憶體。

主記憶體裡面：

| 位址 | 內容 |
| --- | --- |
| `0x0000` – `0x03FF` | trap 進入點表，256 格，每格一條指令。第 0 格是 reset，第 16 格（`0x0040`）是 vblank |
| `0x0400` 起 | 程式碼，必須在 `0xFEFF` 以前 |
| `0x1_0000` | `SP` 的 reset 值。OS 開機後再用 `wrreg sp` 換到各 task 自己的 stack |

各 task 的 stack 和 heap 放在哪裡由 OS 決定，硬體不管。

frame buffer 視窗：第 y 行（0–119）的第 w 個字（0–19）在 `0x0010_0000 + 4 × (y × 20 + w)`，一行接一行，中間沒有空隙。一個字是 8 個像素，每個 4 bit；最左邊的像素在最高的 4 bit。程式要跳到任意一行時要自己算 `y × 20`（用 `y × 16 + y × 4`）；之後每換一行加 80。

I/O 暫存器：

| 位址 | 名稱 | 讀寫 | 內容 |
| --- | --- | --- | --- |
| `0xFF00` | `SW` | 讀 | bit 9–0，同步後的值 |
| `0xFF04` | `KEY` | 讀 | bit 1 是 `KEY1`，按下為 0。bit 0 是 `KEY0`；它是 reset，所以程式永遠讀到 1 |
| `0xFF08` | `LEDR` | 寫 | bit 9–0 |
| `0xFF10` – `0xFF24` | `HEX0` – `HEX5` | 寫 | 各用 bit 7–0，直接是每一段的亮滅，0 是亮；bit 7 是小數點 |
| `0xFF40` | 目前 task | 寫 | bit 1–0。OS 在切換 task 時寫 |
| `0xFF44` | 顯示中的 task | 寫 | bit 1–0。OS 依 SW 寫 |
| `0xFF48` | 請交換 | 寫、讀 | 寫任何值 = 目前 task 請求交換。讀回 bit 0 = 目前 task 的記號還在不在 |

### SDRAM 配置（X2、X3）

SDRAM 是 64 MB、16-bit 資料寬度：4 個 bank × 8,192 row × 1,024 column。

- 只放唯讀的大資料：影格和權重。
- CPU 用一般的 load 指令讀，讀的時候停下來等，不做 cache。程式碼、stack、heap 不放 SDRAM，所以平常執行不用等。
- CPU 的一次 load 讀兩格 16 位元，合成 32 位元。低位址那一格是低 16 位元，和主記憶體一樣是小端，所以資料檔就是照位址順序排的位元組。位址範圍見「記憶體配置」。
- 資料用 JTAG 放進去：`just load-sdram <檔案>` 經過 USB-Blaster 寫入，再讀回來比對。斷電或重新燒錄後要再放一次；按 `KEY0` 不用。
- 控制器自己寫（`rtl/sdram/sdram_ctrl.v`），因為 Quartus 25.1 已經拿掉 Intel SDRAM Controller IP。和 CPU 共用 25 MHz，`DRAM_CLK` 是反相的 25 MHz，不用調相位，也沒有跨時脈。

## 驗證計畫

每個模組先在電腦上模擬通過才上板。模擬用 Icarus Verilog + GTKWave，合成用 Quartus Prime Lite。Quartus 不支援 macOS，Icarus 在 macOS 和 Linux 都能跑，版本用 `flake.nix` 鎖定；目錄和指令見 [project-structure.md](project-structure.md)。

| 模組 | testbench 做什麼 | 通過條件 |
| --- | --- | --- |
| `vga_timing` | 跑 2 張畫面，計算 hsync 週期、vsync 行數、active 區域、vblank 脈波 | 每行 800 個時脈、每張 525 行、active 剛好 640×480；每張畫面剛好一個 vblank 脈波 |
| `frame_buffer`、`palette` | 從寫入端寫一張已知的圖，再照 VGA 的順序讀出來，寫成 `.ppm` 圖檔；換不同的「目前 task」和「顯示中的 task」重複 | 圖和預期一樣；寫入只進目前 task 的背面；「請交換」之後要等到 vblank 脈波才看得到新畫面，記號同時清掉 |
| `cpu`：指令 | 跑指令測試程式，每條有實作的指令都測 | stack 和暫存器的結果和預期一樣；沒實作的指令觸發 UNIMPL |
| `cpu`：匯流排 | 讀取時把「等一下」拉住不同的拍數 | CPU 停在原地，放掉後拿到正確的資料；結果和不用等的時候一樣 |
| `cpu`：trap | 故意造成各種錯誤（型別錯誤、overflow、heap 滿）；在 trap 裡再出一次錯 | `CAUSE`、`EPC`、進入點正確；出錯的指令沒有留下任何效果；巢狀錯誤會 HALT |
| `cpu`：中斷 | 在不同的時間點拉起「vblank 待處理」，包括 IE = 0 和 `in_trap = 1` 的時候 | 只在三個條件都成立時進入；`EPC` 指向下一條指令；被中斷的指令沒有只做一半；在 trap 裡時先等，`iret` 後才進入 |
| `cpu`：`wrreg sp` | 用 `wrreg sp` 在兩個 stack 之間來回切換 | 切換前後兩邊的 stack 頂端都正確 |
| `main_ram` | 載入一份 `.hex`，讀出初始內容；寫入後再讀回 | 內容和 `.hex` 一樣；讀回資料晚一拍；合成報告顯示用的是 M9K |
| `reset_gen` | 在不同的時間點按下和放開 `KEY0`、拉高 `locked` | `locked` 拉高之前一直是 reset；reset 的放開和時脈對齊 |
| `io_periph` | 模擬按住按鈕多個時脈；讀寫每個暫存器；送 vblank 脈波，再送「已接受」；兩個同一拍送 | 讀到同步後的值；HEX、LED 輸出等於寫入的值；待處理位元收到脈波後保持，收到「已接受」才清掉；同一拍來時位元留著 |
| `bus_decoder` | 對每一區的位址讀和寫；讀 SDRAM 區時把「等一下」拉住幾拍 | 請求只送到對的對象；讀回資料來自上一拍選到的對象；「等一下」只在讀 SDRAM 時傳給 CPU |
| `mac_unit`（X3） | 接真的匯流排、`sdram_ctrl` 和晶片模型，用亂數的矩陣和向量（`tb_mac_unit`） | 每一列和 testbench 自己乘的一樣；最大的數不溢位；算到一半重來、按 KEY0、CPU 同時讀 SDRAM 都不出錯 |
| `sdram_ctrl`、`sdram_bridge`、`sdram_loader`（X2） | 接會檢查時序的晶片模型（`sim/lib/sdram_chip.v`），從 JTAG 寫入，再從 JTAG 和 CPU 匯流排讀回（`tb_sdram`） | 資料一致；沒有違反晶片時序；「等一下」拉著的時候 CPU 停住，放掉之後繼續 |
| 頂層 | 在模擬裡跑彩虹貓幾張畫面，把 VGA 輸出寫成 `.ppm` | 畫面和預期一樣 |

上板順序，每一步通過才做下一步：

1. CPU + 主記憶體 + I/O：指令測試程式在板子上跑，結果顯示在七段或 LED。
2. 顯示：VGA 時序和腳位正確，看得到 frame buffer 的內容。
3. 彩虹貓程式，不開中斷直接跑。到這裡是核心 N1–N4。
4. OS v1（X1 的第一步）：開中斷，彩虹貓改成由 OS 啟動。
5. 多工（X1）。
6. SDRAM 自我測試，然後 Bad Apple（X2）。
7. TinyLM（X3）。

上板除錯用 Quartus 的 Signal Tap 看內部訊號。

## 硬體乘法

`fxmul` 用 MAX 10 內建的乘法器一拍算完，不動 FSM 和任何介面。用 16 × 16 的矩陣乘法量（[sw/tests/bench/](../sw/tests/bench/README.md)），和用移位、加法寫的軟體乘法比，DE10-Lite 上實測從 88 秒變成 34 秒，快約 2.6 倍，和 `tb_cpu` 的拍數（2.61 倍）一致。

## 已知的限制

- 每個 task 分到的 CPU 時間有限，同時跑多支程式時 fps 會下降。
- GC 執行超過一張畫面時，畫面會停住一下（GC 還沒做，進度見 [os.md](os.md)）。
- 像素時脈是 25.000 MHz，不是標準的 25.175 MHz，少數螢幕可能不接受。
- 模擬器和 CPU 的行為不一致時，以 [SLM32 的規格檔](slm32-v0.2.4.toml)為準。

---

本檔的部分內容由 Claude 依與 Brian Duan 的討論整理。
