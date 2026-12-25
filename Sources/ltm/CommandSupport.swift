import Foundation
import LTMCore
import LTMEval
import LTMMemory
import LTMQuery
import LTMSearch
import LTMService

/// 子命令共用的組裝。
///
/// 路徑可由環境變數覆寫：多語料（另一台機器的備份、匯出的歷史）本來就需要它，端到端測試需要的也是同一個能力。
/// 覆寫**不會**放寬守衛——記憶層的根仍然不得落在語料內，語料仍然只讀不寫。
enum CommandSupport {
    static var corpusRoot: URL {
        ProcessInfo.processInfo.environment["LTM_CORPUS_ROOT"].map { URL(fileURLWithPath: $0) }
            ?? CorpusLocation.readOnlyRoot
    }

    enum History {
        case none
        /// 只讀。還沒有歷史時不建立任何東西，也不必有密鑰。
        case read
        case write
    }

    /// - Parameter history: 這次呼叫要不要用到使用歷史。**讀與寫是兩件事**：`--strategy human-like` 不帶 `--record`
    ///   時要讀得到歷史，但一個檔都不能建。
    static func makeService(history: History, needsRecordStore: Bool = false) throws -> LTMService {
        if history == .none { return LTMService(corpusRoot: corpusRoot) }
        // **建立任何東西之前**先驗根：違反不變式 1 的是那個 mkdir，不是之後的 append。
        let root = try validatedMemoryRoot()
        if history == .read, !FileManager.default.fileExists(atPath: root.appendingPathComponent("events.jsonl").path) {
            return LTMService(corpusRoot: corpusRoot)
        }
        return LTMService(
            corpusRoot: corpusRoot,
            eventStore: try FileEventStore(url: memoryEventsURL(validatedRoot: root), policy: corpusPolicy()),
            recordStore: needsRecordStore
                ? try FilePresentationRecordStore(url: memoryFile("presentations.jsonl", inValidated: root)) : nil,
            // 歷史裡的 anchor 是用使用者的密鑰算的。讀不到就失敗，不退回隨機金鑰：那會讓每一筆歷史都對不上而沒有訊息。
            anchorKey: try AnchorKeyStore.loadOrCreate())
    }

    static func corpusPolicy() -> CorpusPolicy { CorpusPolicy(corpusRoots: [corpusRoot]) }

    /// 記憶層的根，**確認過不在語料裡**。判定沿用 `CorpusPolicy`，不自己重寫一份：漂移的方向會是放行。
    static func validatedMemoryRoot() throws -> URL {
        let base =
            ProcessInfo.processInfo.environment["LTM_MEMORY_ROOT"].map { URL(fileURLWithPath: $0) }
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".claude-ltm")
        let root = base.appendingPathComponent("memory")
        guard !corpusPolicy().isInsideReadOnlyCorpus(root) else { throw ServiceError.rootInsideCorpus(path: root.path) }
        return root
    }

    /// 使用歷史：`~/.claude-ltm/memory/events.jsonl`。
    static func memoryEventsURL(validatedRoot root: URL) throws -> URL {
        try memoryFile("events.jsonl", inValidated: root)
    }

    /// 呈現紀錄與事件分成兩個檔：形狀不同，混在一起讀取端得先猜每一行是哪一種。
    private static func memoryFile(_ name: String, inValidated root: URL) throws -> URL {
        // WRITE-SITE: cli-memory-root-mkdir
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root.appendingPathComponent(name)
    }

    /// 解析查詢範圍。無法決定時**要求明示**，不擴大成全語料。
    static func resolveScope(_ arguments: Arguments) throws -> SearchScope {
        if arguments.has("all-projects") { return .allProjects }
        if let named = arguments.value("project") { return .project(named) }
        let directory = FileManager.default.currentDirectoryPath
        guard let project = LTMService.projectName(forWorkingDirectory: directory, corpusRoot: corpusRoot) else {
            throw ServiceError.ambiguousScope(workingDirectory: directory)
        }
        return .project(project)
    }

    /// 由使用者打的字組出策略；省略時回 `nil`，由 facade 用預設的 archival。
    ///
    /// 先 `validating` 再建構：命令列參數是外來資料，而 `RankingPolicyID(_:)` 對非法值會中止行程（#33）。
    static func strategy(named name: String?) throws -> (any MemoryStrategy)? {
        guard let name else { return nil }
        guard let id = try? RankingPolicyID(validating: name), let strategy = StrategyRegistry.make(id) else {
            throw ServiceError.unknownStrategy(name: name)
        }
        return strategy
    }

    /// 印出錯誤並回傳結束碼。訊息由錯誤自己給，這裡只決定結束碼。
    static func report(_ error: any Error) -> Int32 {
        let (message, code) = describe(error)
        Output.error("✗ \(message)")
        return code.rawValue
    }

    private static func describe(_ error: any Error) -> (String, LTMCommandLine.ExitCode) {
        switch error {
        case let error as ServiceError:
            switch error {
            case .markRequiresEventStore, .markRequiresRecordStore, .comparisonRequiresStores, .unattributableResult:
                return ("\(error)", .stateError)
            case .markRequiresDeliberateKind, .presentationNotFound, .rankOutOfRange, .unknownStrategy,
                .incompatibleComparisonPair:
                return ("\(error)", .usageError)
            case .ambiguousScope: return ("\(error)", .scopeError)
            case .rootInsideCorpus: return ("\(error)", .corpusError)
            }
        case let error as SearchQueryError: return ("\(error)", .usageError)
        case CorpusError.projectNotFound: return ("\(error)", .scopeError)
        case is CorpusError: return ("\(error)", .corpusError)
        // 會讀歷史的策略與 `mark` 都可能撞上記憶層的錯誤；裸的 enum 說不出怎麼補救。
        case let error as EventStoreError: return (MemoryCommand.describe(error), .stateError)
        case let error as InterleavingViolation: return ("交錯比較失敗：\(error)", .stateError)
        default: return ("\(error)", .stateError)
        }
    }
}
