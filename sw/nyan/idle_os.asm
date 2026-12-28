; 等畫面交換時讓出 CPU（系統呼叫 0，yield）。有 OS 的時候用這個。
nyan.idle:
        pushi 0
        trap user                   ; 回來時編號換成 #nil
        ret
