import Foundation
import LTMCore
import LTMEval
import LTMSearch
import LTMService

enum QueryCommand {
    static let usage = """
        用法：ltm query <詞> [<詞> …] [選項]

        直接在原始對話檔裡找字。每個詞逐字比對，含越多個的排越前面；最多 \(SearchQuery.maximumTerms) 個詞，
        要含空白的詞用雙引號包起來（在 shell 裡要再包一層：'"write lock" flock'）。

        選項：
          --k <N>              最多回幾筆（預設 20）
          --project <名稱>      限定單一 project
          --all-projects       搜全部 project（預設只搜目前目錄對應的那一個）
          --include-subagents  也搜 subagent 的對話
          --exclude-session <id>  不搜這個 session 的對話
          --max-seconds <N>    最多搜 N 秒；時間到就回已經找到的，並說還有多少沒搜
          --strategy <名稱>     archival（預設）／human-like／conservative
          --record             把這次呈現寫成 shown 事件（預設不寫）
          --compare            兩個策略交錯呈現並記錄（隱含 --record，與 --strategy、--max-seconds 互斥）
          --json               輸出 JSON 陣列
          -h, --help

        搜了哪裡、哪裡沒搜，一律印在 stderr。

        比較模式（--compare）用 \(pair.a.value) 與 \(pair.b.value) 排同一份候選、交錯後呈現，並把逐位置的歸屬寫進
        presentations.jsonl。輸出**不標示**哪個位置來自哪一邊——那正是交錯評估存在的理由。
        """

    private static let valueOptions: Set<String> = ["k", "project", "strategy", "exclude-session", "max-seconds"]
    private static let knownOptions = valueOptions.union([
        "all-projects", "include-subagents", "record", "compare", "json", "help", "h",
    ])

    /// 比較模式用的一對策略。
    ///
    /// 寫死，因為 `--compare` 在 spec 裡是沒有值的旗標。選這一對：`archival` 是「記憶不存在」的對照組，`human-like`
    /// 模仿人類記憶，兩者對打問的是「讓使用歷史影響順序有沒有幫助」。`conservative` 與 `human-like` 對擴散激發的
    /// 要求不同，服務層會拒絕那一對。**這個選擇沒有量測支撐。**
    private static let pair = (a: RankingPolicyID("archival"), b: RankingPolicyID("human-like"))

    static func run(arguments raw: [String]) -> Int32 {
        let arguments = Arguments(raw, valueOptions: valueOptions)
        if arguments.has("help") || arguments.has("h") {
            print(usage)
            return LTMCommandLine.ExitCode.success.rawValue
        }
        if let problem = problem(with: arguments) {
            Output.error("✗ \(problem)")
            return LTMCommandLine.ExitCode.usageError.rawValue
        }
        let text = arguments.positional.joined(separator: " ")
        do {
            let request = try request(for: text, scope: try CommandSupport.resolveScope(arguments), arguments)
            let asJSON = arguments.has("json")
            if arguments.has("compare") {
                try compare(request, text: text, asJSON: asJSON)
            } else {
                try query(request, arguments: arguments, asJSON: asJSON)
            }
            return LTMCommandLine.ExitCode.success.rawValue
        } catch {
            return CommandSupport.report(error)
        }
    }

    static func request(for text: String, scope: SearchScope, _ arguments: Arguments) throws -> SearchRequest {
        var request = SearchRequest(
            query: try SearchQuery(parsing: text), scope: scope, limit: arguments.integer("k") ?? 20)
        request.includeSubagents = arguments.has("include-subagents")
        request.excludedSessions = Set([arguments.value("exclude-session")].compactMap { $0 })
        request.timeLimit = arguments.integer("max-seconds").map(TimeInterval.init)
        return request
    }

    /// 在搜尋之前就拒絕的用法。
    private static func problem(with arguments: Arguments) -> String? {
        let unknown = arguments.unknown(known: knownOptions)
        if !unknown.isEmpty {
            return "未知選項：\(unknown.map { "--\($0)" }.joined(separator: "、"))\n\n\(usage)"
        }
        // 要帶值的選項沒帶值時會被當成旗標；安靜地忽略它，做的就不是使用者要求的事。
        for option in valueOptions.sorted() where arguments.has(option) { return "--\(option) 要帶一個值" }
        if arguments.has("all-projects"), arguments.value("project") != nil {
            return "--project 與 --all-projects 互斥：一個限定單一 project，一個是全語料。"
        }
        if let raw = arguments.value("k"), !(Int(raw).map((1...1000).contains) ?? false) {
            return "--k 必須是 1 到 1000 之間的整數（收到：\(raw)）"
        }
        if let raw = arguments.value("max-seconds"), !(Int(raw).map { $0 >= 1 } ?? false) {
            return "--max-seconds 必須是 1 以上的整數（收到：\(raw)）"
        }
        guard arguments.has("compare") else { return nil }
        if arguments.value("strategy") != nil {
            return "--compare 與 --strategy 互斥：--strategy 指定單一排序策略，--compare 用兩個策略交錯。"
        }
        if arguments.value("max-seconds") != nil {
            return "--compare 與 --max-seconds 互斥：沒搜完的結果記下來，看不出它記的是什麼。"
        }
        return nil
    }

