// swift-tools-version: 6.0
import PackageDescription

// 依賴方向是單向的，且刻意如此：LTMCore 什麼都不依賴，所以 anchor／event
// 這兩個 canonical 值型別不可能反過來依賴搜尋或策略。
//
// **但依賴圖擋不住「retrieval 繞過 seam 讀事件」**——見下方 LTMQuery 那條的
// 誠實邊界。這個檔頭先前寫的是「在這個圖裡是編譯錯誤，不是紀律問題」，那句話
// 已被實測推翻（#1 verify R1），而 R1 的更正只改了下面的 target 註解、漏了這裡，
// 於是同一個檔案自相矛盾（R2 的 logic 與 regression 兩個 lens 各自指出）。
// **依賴圖的執行點就在下面這份宣告，沒有別的地方。**
//
// 先前每個測試 target 各有一個 `ModuleGraphTests.swift`，內容只有 import 與
// 註解，其中一份宣稱「這些 import 本身就是斷言：若模組依賴圖被改壞，這個檔案
// 會編譯失敗」。不成立（#1 verify R5）：反向依賴 LTMCore 會在套件解析／建置時
// 失敗，與那個檔案無關；import 兩個 target 本來就依賴的模組，斷言不了任何
// `swift build` 沒做的事。唯一可能載重的那份（LTMQuery 不得看到 LTMMemory）
// 從未嘗試那個 import，所以同樣什麼都沒斷言。三份已刪除，理由留在這裡。
//
// Swift 沒有「斷言某個 import 會失敗」的機制，所以這條約束的執行點只能是
// 下面的 `dependencies:` 清單本身——它是編譯期強制的，只是強制它的是 SwiftPM
// 而不是一個測試檔。
let package = Package(
    name: "claude-code-ltm",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "LTMCore", targets: ["LTMCore"]),
        .library(name: "LTMMemory", targets: ["LTMMemory"]),
        .library(name: "LTMQuery", targets: ["LTMQuery"]),
        .library(name: "LTMEval", targets: ["LTMEval"]),
        .library(name: "LTMSearch", targets: ["LTMSearch"]),
        .library(name: "LTMService", targets: ["LTMService"]),
        .executable(name: "ltm", targets: ["ltm"]),
    ],
    targets: [
        .target(name: "LTMCore"),
        .target(name: "LTMMemory", dependencies: ["LTMCore"]),
        // LTMQuery 刻意不依賴 LTMMemory：策略拿的是 LTMCore 裡的 `Projection`
        // 值型別，看不到 `FileEventStore`。
        //
        // **誠實邊界（#1 verify 2026-08-11，devils-advocate 實測推翻原宣稱）**：
        // 這條依賴宣告擋住的只是那個**便利型別**。JSON Lines 的格式與
        // `Event: Codable` 都住在 LTMCore，所以 LTMQuery 用 Foundation 就能把
        // canonical 事件檔整份讀回來——DA 加了一個沒有 import LTMMemory 的測試，
        // 通過了。原本各處寫的「編譯期事實」是**過度宣稱**，已全數降級為
        // 「依賴宣告上的慣例」。
        //
        // **「移出 LTMCore 就會成真」是錯的**，而這裡先前正是那樣寫的。移走
        // `Event` 的編碼表示只拿掉一個**便利型別**——讀那個檔需要的是
        // `Data(contentsOf:)` 與 `JSONSerialization`，兩者都在 Foundation，而格式
        // 是 line-delimited JSON。**理由不是「那兩個反例沒用到要被移走的型別」**
        // ——其中一個用了 `CorpusReader`，把它變 internal 會讓那個測試編不過。
        // 理由是**兩個反例都能用標準函式庫重寫並再次通過**：藏起型別拿掉的是
        // 某一段程式碼，不是它行使的那個 capability。
        //
        // 依賴圖控制的是 API 可及性，不是 capability。**在一個模組能開檔案的語言裡，
        // 「不要讀某個檔」沒有型別層的表達方式。**
        //
        // 真正在守的是別的東西，逐一具名寫在 `memory-strategy` spec 的
        // 「MemoryStrategy is the sole seam between retrieval and memory」
        // requirement 裡：排序正確性由 seam 在入口跑的那組檢查守、隱私由 canonical
        // store 的 bytes 層 round-trip 守。**理由與檢查的條數都只寫在那裡一份**
        // ——這裡不重述。同一個理由寫在多處就是多份會漂移的規格，而這一行正是
        // 實例：它寫著「七道檢查」撐過了 #14 的兩輪修正，第三輪才被抓到。
        .target(name: "LTMQuery", dependencies: ["LTMCore"]),
        .target(name: "LTMEval", dependencies: ["LTMCore", "LTMMemory", "LTMQuery"]),
        // 搜尋層：直接在對話檔裡找字。只依賴 LTMCore 的值型別（`Turn` / `Anchor` / `CorpusReader`），看不到策略也
        // 看不到事件儲存——搜尋不得因為「順手」而讀使用歷史。
        .target(name: "LTMSearch", dependencies: ["LTMCore"]),
        // Facade：唯一同時看得到搜尋、策略與事件儲存的地方。CLI 與 MCP 都只是它的薄 adapter——邏輯寫進 adapter
        // 就是缺陷，因為那會讓兩個介面的行為漂移，而不變式測試只蓋得到其中一邊。
        // LTMEval 在這條清單裡，因為**比較模式住在服務層**：搬進 CLI 會讓第二個呼叫端必須重寫一遍。
        .target(
            name: "LTMService",
            dependencies: ["LTMCore", "LTMSearch", "LTMQuery", "LTMMemory", "LTMEval"]),
        // CLI。**不引入 swift-argument-parser**：零第三方依賴是隱私邊界的一部分
        // （每一個依賴都是一條需要自己審的供應鏈），手寫解析的成本遠低於那個代價。
        .target(
            name: "LTMMCP", dependencies: ["LTMService", "LTMCore", "LTMMemory", "LTMSearch"]),
        // **單一 executable。** MCP server 是 `ltm mcp` 子命令而不是第二個
        // binary——理由在 `Sources/ltm/MCPCommand.swift`：出貨 pipeline 是單
        // binary 假設，餵它兩個只有一個會出貨且不報錯。
        // 宣告刻意留在**一行**：`PackageDependencyTests` 對 `.executableTarget(name: "ltm"`
        // 下字面比對。把它拆行會讓那條測試紅，而放寬那條測試等於讓它不再看著任何東西。
        .executableTarget(name: "ltm", dependencies: ["LTMService", "LTMCore", "LTMEval", "LTMMCP", "LTMQuery", "LTMSearch", "LTMMemory"]),
        // 量測工具。是 target 而不是 `swiftc` 單檔：它要用搜尋層的型別，複製一份 source 進來就是第二個寫者。
        // 自己的目錄，所以不需要 `exclude` 清單。
        .executableTarget(name: "measure-search", dependencies: ["LTMSearch"], path: "scripts/measure-search"),
        // 測試共用的合成語料與「執行 ltm」。不是產品，出貨的東西不依賴它。
        .target(name: "LTMTestSupport", path: "Tests/LTMTestSupport"),
        .testTarget(name: "LTMMemoryTests", dependencies: ["LTMCore", "LTMMemory"]),
        .testTarget(name: "LTMQueryTests", dependencies: ["LTMCore", "LTMQuery"]),
        .testTarget(
            name: "LTMMCPTests", dependencies: ["LTMMCP", "LTMCore", "LTMSearch", "LTMService", "LTMTestSupport"]),
        .testTarget(name: "LTMEvalTests", dependencies: ["LTMCore", "LTMMemory", "LTMQuery", "LTMEval"]),
        .testTarget(name: "LTMSearchTests", dependencies: ["LTMCore", "LTMSearch", "LTMTestSupport"]),
        .testTarget(
            name: "LTMServiceTests",
            dependencies: [
                "LTMCore", "LTMSearch", "LTMService", "LTMQuery", "LTMMemory", "LTMEval", "LTMTestSupport", "ltm",
            ]),
    ]
)
