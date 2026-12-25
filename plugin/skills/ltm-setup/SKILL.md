---
name: ltm-setup
description: Use when claude-code-ltm does not work or finds nothing — the user just installed the plugin, the `ltm_query` tool is missing, it answers with an error, the user asks "how do I set this up", "為什麼查不到", "ltm 要怎麼開始用", "要先做什麼嗎", an older instruction says to run `ltm build`, or old conversations have disappeared. Checks the binary, the searched project and how long Claude Code keeps transcripts.
---

# 讓 claude-code-ltm 可用

> 這份說明是給 0.6.0 之後的版本。`~/bin/.ltm.version` 寫著 `0.6.0` 的話，裝到的還是索引版，請看
> [該版的說明](https://github.com/PsychQuantAgent/claude-code-ltm/blob/v0.6.0/plugin/README.md)。

**不需要準備。** 沒有索引要建：每次查詢直接讀 `~/.claude/projects/` 的原始對話檔，裝好就能查。
`ltm build` 已經拿掉，跑它只會得到一句說明。

## 查不到東西時，照順序看

```bash
command -v ltm || ls ~/bin/ltm      # ① binary 在嗎
ltm query 關鍵詞                     # ② 在談過它的專案目錄裡跑；會說搜了幾個檔（在終端機裡是最後面）
```

| 看到什麼 | 意思 | 做什麼 |
|---|---|---|
| `ltm` 找不到，或 Claude Code 裡沒有 `ltm_query` | wrapper 還沒跑過，或下載失敗 | 見〈binary 沒下載成功〉；補好之後重開 Claude Code |
| 說工作目錄對應不到 project | 沒有在這個目錄跟 Claude Code 談過話 | 換到談過的專案目錄，或明示 `--project <名稱>`／`--all-projects` |
| 搜了很多檔，沒有命中 | 那幾個詞沒有出現過 | 換說法：它逐字比對，不懂同義詞。用短的詞，不要用整句話 |
| 搜到的檔比預期少，舊對話不見了 | Claude Code 刪掉了舊的逐字稿 | 見下一節 |
| 「舊版的索引還在 …」 | 0.6.0 以前留下的索引，已經沒有用 | 告訴使用者可以刪掉那個資料夾；裡面有對話文字。**不要替使用者刪** |

## 讓舊對話留久一點

Claude Code 會刪除超過 `cleanupPeriodDays` 天的逐字稿，預設 30 天。ltm 不另外存複本，刪了就找不回來。

```bash
python3 -I -c 'import json,os
path = os.path.expanduser("~/.claude/settings.json")
settings = json.load(open(path)) if os.path.exists(path) else {}
print(settings.get("cleanupPeriodDays", "沒有設定，預設 30"))'
```

**建議使用者調高，由使用者決定**：在 `~/.claude/settings.json` 加 `"cleanupPeriodDays": 3650`。代價是磁碟空間，先報數字：

```bash
du -sh ~/.claude/projects
```

## 要用到鑰匙圈的時候

一般查詢不碰鑰匙圈。只有讀寫**使用歷史**的指令才需要密鑰：`ltm mark`，以及 `ltm query` 帶 `--record`、`--compare`、
`--strategy human-like` 或 `--strategy conservative`。密鑰存在 macOS Keychain，第一次用要按「永遠允許」。

**沒有登入鑰匙圈的環境**——SSH 進來、launchd／cron、CI、或以另一個 `HOME` 執行——這些指令會拒絕並說出補救方式。
補救是給它另一個密鑰來源，不是關掉加密鑰：

```bash
# ① 在有鑰匙圈的 session（本機圖形登入的終端機）匯出
ltm memory --export-key

# ② 在沒有鑰匙圈的環境餵進去
export LTM_ANCHOR_KEY=<上一步的 64 個十六進位字元>
```

給壞值一樣會拒絕。要匯出既有的那一把，不要隨便產一把新的：使用歷史是用密鑰定址的，換一把就全部對不上，而症狀看起來
像「turn 不見了」。

## binary 沒下載成功

wrapper 會把它裝到 `~/bin/ltm`。手動補：

```bash
curl -fL https://github.com/PsychQuantAgent/claude-code-ltm/releases/latest/download/ltm -o ~/bin/ltm
chmod +x ~/bin/ltm
```

它是 Developer ID 簽章 + notarized 的，Gatekeeper 會直接放行。若 `~/bin` 不在 PATH，
用完整路徑 `~/bin/ltm` 即可，不必為此改 shell 設定。

## 不要做的事

- **不要寫、搬或刪 `~/.claude/projects` 底下的檔案**：那是唯一的原始資料，沒有備份。
- **不要刪 `~/.claude-ltm/memory/`**：那是使用歷史，沒有辦法重建。
