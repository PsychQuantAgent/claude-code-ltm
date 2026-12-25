import Foundation
import LTMCore
import LTMMemory
import LTMSearch
import LTMService

/// 把檢索暴露成 MCP tool（#24、#91）。
///
/// 分兩步：第一次只搜目前專案的對話，回應裡寫明哪些範圍沒搜、用哪個參數加進來；要不要擴大由模型決定，這裡不自己擴大。
///
/// 輸出是文字而不是結構化 JSON：讀它的是一個模型，而**指標必須和內容在同一段文字裡**才不會被拆散。
public enum RetrievalTool {
    /// 一次呼叫最多搜幾秒的預設值。**這是起始值，不是量測得來的**：端到端預算是 30 秒（`docs/latency-budget.md`），
    /// 其餘留給啟動與輸出。
    public static let defaultSearchSeconds = 20
    /// 回應的長度上限，以 UTF-16 計。
    static let maximumAnswerLength = 49_000
    static let limits = 1...50

    /// server 啟動時定下來的事。
    public struct Configuration: Sendable {
        var corpusRoot: URL
        var workingDirectory: String
        /// 找不到這次呼叫的識別碼時用的 session。`/clear` 之後它會是上一段對話的。
        var fallbackSession: String?
        var searchSeconds: Int
        /// 每個回應都帶的說明，錯誤的回應也帶：設錯的環境變數沒生效，要說出來。
        var notes: [String]
        /// 只有第一個回應帶的說明。
        var firstAnswerNote: String?

        public init(environment: [String: String], workingDirectory: String) {
            corpusRoot = environment["LTM_CORPUS_ROOT"].map { URL(fileURLWithPath: $0) } ?? CorpusLocation.readOnlyRoot
            self.workingDirectory = workingDirectory
            fallbackSession = environment["CLAUDE_CODE_SESSION_ID"].flatMap { $0.isEmpty ? nil : $0 }
            searchSeconds = defaultSearchSeconds
            notes = []
            firstAnswerNote = LeftoverIndex.notice(environment: environment)
            guard let raw = environment["LTM_MCP_SEARCH_SECONDS"] else { return }
            if let seconds = Int(raw), seconds > 0 {
                searchSeconds = seconds
            } else {
                notes = ["LTM_MCP_SEARCH_SECONDS 要是正整數，收到「\(ResultText.abbreviated(raw))」，改用預設的 \(defaultSearchSeconds) 秒。"]
            }
        }
    }

    public static func make(_ configuration: Configuration) -> MCPTool {
        let firstAnswer = FirstOnly(configuration.firstAnswerNote)
        return MCPTool(
            name: "ltm_query",
            description: """
                在這台機器過去的 Claude Code 對話裡找字，直接讀原始對話檔。query 給幾個短的關鍵詞，不要給整句話：每個詞\
                逐字比對，含越多個的排越前面。找不到就換說法再查（同義詞、英文原文、檔名、指令）。預設只搜目前專案的\
                對話；回應會寫明哪些範圍沒搜、用哪個參數加進來。每筆結果附原始檔的路徑（相對於回應裡寫的那個目錄）與 turn \
                的 uuid，需要上下文時去讀那個檔。
                """,
            inputSchema: [
                "type": "object",
                "properties": [
                    "query": [
                        "type": "string",
                        "description": """
                            以空白分開的關鍵詞，最多 \(SearchQuery.maximumTerms) 個；要含空白的詞用雙引號包起來。\
                            英文不分大小寫，中文的繁體與簡體都會找；同一個字的不同寫法（台／臺）要各給一個詞。
                            """,
                    ],
                    "limit": [
                        "type": "integer", "minimum": limits.lowerBound, "maximum": limits.upperBound,
                        "description": "最多回幾筆，預設 10",
                    ],
                    "all_projects": [
                        "type": "boolean",
                        "description": "搜全部專案，預設 false。較慢，而且會把別的專案的內容帶進這段對話",
                    ],
                    "include_subagents": ["type": "boolean", "description": "也搜 subagent 的對話，預設 false"],
                    "include_current_session": ["type": "boolean", "description": "也搜目前這段對話，預設 false"],
                ],
                "required": ["query"],
                "additionalProperties": false,
            ]
        ) { call in
            do {
                return try answer(call, configuration, firstAnswer)
            } catch where !configuration.notes.isEmpty {
                throw AnnotatedError(base: error, notes: configuration.notes)
            }
        }
    }

