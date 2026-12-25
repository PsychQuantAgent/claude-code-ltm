# 直接讀原始對話檔的查詢：耗時與記憶體（#91）

**日期**：2026-12-25，15:40–15:47（+08:00）。**機器**：Apple M5 Max（18 核）、128 GB、macOS 27.4（26D5036l）。
**建置**：release，commit `990e567`。**工具**：`scripts/measure-search`，只印數字。
**語料**：本機的 `~/.claude/projects/`，是活的，量測期間一直在長。
**查詢**：`scripts/baseline-queries.txt` 的八條，兩條是兩個詞、六條是三個詞；指紋 `sha256:52dd97e78a66`，算法同
`scripts/measure-baseline.sh` 的 `set` 行。每次取 10 筆。

**條件**：機器很忙，1 分鐘平均負載在 790 到 890 之間，牆鐘時間因此偏長，而且同一個查詢各次相差可達數倍；CPU 時間比較
穩定。檔案快取沒有控制：檔案可能已經在記憶體裡。

## 結果

一次查詢的牆鐘與 CPU 秒數是「最小／中位／最大」。CPU 秒數是所有執行緒加總。峰值是整個行程的 physical footprint。
MB 與 GB 都是十進位。

| 範圍 | 次數 | 檔數 | 大小 | 牆鐘（秒） | CPU（秒） | 解析的行數 | 記憶體峰值 |
|---|---|---|---|---|---|---|---|
| 一個專案，不含 subagent（預設範圍） | 8 × 3 | 108 | 0.24 GB | 0.20／1.10／3.31 | 0.13／0.34／0.53 | 28–349 | 92 MB |
| 同一個專案，含 subagent | 8 × 1 | 1,202 | 1.28 GB | 0.56／1.17／2.62 | 0.51／0.98／1.65 | 47–691 | 87 MB |
| 全部專案，不含 subagent | 8 × 1 | 10,595 | 28.78 GB | 17.12／29.92／50.62 | 15.84／32.03／59.12 | 106–49,448 | 186 MB |
| 全部專案，含 subagent，限時 25 秒 | 1 × 1 | 搜完 12,569，剩 38,809 | 搜了 39.61 GB | 25.50 | 37.04 | 13,516 | 575 MB |

- 每一次都沒有時限，除了最後一列。
- 全部專案的八次裡有七次超過 20 秒，而 20 秒是 MCP `ltm_query` 預設的搜尋時限。在這樣的負載下用 MCP 搜全部專案，
  得到的會是標明「沒搜完」的部分結果。
- 前三列的峰值是那一組查詢跑完時整個行程的最高值，不是單一次的。
- 緩衝區會長到容得下最長的一行，所以峰值跟著語料裡最長的行走，每個執行緒各一份。最後一列比第三列高，是不是這個原因
  沒有另外查。

## 找不到的寫法：`\uXXXX`

搜尋先在原始位元組裡找詞。JSON 也允許把中文寫成 `\u4e2d` 這種形式，那樣寫的行找不到。數過全部 51,378 個檔、
123.23 GB：含 `\u4e00`–`\u9fff` 的行有 **0** 行。Claude Code 以後改變寫法的話，這個檢查要重跑。

## 重跑

```bash
swift build -c release --product measure-search
Q() { grep -v '^#' scripts/baseline-queries.txt | grep -v '^$'; }     # 只進管線，不要顯示
Q | .build/release/measure-search <project 目錄名> --runs 3
Q | .build/release/measure-search <project 目錄名> --subagents
Q | .build/release/measure-search --all
Q | sed -n 1p | .build/release/measure-search --all --subagents --max-seconds 25
.build/release/measure-search --escapes
```

## 這份紀錄不涵蓋什麼

- **不是端到端。** 它量的是 `TranscriptSearch` 的一次搜尋。MCP 的收發、行程啟動、讀寫使用歷史、輸出都不在內，所以不能
  拿來和 `docs/latency-budget.md` 的預算比，也沒有對預算下判定。
- **不能和索引版的紀錄比。** 語料、負載與量的東西都不同。
- **不是結果好不好。** 它只數命中幾筆，沒有判斷找到的是不是該找的（評估集見 #33）。
- 只有一台機器、一天、一組查詢；機器閒置時的數字沒有量。
- 量測工具沒有略過任何 session；`ltm_query` 預設會略過目前這段對話，搜的檔少一個。
