# claude-code-ltm

Claude Code 的長期記憶（long-term memory）。

**核心命題**：`~/.claude/projects/**/*.jsonl` 已經是一份完整、immutable、帶時間戳的
對話逐字記錄——那就是 source of truth，而且它一直都在。缺的不是儲存，是**檢索**。
claude-code-ltm 在查詢當下直接讀它，讓 Claude 能回頭讀自己的過去：

- **不失真**：回傳的是原文，附上原始檔的位置；有截短就標明。
- **不另外存複本**：沒有索引、沒有摘要、沒有向量。
- **馬上能用**：裝好之後的第一次查詢就是完整結果。

> `main` 上這一版**還沒發布**。目前的 release v0.6.0 仍是索引版，要先跑 `ltm build`；裝 v0.6.0 請看
> [該版的 README](https://github.com/PsychQuantAgent/claude-code-ltm/blob/v0.6.0/README.md)。

## 版本

| 版本 | 內容 |
|---|---|
| v0.1.0 | 首次發布。檢索路徑、記憶層、策略層、MCP server（`ltm mcp`）、plugin shell。Developer ID 簽章 + notarized。|

改版本號**只改 `Sources/LTMCore/Version.swift`**——其餘三處由 `ReleaseVersionSyncTests`
看守，見〈安裝〉最後一段。

## 安裝

> **這一節是寫給 agent 看的**：每一步都是可以直接執行的命令，每一步都附一條驗證。
> 不要憑印象跳步，也不要在這裡自己發明別的裝法——`ltm` 是單一 binary，MCP server
> 是它的 `mcp` 子命令，其餘寫法都是舊的。

### 給使用者（從 release 裝）

**手動安裝**（不裝 plugin 時）兩步：

```bash
# 1. 拿 binary。Developer ID 簽章 + notarized，Gatekeeper 直接放行
curl -fL https://github.com/PsychQuantAgent/claude-code-ltm/releases/download/v0.6.0/ltm -o ~/bin/ltm
chmod +x ~/bin/ltm

# 2. 接上 Claude Code
claude mcp add --scope user --transport stdio claude-ltm -- ~/bin/ltm mcp
```

要核對下載完整性（擋的是截斷，不是竄改——雜湊與 binary 走同一條 TLS）：

```bash
curl -fsL https://github.com/PsychQuantAgent/claude-code-ltm/releases/download/v0.6.0/ltm.sha256
shasum -a 256 ~/bin/ltm
```

**或用 plugin**（這個 repo 自成 marketplace——binary 原始碼、plugin shell、
marketplace catalog 都在這裡）。`ltm` 由 wrapper 在第一次啟動 MCP server 時自動從
GitHub Release 下載到 `~/bin/`：

```bash
claude plugin marketplace add PsychQuantAgent/claude-code-ltm
claude plugin install ltm@claude-code-ltm
```

沒有別的步驟。Claude Desktop 走 release 頁的 `.mcpb`，雙擊安裝。

**接著檢查一件事：對話檔留多久。** Claude Code 會刪除超過 `cleanupPeriodDays` 天的逐字稿，預設 30 天
（[官方說明](https://code.claude.com/docs/en/claude-directory.md)）。ltm 不存複本，所以檔案刪了就找不到。想留久一點，
在 `~/.claude/settings.json` 調高它：

```json
{ "cleanupPeriodDays": 3650 }
```

### 從原始碼裝（開發、或不想等 release）

```bash
git clone https://github.com/PsychQuantAgent/claude-code-ltm.git
cd claude-code-ltm
swift build -c release                # 產出 .build/release/ltm
```

MCP server 用同一個 binary：

```bash
./.build/release/ltm mcp              # 由 client 啟動，手動跑只會停在那裡等 stdin
```

要讓 Claude Code 在**這個 repo 裡**就用得到它，repo 根目錄的 `.mcp.json` 已經指好；
要在別的專案用，裝 plugin（上一節）或把 `plugin/` 傳給 `claude --plugin-dir`：

```bash
claude --plugin-dir /path/to/claude-code-ltm/plugin
```

### 驗證裝好了

```bash
# ① binary 在；plugin 下載的是哪一版
ltm --help
cat ~/bin/.ltm.version
# ② 搜得到東西（在談過這個詞的專案目錄裡跑；換成你記得的詞）
ltm query "關鍵詞"
# ③ MCP 協定真的會回話
printf '%s\n' '{"jsonrpc":"2.0","id":1,"method":"tools/list"}' | ltm mcp
#    → 應印出含 "ltm_query" 的 JSON
```

分開驗是刻意的：它們壞掉時，模型說的都是「查不到東西」。

### 出貨流程（maintainer）

單一 binary、單一 asset，走生態既有的 pipeline，**不要在這個 repo 另寫一份**：

```
/harness-devtools:mcp-deploy      # 在本 repo 跑：編譯 universal → GitHub Release 上傳 asset
/harness-devtools:plugin-deploy   # 首次上架到 marketplace
/harness-devtools:plugin-update   # 之後每次改 plugin shell
```

改版本號**只改 `Sources/LTMCore/Version.swift`**，然後 `swift test`——
`ReleaseVersionSyncTests` 會指名 `mcpb/manifest.json`、`plugin.json`、wrapper 的
`DESIRED_VERSION` 哪一處沒跟上。三者不同步的失敗方式是**四步都「成功」而版本各不
相同**，所以那條檢查不是禮貌。

## 名字裡的類比

叫它 LTM 不只是取名。要達成的是**類似人類長期記憶的功能**：過去的對話不是躺在磁碟
上的檔案，而是**能在需要時被想起來**的東西。

「想起來」有它自己的性質，而那些性質是可以拿來當設計判準的——內容定址而非位置定址、
相關度主導提取而使用強度只做微調、多重編碼提高可提取性、同一段經歷不因被重述而變成
兩段記憶。判準的完整版與它們各自導出的決定在
[`.claude/rules/ltm-analogy.md`](.claude/rules/ltm-analogy.md)。

類比也有**邊界**：人類記憶是重構性的（回憶時用當下的知識填補空缺，而填補出來的東西
感覺跟真的一樣）。那一條**刻意不模仿**——這個系統可以讓一段記憶沉下去，但不能把它
改寫成別的內容。不變式 3 就是從這裡來的。

## 這個 repo 不只是一個記憶系統

它是**多個記憶系統的討論場與實作場**。人類記憶不是唯一的設計答案，檔案櫃也不是。
不同策略在同一份語料、同一組查詢上跑，可以比較——這是本專案刻意保留的軸。

所以上面那個類比限定的是**功能目標**（讓 Claude 能調閱過去），不是達成機制：
`human-like` 策略模仿人類記憶的動力學，`archival` 策略刻意不模仿。哪個好是待量測的
問題，不是先驗的。

現有的策略構想見 [`docs/memory-systems/`](docs/memory-systems/)。

## 三條不變式

任何實作、任何策略都不得違反：

1. **`~/.claude/projects/` 唯讀。** 我們不擁有 source of truth。任何寫入路徑都是 bug。
2. **不另外存複本。** 對話內容只在原始檔裡。刪掉 `~/.claude-ltm/` 底下 `memory/` 以外的所有東西，查詢結果相同。
3. **回傳一律附指標。** 每個命中帶 `(project, sessions, uuid, timestamp)`，可回原 jsonl
   讀完整上下文。**檢索只負責導航，不負責當答案。** `sessions` 是**集合**——持有
   這則 turn 的每一個來源檔各一個 session id，沒有哪一個是「代表」（#25）。

第 3 條的推論：LLM 提取（若有）只能用於 **routing**，不能用於 **answering**。同樣是提取，
用來決定「該讀哪一段」是安全的，用來產生「答案是什麼」是危險的。

## 存了什麼

只有使用歷史：

```
~/.claude-ltm/memory/       要備份
├── events.jsonl            使用歷史（append-only，一行一筆）
└── presentations.jsonl     交錯比較的呈現紀錄（同上）
```

`memory/` 存的是「jsonl 記不得的事」——使用歷史。它是唯一會落地的資料，
受一條獨立的硬約束：

> **只存指標、統計、與封閉集合的類別標籤；不存 chunk 原文、query 原文、note 原文。**

如此即使它被備份或同步，裡面也不含第三方逐字內容。

**這條由機制保證到什麼程度，要說清楚——它不是「schema 擋掉一切」。** 判準有兩層，
而且標的是**落地的 bytes**，不是 decode 之後的值：canonical 檔的每一行，解碼後重新
編碼必須與原始 bytes 逐字相同，否則當作損壞；另有型別層的形狀約束當防禦縱深。

**它擋掉的是「不小心把原文塞進去」，擋不掉刻意用 ASCII 編碼原文的人**；bytes 層也
擋不掉一個合法值本身就是自然語言（例如一個很長的英文句子當識別碼）。

> 完整判準與它四次被收窄的過程在 [`CLAUDE.md`](CLAUDE.md) 的「例外：記憶層不是衍生物」
> 一節。**那一節刻意不列舉欄位**——那份清單前後漏了四次，而判準不會。本節是它的摘要，
> 兩者衝突時以 `CLAUDE.md` 為準。

## 全本機

搜尋就是讀本機的檔案。沒有 API key，沒有 embedding，沒有資料庫，**不對外連線**。

**但那不等於資料不外傳。** 這個工具的用途就是把找到的**原文**送進當前的 Claude context，而那段原文之後往哪裡去，
取決於當下的模型與客戶端，不是這個 repo 能保證的事。用它搜尋含第三方逐字內容的語料時，這一點必須自己判斷。

`~/.claude-ltm/memory/` 是另一回事：它只存指標、統計與封閉集合的類別標籤，所以**即使被備份或同步**也不含
第三方逐字內容——在上一節寫明的限度內（它擋的是「不小心塞進去」，不是刻意編碼）。

## 狀態

```bash
ltm query flock inode             # 找同時或部分含這些詞的對話；預設只搜目前專案、不含 subagent
ltm query '"write lock" flock'    # 要含空白的詞用雙引號包起來
ltm query flock --all-projects --include-subagents --json
ltm mark <presentation-id> 1 --opened   # 記一次互動（目前只有 --compare 的呈現可以記）
ltm memory                        # 檢查記憶層，列出讀不回來的紀錄（唯讀）
ltm memory --prune                # 丟掉那些紀錄，先備份原檔
ltm memory --prune --force        # 連「一筆都不剩」也照做（換代後常是這個情況）
ltm mcp                           # MCP server；由 client 啟動
```

**怎麼找**：每個詞逐字比對，英文不分大小寫，中文的繁體與簡體都找；最多 8 個詞。含越多個詞的排越前面，同樣多時
先看詞有多少見，再看時間。同一個字的不同寫法算不同的詞：查「台灣」找不到「臺灣」，兩個都給。它不懂同義詞：換了說法的內容，要換幾個詞再查——所以主要的使用者是模型，不是人。搜得到的是對話文字與
工具呼叫的七個欄位（跑了什麼指令、讀了哪個檔），搜不到工具的輸出。

**怎麼擴大**：每次回應都寫明搜了哪裡、哪裡沒搜、加哪個參數。程式不自己擴大範圍，由模型決定要不要再查一次。

`ltm memory` 存在的理由很窄：記憶層是這裡**唯一不可重建**的資料，而它有兩類讀不
回來的紀錄——解不開的（半途中斷的 append），以及用已被取代的 anchor 定址規則寫的。
兩者都會讓整份歷史拒絕讀取，那是對的（安靜地少讀幾筆比讀不出來更糟），但沒有出路
的拒絕實際等同「歷史從此鎖死」。修剪是唯一會從 canonical 儲存移除資料的路徑，所以
它只刪讀不回來的那些、呼叫端無法指定刪哪一筆、而且動手前一定先備份。

**`ltm memory` 只涵蓋 `events.jsonl`，不涵蓋 `presentations.jsonl`，而那是刻意的。**
呈現紀錄有對等的**修復讀取**（讀得回來的部分救出來、跳過的行號報出來），但**沒有
prune**——理由見下一段：`--prune` 在它主要的觸發情境裡等於清空整份歷史，再開一個
同形狀的破壞性表面是複製一個已知危險。可復原性不需要用刪除達成（#36 的決定 D2）。

**「一筆都不剩」要明示。** anchor 定址規則換代之後，換代前寫的每一筆都是舊規則，
所以「全部讀不回來」是換代情境的**預設情況**而不是邊角——此時 `--prune` 會拒絕並
要求 `--force`。少了這道閘，使用者照著錯誤訊息的指示走一次就會把整份歷史清空，
而那個訊息說的是「丟掉讀不回來的那些」，不是「清空歷史」。

`ltm query` 的行為有幾點是刻意的，不是暫時的：

- **預設只搜當前 project**。工作目錄對應不到語料裡的 project 時，它會要求你用
  `--project` 或 `--all-projects` 明示，而不是安靜地擴大到整份語料。
- **預設不寫使用歷史**。`--record` **或 `--compare`** 才會寫 `shown` 事件——開發與
  檢查用的查詢會污染策略比較所依據的資料。**讀歷史不需要 `--record`**：
  `--strategy human-like` 會讀既有歷史來排序，但不寫入任何東西。
- **`--compare` 用兩個策略排同一份候選再交錯呈現**，並落地逐位置歸屬供事後計分。
  它隱含 `--record`、與 `--strategy` 互斥，而且**輸出不透露哪個位置來自哪一邊**——
  知道了就會影響接下來點哪一筆，而那個點擊正是要拿來計分的東西。
  **誠實邊界**：機制存在不等於有資料。計分靠 `ltm mark` 記下的互動，累積得夠之前，每一次比較都沒有結論。
- **結果按相關度分層回傳**。層由「少了幾個查詢詞」決定，策略只能在同一層裡調整順序。
- **同一則對話 turn 只算一段記憶**。session resume 會把舊 turn 複製進新檔案，那仍然是一筆，
  指標列出全部持有它的 session，不挑代表。

量測基線見 [`docs/measurements/`](docs/measurements/)，設計文件見
[`docs/superpowers/specs/`](docs/superpowers/specs/)。**本節不含任何效能宣稱**——
速度的數字以 `docs/measurements/` 底下的紀錄為準，而且只到各份紀錄寫明的範圍；2026-12-25 以前的紀錄量的是索引版。

## Related

- `PsychQuant/rush` — 自成 marketplace 的 Swift plugin 範本（binary + plugin shell + catalog）
- `PsychQuant/ai4o` — 既有的記憶系統實作（episodic/semantic、strength、consolidation），
  本專案的策略設計大量參考其 `docs/memory/`
