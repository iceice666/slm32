# 彩虹貓

| 檔案 | 做什麼 |
| --- | --- |
| `original.gif` | 貓的圖，來自 https://www.nyan.cat/index.php?cat=original（12 張，每張 70 ms，背景透明） |
| `nyan.asm` | 主程式：畫圖、換張 |
| `idle_os.asm` | 有 OS 時用：等畫面交換時呼叫 `yield` |
| `bare.asm` | 沒有 OS 時用：reset 後的起點，等的時候不做事 |
| `../../scripts/make_nyan.py` | 把 GIF 轉成組合語言的圖片資料，彩虹和星星也在這裡畫。格式寫在開頭 |

## 怎麼跑

```bash
just os-multitask --demo nyan      # 沒有 OS，reset 後直接跑（spec 的 N4）
just os-multitask --demo main      # OS：task 0 彩虹貓、1 Bad Apple、2 TinyLM、3 Padoru，用 SW1、SW0 切換
cp build/hex/tests/os_multitask/main.hex build/hex/main.hex   # 會蓋掉原本的 main.hex
just build && just program
just load-sdram build/sdram/badapple.bin                      # Bad Apple 的影片，見 ../badapple/
just tinylm-data                                              # TinyLM 的權重，見 ../tinylm/
just padoru-data <影片檔>                                     # Padoru 的影片，見 ../padoru/
```

## 做法

- 場景是 80×60，畫的時候放大 2 倍。GIF 裡的貓本來就只有 34×21，資料少四分之三。
- 每張只記和前一張不同的地方，24 張共約 18 KB，放在主記憶體，不用 SDRAM。貓 12 張一輪；做成 24 張是為了讓星星有兩種速度。
- 每張停留 4 次 vblank（66.7 ms），用「請求交換 4 次」來數，所以沒有 OS、沒有中斷也準時。代價是同一份差別要畫兩次，兩張 buffer 才會一樣。
- 調色盤沒有完全一樣的顏色：餅乾邊用黃色，糖粒用紫色，彩虹的橙色用棕色。