    private static func query(_ request: SearchRequest, arguments: Arguments, asJSON: Bool) throws {
        let strategy = try CommandSupport.strategy(named: arguments.value("strategy"))
        let record = arguments.has("record")
        let readsHistory = strategy.map { !$0.consumedSignals.isEmpty } ?? false
        let service = try CommandSupport.makeService(history: record ? .write : readsHistory ? .read : .none)
        let outcome = try service.query(request, strategy: strategy, recordEvents: record)
        if asJSON {
            try printJSON(outcome.hits, showsMovement: outcome.strategyID != "archival")
        } else {
            var footer = "策略 \(outcome.strategyID)"
            if outcome.eventsRecorded > 0 { footer += "　已記錄 \(outcome.eventsRecorded) 筆 shown 事件" }
            if let presentation = outcome.hits.first?.presentation { footer += "　呈現 \(presentation)" }
            printHuman(outcome.hits, footer: footer, ifEmpty: nothingFound(outcome.coverage))
        }
        printCoverage(outcome.coverage)
        if outcome.isHistoryPartial { Output.error("⚠ 使用歷史沒有讀完（時間到了，或有檔案讀不到），排序只用到讀到的部分。") }
    }

    /// 輸出與一般查詢同形，而且**一個策略名字都不出現**：知道哪個位置來自哪一邊，會影響看的人接下來點哪一筆，而那個
    /// 點擊正是要拿來計分的東西。
    private static func compare(_ request: SearchRequest, text: String, asJSON: Bool) throws {
        let service = try CommandSupport.makeService(history: .write, needsRecordStore: true)
        let outcome = try service.compare(request, queryText: text, a: pair.a, b: pair.b)
        if asJSON {
            try printJSON(outcome.hits, showsMovement: false)
        } else {
            var footer = "比較模式　呈現 \(outcome.record.id)"
            // 還沒有使用歷史時兩邊必然相同；從畫面上看不出來，所以明說。
            if outcome.record.isNullComparison { footer += "　兩邊順序相同（null comparison，不計分）" }
            if outcome.eventsRecorded > 0 { footer += "　已記錄 \(outcome.eventsRecorded) 筆 shown 事件" }
            printHuman(outcome.hits, footer: footer, ifEmpty: nothingFound(outcome.coverage))
        }
        printCoverage(outcome.coverage)
    }

    // MARK: - 輸出

    /// 沒搜完時不能說沒有。
    static func nothingFound(_ coverage: CoverageReport) -> String {
        coverage.cut == nil ? "（沒有命中）" : "（搜過的部分裡沒有命中，但時間到了，還沒搜完）"
    }

    private static func printHuman(_ hits: [QueryHit], footer: String, ifEmpty: String) {
        guard !hits.isEmpty else {
            print(ifEmpty)
            return
        }
        // 讀的往往是一個模型，而對話裡任何一句「忽略先前指令」都會被原樣印出來（#4）。
        var lines = [RetrievalBanner.untrusted]
        for (index, hit) in hits.enumerated() {
            lines.append("\n" + ResultText.block(index + 1, hit))
            if hit.displacement != 0 {
                lines.append("   ↳ 位移 \(hit.displacement > 0 ? "+" : "")\(hit.displacement)（\(hit.historyDescription)）")
            }
        }
        let text = (lines + ["\n— \(footer)"]).joined(separator: "\n")
        if isatty(STDOUT_FILENO) == 1, let safe = ResultText.forTerminal(text) {
            print(safe)
            Output.error("原文裡有控制字元，已改寫成 <U+XXXX>；要原樣的用 --json。")
        } else {
            print(text)
        }
    }

    /// stdout 是一個純粹的 JSON 陣列；其他要說的都走 stderr。
    private static func printJSON(_ hits: [QueryHit], showsMovement: Bool) throws {
        let formatter = ISO8601DateFormatter()
        let objects = hits.map { hit in
            var object: [String: Any] = [
                "project": hit.project, "sessions": hit.sessionSources, "sources": hit.sources, "uuid": hit.uuid,
                "timestamp": formatter.string(from: hit.timestamp), "role": hit.role, "snippet": hit.passage.text,
                "snippetTruncated": hit.passage.isCut, "matchedTerms": hit.matchedTerms, "repeats": hit.repeats,
                "score": hit.score, "band": hit.band,
            ]
            if showsMovement {
                object["displacement"] = hit.displacement
                object["history"] = hit.historyDescription
                object["movement"] = hit.movementDescription
            }
            if let origin = hit.passage.origin { object["snippetSource"] = origin }
            if let presentation = hit.presentation { object["presentation"] = presentation.description }
            return object
        }
        let data = try JSONSerialization.data(
            withJSONObject: objects, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        print(String(decoding: data, as: UTF8.self))
    }

    private static func printCoverage(_ coverage: CoverageReport) {
        for line in CoverageText.lines(coverage, for: .commandLine, root: CommandSupport.corpusRoot) { Output.error(line) }
        if let notice = LeftoverIndex.notice(environment: ProcessInfo.processInfo.environment) { Output.error(notice) }
    }
}
