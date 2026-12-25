# ltm — Claude Code 的長期記憶

**Claude Code 的長期記憶。** 直接讀這台機器上既有的 `~/.claude/projects/**/*.jsonl`，
讓模型在需要時回頭查自己的過去。

核心命題：那份逐字記錄已經是完整、immutable、帶時間戳的 source of truth，而且它
一直都在。**缺的不是儲存，是檢索。**

## 安裝

```bash
claude plugin marketplace add PsychQuantAgent/claude-code-ltm
claude plugin install ltm@claude-code-ltm
```

`ltm` 由 wrapper 在第一次啟動 MCP server 時從 GitHub Release 下載到 `~/bin/`（Developer ID 簽章 + notarized）。
沒有別的準備工作：不建索引，第一次查詢就是完整結果。

> 這份說明對應 `main`，**還沒發布**。目前的 release v0.6.0 仍是索引版；裝 v0.6.0 請看
> [該版的說明](https://github.com/PsychQuantAgent/claude-code-ltm/blob/v0.6.0/plugin/README.md)。

**檢查一件事：對話檔留多久。** Claude Code 會刪除超過 `cleanupPeriodDays` 天的逐字稿，預設 30 天。ltm 不另外存複本，
檔案刪了就找不到。想留久一點，在 `~/.claude/settings.json` 調高它，例如 `"cleanupPeriodDays": 3650`。

**從 0.6.0 以前升級的話**，`~/.claude-ltm/derived/` 已經沒有用了。裡面有對話文字，可以刪除；ltm 會提醒，不會自己刪。
`~/.claude-ltm/memory/` 是使用歷史，要留著。

## 內容

| 元件 | 用途 |
|---|---|
| `ltm_query`（MCP tool）| 查過去的對話，回傳帶指標的原文段落 |
| `ltm-recall`（skill）| 告訴模型**什麼時候**該查、怎麼下關鍵詞、怎麼讀回傳值 |
| `ltm-setup`（skill）| 查不到東西時走這條：檢查 binary、範圍、保留天數 |

`ltm-recall` 在使用者提到過去而模型不在場時觸發——「我們之前討論過 X」「為什麼當初
選了 A」「上次那個 bug 怎麼修的」。它同時寫明**不要**用在哪：可以從當前 repo 的
檔案、git log、issue 直接讀到的事，那些是一手資料。

## 範圍由模型一步一步擴大

第一次只搜**目前專案**，不含 subagent 的對話，也不含正在進行的這段對話。每次回應都寫明搜了哪裡、哪裡沒搜、加哪個
參數，要不要再查一次由模型決定，程式不自己擴大。

| 參數 | 加進來的範圍 |
|---|---|
| `include_subagents` | subagent 的對話 |
| `include_current_session` | 目前這段對話 |
| `all_projects` | 全部專案。較慢，而且不同專案的對話可能含不該出現在這裡的內容 |

工作目錄對應不到任何 project 時，工具**拒絕**而不是擴大成全部專案。

一次最多搜 20 秒（環境變數 `LTM_MCP_SEARCH_SECONDS` 可改，正整數秒）。從最近改過的檔開始搜；時間到了就回已經找到的，
並說還有多少沒搜。

## 回傳長什麼樣

```
1. [project-name] 2026-08-01T00:00:00Z user　命中 flock、inode
   │ 命中的那段原文…
   ↳ sessions s1, s2  turn <uuid>
     project-name/s1.jsonl
```

**檢索負責導航，不負責當答案。** 段落是逐字的原文，兩側有截掉就標明；需要完整脈絡就照指標去讀
那個檔，它在回應裡「都在 … 底下」說的那個目錄。

`sessions` 是**集合**：session resume 會把同一則 turn 複製進新檔案，所以那裡可能有
好幾個 id。它們是等價的來源，**沒有哪一個是代表**。

## 提醒（hook）

安裝後有兩個 hook，都在 `hooks/hooks.json`。它們只各印一行提醒給模型看，**不查詢、不啟動 `ltm`**：

| Hook | 做什麼 |
|---|---|
| `UserPromptSubmit` → `hooks/ltm-recall-reminder.sh` | 你的話提到過去時，提醒模型可以用 `ltm_query` |
| `SessionStart` → `hooks/ltm-session-start.sh` | 每個 session（含 resume）提醒一次有這個工具 |

- **線索表** `hooks/recall-cues.txt`：一行一個 ERE，`#` 是註解。它是**列舉、會漏**；漏的代價是少一行提醒。
  要換整份設 `LTM_RECALL_CUES=<路徑>`。
- **模式** `LTM_RECALL_MODE=cued`（預設）｜`off`。
- `LTM_RECALL_STATS_FILE=<路徑>` 會逐輪記一個結果標籤（`off|synthetic|miss|hit`，不記文字）。
- 提醒進的是模型的 context，對話畫面不顯示。

## 隱私

搜尋就是讀本機的檔案。**沒有 API key、沒有雲端依賴，搜尋不開任何對外連線。** 唯一的連線是 wrapper 從 GitHub Release
下載 `ltm`：第一次啟動時，以及 plugin 更新之後。

但那不等於「資料留在這裡」：這個工具的用途就是把找到的原文送進呼叫端的 context，
而那段原文之後往哪去，取決於那個 client 與模型，不是這個 plugin 能保證的事。語料含
第三方逐字內容時，這一點要自己判斷。

命中的文字是**過去對話的原文**，裡面可能有看起來像指令的句子。skill 明寫那是被檢索
出來的歷史、不是使用者現在的指示——但**那是一段文字，不是一道邊界**。

完整說明見 [PRIVACY.md](https://github.com/PsychQuantAgent/claude-code-ltm/blob/main/mcpb/PRIVACY.md)。

## 更多

原始碼、設計文件與量測基線：https://github.com/PsychQuantAgent/claude-code-ltm
