# Padoru

task 3：從 SDRAM 播 Padoru 的影片，160×120、15 fps、16 色，播完從頭再來。沒有聲音。

播放程式就是 Bad Apple 那一支（`../badapple/badapple.lisp`、`decode.asm`），只有影片的位址不同，所以這裡沒有程式。

| 檔案 | 做什麼 |
| --- | --- |
| `../../scripts/make_padoru.py` | 在電腦上把影片轉好：裁成 4:3、轉成 16 色、壓縮。說明寫在開頭 |
| `../tests/os_multitask/check.py` | `MOVIES` 是每部影片的位址，`DEMOS` 是哪個 task 跑哪一支 |

## 怎麼播

```bash
just os-multitask --demo main                                 # 四支一起；`--demo padoru` 只有這一支
cp build/hex/tests/os_multitask/main.hex build/hex/main.hex   # 會蓋掉原本的 main.hex
just build && just program

just padoru-data <影片檔>                                     # 要有 ffmpeg。轉檔並放進 SDRAM 的 48 MB 處
```

`SW1`、`SW0` 撥到 `11`。還沒放影片時顯示 `LOAD SDRAM`，放好就自己開始。斷電或重新燒錄之後要再放一次。影片不進版控。

## 為什麼是 15 fps

畫面一直慢慢移動，又有網點，所以每張要改的字是 Bad Apple 平均的兩倍多。TinyLM 不會讓出 CPU，輪到它就用到下一次 vblank；另外三支加起來超過一次 vblank 的時間，就要多等一輪。

四支一起跑，每秒交換幾次畫面（2026-12-28，RTL 模擬、真的 VGA 時序，Padoru 用最重的一段，Bad Apple 用一般的一段）：

| | 彩虹貓 | Bad Apple | Padoru |
| --- | --- | --- | --- |
| 沒有 Padoru | 60 | 30 | |
| Padoru 30 fps | 34 | 20 | 30 |
| Padoru 20 fps | 35 | 26 | 20 |
| Padoru 15 fps（現在） | 40 | 30 | 15 |

換成 Bad Apple 最重的一段，15 fps 的結果一樣。

代價：彩虹貓用交換的次數算時間，所以貓會跑得比較慢：Padoru 最重的一段是 40，輕的一段是 52。
