# Bad Apple

從 SDRAM 讀影片播放：160×120、30 fps、4 種灰階，播完從頭再來。沒有聲音。

| 檔案 | 做什麼 |
| --- | --- |
| `badapple.lisp` | 播放程式：等影片、準時換張。等的時候把 CPU 讓給別的 task |
| `decode.asm` | 解碼一張，畫進背面 |
| `../../scripts/make_badapple.py` | 在電腦上把影片轉好，檔案格式寫在開頭 |

## 怎麼播

```bash
just os-multitask --demo badapple                                 # 組出 OS 加這支程式
cp build/hex/tests/os_multitask/badapple.hex build/hex/main.hex   # 會蓋掉原本的 main.hex
just build && just program

just badapple-data <影片檔>                                       # 要有 ffmpeg
just load-sdram build/sdram/badapple.bin
```

放影片之前螢幕顯示 `LOAD SDRAM`，放好就自己開始播。`SW1`、`SW0` 要在 `00`。斷電或重新燒錄之後要再放一次。影片不進版控。

在模擬器上看：`emu --min --max-steps 20000000 --sdram build/sdram/badapple.bin build/hex/tests/os_multitask/badapple.hex`，每張存成一個 `.ppm`。

## 為什麼這樣做

- **每張只記和「上上張」不同的字**。畫面有兩張 buffer 輪流顯示，要畫的那張裡面剛好是上上張，所以沒變的地方不用動。黑白影片大部分的字都沒變，檔案小很多，CPU 也有時間分給別的 task。
- **代價**：不能跳著播。慢了就只能一張一張追，每張至少一次 vblank。
- 沒選的做法：不壓縮。整部約 63 MB，放得進 64 MB 的 SDRAM，程式也比較短；但是每次要傳將近 2 分鐘。

測試是 `just os-multitask delta`。