    private static func answer(
        _ call: MCPCall, _ configuration: Configuration, _ firstAnswer: FirstOnly
    ) throws -> String {
        let started = Date()
        let arguments = try Arguments(call.arguments)
        let root = configuration.corpusRoot
        let project = LTMService.projectName(forWorkingDirectory: configuration.workingDirectory, corpusRoot: root)
        guard arguments.allProjects || project != nil else {
            throw ServiceError.ambiguousScope(workingDirectory: configuration.workingDirectory)
        }
        var request = SearchRequest(
            query: arguments.query, scope: arguments.allProjects ? .allProjects : .project(project ?? ""),
            limit: arguments.limit)
        request.includeSubagents = arguments.includeSubagents
        request.isCancelled = call.isCancelled
        if !arguments.includeCurrentSession {
            // 認出目前這段對話也要讀檔，所以算在同一個時間裡，最多用掉一半。
            let caller = call.toolUseID.flatMap { id in
                CallingSession.find(toolUseID: id, project: project, corpusRoot: root) {
                    call.isCancelled() || -started.timeIntervalSinceNow >= Double(configuration.searchSeconds) / 2
                }
            }
            request.excludedSessions = Set([caller ?? configuration.fallbackSession].compactMap { $0 })
        }
        request.timeLimit = Double(configuration.searchSeconds) + started.timeIntervalSinceNow
        let outcome = try LTMService(corpusRoot: root).query(request)
        return render(outcome, root: root, notes: configuration.notes + [firstAnswer.take()].compactMap { $0 })
    }

    static func render(_ outcome: QueryOutcome, root: URL, notes: [String]) -> String {
        let before = notes.map { "⚠ \($0)" }
        let after = CoverageText.lines(outcome.coverage, for: .tool, root: root)
        guard !outcome.hits.isEmpty else {
            // 沒搜完時不能說沒有。
            let advice =
                (outcome.coverage.cut == nil ? "沒有找到。" : "搜過的部分裡沒有找到，但時間到了，還沒搜完。")
                + "換個說法再查（同義詞、英文原文、檔名、指令），或照下面擴大範圍。"
            return (before + [advice] + after).joined(separator: "\n")
        }
        let head = (before + [RetrievalBanner.untrusted, RetrievalBanner.authorityRule]).joined(separator: "\n")
        var tail = after.joined(separator: "\n")
        var room = maximumAnswerLength - head.utf16.count - tail.utf16.count
        let share = room / outcome.hits.count - 2
        var blocks: [String] = []
        for (index, hit) in outcome.hits.enumerated() {
            let block = ResultText.block(index + 1, hit, maximumLength: share)
            // 段落縮到最短仍放不下，只會是路徑長得離譜；那時少列幾筆並說出來。
            guard block.utf16.count + 2 <= room else {
                tail = "⚠ 還有 \(outcome.hits.count - index) 筆放不下，把 limit 調小再查。\n" + tail
                break
            }
            room -= block.utf16.count + 2
            blocks.append(block)
        }
        return ([head] + blocks + [tail]).joined(separator: "\n\n")
    }

    /// 錯誤之後附上每個回應都要帶的說明。
    struct AnnotatedError: Error, CustomStringConvertible {
        let base: any Error
        let notes: [String]
        var description: String { (["\(base)"] + notes.map { "⚠ \($0)" }).joined(separator: "\n") }
    }

    /// 只給第一個來拿的人。
    private final class FirstOnly: @unchecked Sendable {
        private let lock = NSLock()
        private var value: String?
        init(_ value: String?) { self.value = value }
        func take() -> String? {
            lock.lock()
            defer {
                value = nil
                lock.unlock()
            }
            return value
        }
    }
}

extension RetrievalTool {
    /// 檢查過的參數。
    ///
    /// 不認得的參數、型別不對的值都是錯誤，不忽略也不換成預設：那樣模型會以為自己搜了其實沒搜的範圍。
    struct Arguments {
        let query: SearchQuery
        let limit: Int
        let allProjects: Bool
        let includeSubagents: Bool
        let includeCurrentSession: Bool

        private static let names = ["query", "limit", "all_projects", "include_subagents", "include_current_session"]

        init(_ raw: [String: Any]) throws {
            let unknown = raw.keys.filter { !Self.names.contains($0) }.sorted()
            guard unknown.isEmpty else {
                throw ArgumentError(
                    "不認得的參數：\(unknown.map { ResultText.abbreviated($0) }.joined(separator: "、"))。"
                        + "可用的是 \(Self.names.joined(separator: "、"))。")
            }
            guard let text = raw["query"] else { throw ArgumentError("缺少 query。") }
            guard let text = text as? String else { throw ArgumentError("query 要是字串。") }
            do {
                query = try SearchQuery(parsing: text)
            } catch {
                throw ArgumentError("query 不能用：\(error)")
            }
            if let value = raw["limit"] {
                guard !Self.isBoolean(value), let number = value as? Int, limits.contains(number) else {
                    throw ArgumentError("limit 要是 \(limits.lowerBound) 到 \(limits.upperBound) 的整數。")
                }
                limit = number
            } else {
                limit = 10
            }
            allProjects = try Self.flag("all_projects", in: raw)
            includeSubagents = try Self.flag("include_subagents", in: raw)
            includeCurrentSession = try Self.flag("include_current_session", in: raw)
        }

        private static func flag(_ name: String, in raw: [String: Any]) throws -> Bool {
            guard let value = raw[name] else { return false }
            guard isBoolean(value), let flag = value as? Bool else { throw ArgumentError("\(name) 要是 true 或 false。") }
            return flag
        }

        /// JSON 的 `1` 與 `true` 都會變成 `NSNumber`，用 `as?` 分不出來。
        private static func isBoolean(_ value: Any) -> Bool {
            CFGetTypeID(value as CFTypeRef) == CFBooleanGetTypeID()
        }
    }

    struct ArgumentError: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }
}
