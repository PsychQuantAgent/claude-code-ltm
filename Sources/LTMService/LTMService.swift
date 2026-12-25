import Foundation
import LTMCore
import LTMEval
import LTMMemory
import LTMQuery
import LTMSearch

/// 一筆回傳給呼叫端的結果。
///
/// **檢索負責導航，不負責當答案**（不變式 3 的推論），所以帶的是逐字的段落與指標，不是摘要。
public struct QueryHit: Sendable, Equatable {
    public let project: String
    /// 持有這則 turn 的每一個（搜過的）檔各自的 session，至少一個。集合，**不得挑一個當代表**（#25）。
    public let sessionSources: [String]
    /// 那些檔相對於語料根的路徑。
    public let sources: [String]
    public let uuid: String
    public let timestamp: Date
    public let role: String
    public let passage: Passage
    public let matchedTerms: [String]
    /// 另外至少有幾則文字相同的 turn。
    public let repeats: Int
    public let score: Double
    public let band: Int
    /// 相對於純檢索順序的位移（正數代表上移）。交錯呈現沒有這個概念，一律 0。
    public let displacement: Int
    /// 這一筆自己的使用歷史狀態。
    public let historyDescription: String
    /// 實際發生的位移方向與幅度。
    public let movementDescription: String
    public let anchor: Anchor
    /// 這次呈現的識別碼，同一次查詢的所有命中共用。只在有記錄事件時才有——沒有事件檔可寫，就沒有指標可以指（#15）。
    public let presentation: PresentationID?
}

public struct QueryOutcome: Sendable {
    public let hits: [QueryHit]
    public let strategyID: String
    public let coverage: CoverageReport
    /// 寫了幾筆 `shown` 事件（未開啟記錄時為 0）。
    public let eventsRecorded: Int
}

/// 唯一同時看得到搜尋、策略與事件儲存的地方。CLI 與 MCP server 都只是它的 adapter。
public struct LTMService {
    public let corpusRoot: URL
    private let eventStore: (any EventStore)?
    /// 呈現紀錄的存放。比較模式與 `mark` 以外的路徑不碰它。
    private let recordStore: (any PresentationRecordStore)?
    private let anchorKey: AnchorKey

    /// - Parameter anchorKey: 要讀寫使用歷史時必須是使用者的那一把，否則算出來的 anchor 對不上已經記下的事件，而且
    ///   不會有錯誤訊息。不碰歷史時 anchor 只在這個行程裡用來對照，預設的隨機金鑰就夠了，也就不必去問鑰匙圈。
    public init(
        corpusRoot: URL, eventStore: (any EventStore)? = nil, recordStore: (any PresentationRecordStore)? = nil,
        anchorKey: AnchorKey = .generate()
    ) {
        self.corpusRoot = corpusRoot
        self.eventStore = eventStore
        self.recordStore = recordStore
        self.anchorKey = anchorKey
    }

    /// 由工作目錄推出 project 名：把每個不是 ASCII 英數的字元換成 `-`；超過 200 個字元的，Claude Code 會截到 200
    /// 再接一段雜湊。
    ///
    /// 這條規則是觀察來的，不是契約，所以產生候選之後要確認目錄真的存在：猜錯時「查不到東西」與「查錯專案」都不會
    /// 有錯誤訊息。雜湊算不出來，截斷的名字就用前 200 個字元去找，剛好一個符合才算數。
    public static func projectName(
        forWorkingDirectory cwd: String, corpusRoot: URL = CorpusLocation.readOnlyRoot
    ) -> String? {
        let name = String(decoding: cwd.utf16.map(dashed), as: UTF8.self)
        guard name.count > 200 else {
            var isDirectory: ObjCBool = false
            let exists = FileManager.default.fileExists(
                atPath: corpusRoot.appendingPathComponent(name).path, isDirectory: &isDirectory)
            return exists && isDirectory.boolValue ? name : nil
        }
        let matches = ((try? FileManager.default.contentsOfDirectory(atPath: corpusRoot.path)) ?? [])
            .filter { $0.hasPrefix(name.prefix(200) + "-") }
        return matches.count == 1 ? matches[0] : nil
    }

    private static func dashed(_ unit: UInt16) -> UInt8 {
        switch unit {
        case 0x30...0x39, 0x41...0x5A, 0x61...0x7A: UInt8(unit)
        default: UInt8(ascii: "-")
        }
    }

    // MARK: - 查詢

    /// - Parameters:
    ///   - strategy: 省略時用 `archival`（不重排）。要看使用歷史的影響是明示的選擇。
    ///   - recordEvents: 是否寫 `shown` 事件。**預設不寫**——開發與檢查用的查詢會污染策略比較所依據的使用歷史。
    public func query(
        _ request: SearchRequest, strategy: (any MemoryStrategy)? = nil, recordEvents: Bool = false, now: Date = Date()
    ) throws -> QueryOutcome {
        let found = try TranscriptSearch(corpusRoot: corpusRoot).run(request)
        let turns = Candidates(found.turns, key: anchorKey)
        let chosen = strategy ?? ArchivalStrategy()
        // 分帶與排帶是搜尋做的，這裡只逐筆映射：在 seam 之外重排是 retrieval spec 明文禁止的。
        let ranked = try chosen.rerank(turns.ordered, with: try makeProjection(for: [chosen], now: now))
        let presentation: PresentationID? = recordEvents && eventStore != nil ? .random() : nil
        let hits = try ranked.map {
            try turns.hit(
                $0.candidate, displacement: $0.displacement, history: String(describing: $0.reason.history),
                movement: String(describing: $0.reason.movement), presentation: presentation)
        }
        var recorded = 0
        if recordEvents, let eventStore {
            recorded = try recordShown(hits, policy: chosen.id, in: eventStore, now: now, presentation: presentation)
        }
        return QueryOutcome(
            hits: hits, strategyID: chosen.id.value, coverage: found.coverage, eventsRecorded: recorded)
    }

    // MARK: - 比較

    /// 一次交錯比較的結果。
    ///
    /// **沒有 `strategyID`**：兩個都用了。誰貢獻了哪個位置寫在 `record.attribution` 裡，那是給計分用的，不是給看結果
    /// 的人用的——交錯評估存在的理由就是不讓看的人知道。
    public struct ComparisonOutcome: Sendable {
        public let hits: [QueryHit]
        /// 已落地的呈現紀錄。
        public let record: PresentationRecord
        public let coverage: CoverageReport
        public let eventsRecorded: Int
    }

    /// 用兩個策略排同一份候選，交錯呈現，並把紀錄與事件落地。
    ///
    /// 候選只取一次：分兩次搜尋的話，兩邊會因為語料在中間變動而不同，報告量到的就不是策略。
    ///
    /// 沒有使用歷史時每個 anchor 的淨強度都是 0，兩邊的順序逐字相同，交錯器把它標成 null comparison、計分略過。
    /// 那是被表達出來的狀態，不是失敗。
    ///
    /// - Parameter queryText: 只用來算兩件不留下內容的事：查詢類別標籤與起手方。
    public func compare(
        _ request: SearchRequest, queryText: String, a aID: RankingPolicyID, b bID: RankingPolicyID, now: Date = Date()
    ) throws -> ComparisonOutcome {
        guard let eventStore, let recordStore else { throw ServiceError.comparisonRequiresStores }
        // **收識別碼、在這裡組實例。** 呼叫端只轉述使用者打的字。
        guard let a = StrategyRegistry.make(aID) else { throw ServiceError.unknownStrategy(name: aID.value) }
        guard let b = StrategyRegistry.make(bID) else { throw ServiceError.unknownStrategy(name: bID.value) }
        let demands = [a, b].filter { !$0.consumedSignals.isEmpty }
        guard Set(demands.map(\.appliesSpreadingActivation)).count <= 1 else {
            throw ServiceError.incompatibleComparisonPair(a: a.id.value, b: b.id.value)
        }

        let found = try TranscriptSearch(corpusRoot: corpusRoot).run(request)
        let turns = Candidates(found.turns, key: anchorKey)
        let interleaving = try InterleavingHarness(generation: Self.generation).present(
            query: queryText, candidates: turns.ordered, projection: try makeProjection(for: demands, now: now),
            a: a, b: b, startingSide: InterleavingHarness.Side.balanced(seed: queryText))
        let hits = try interleaving.presented.map {
            // 交錯清單裡的位置是兩份排序輪流取用的產物，不是哪個策略把它移到那裡，所以位移是 0。
            try turns.hit(
                $0, displacement: 0, history: "interleaved", movement: "interleaved", presentation: interleaving.record.id)
        }
        // 沒有東西被呈現，就沒有呈現紀錄（#36）：零筆的紀錄沒有起手方，計進分母只會稀釋交錯平衡的統計。
        var recorded = 0
        if !hits.isEmpty {
            // **紀錄先落地，事件後落地。** 反過來的話，崩在兩者之間會留下指向不存在紀錄的事件。
            try recordStore.append(interleaving.record)
            // 交錯呈現不歸屬任何一個策略，用保留值 `interleaved`；逐位置的歸屬在紀錄裡（`memory-events`，#36）。
            recorded = try recordShown(
                hits, policy: .interleaved, in: eventStore, now: now, presentation: interleaving.record.id)
        }
        return ComparisonOutcome(
            hits: hits, record: interleaving.record, coverage: found.coverage, eventsRecorded: recorded)
    }

    /// 世代識別碼：檢索規則的版本。新舊規則產生的結果清單不能放在一起比，所以規則換了世代就換。
    ///
    /// **不含時間**：`ComparisonScorer` 要求事件與它所屬的呈現紀錄帶同一個世代，而互動一定發生在呈現之後（#33）。
    static let generation = GenerationID(TranscriptSearch.ruleVersion)

    /// 搜尋結果與它們的 anchor。
    private struct Candidates {
        let ordered: [Candidate]
        private let turns: [Anchor: ScoredTurn]

        init(_ found: [ScoredTurn], key: AnchorKey) {
            let anchored = found.map { turn in
                (
                    // source 是 project 指紋而不是 session：session 會隨 resume 改變，使用歷史會跟著蒸發。
                    Anchor(
                        source: ProjectFingerprint.of(turn.project),
                        turn: Turn(id: turn.uuid, role: turn.role, timestamp: turn.timestamp, text: turn.text),
                        span: 0..<turn.text.unicodeScalars.count, key: key),
                    turn
                )
            }
            ordered = anchored.map { Candidate(anchor: $0, baseScore: $1.score, band: RelevanceBand(rank: $1.band)) }
            turns = Dictionary(anchored, uniquingKeysWith: { first, _ in first })
        }

        func hit(
            _ candidate: Candidate, displacement: Int, history: String, movement: String, presentation: PresentationID?
        ) throws -> QueryHit {
            guard let turn = turns[candidate.anchor] else { throw ServiceError.unattributableResult }
            return QueryHit(
                project: turn.project, sessionSources: turn.sessions, sources: turn.sources, uuid: turn.uuid,
                timestamp: turn.timestamp, role: turn.role, passage: turn.passage, matchedTerms: turn.matchedTerms,
                repeats: turn.repeats, score: candidate.baseScore, band: candidate.band.rank, displacement: displacement,
                historyDescription: history, movementDescription: movement, anchor: candidate.anchor,
                presentation: presentation)
        }
    }

    // MARK: - 使用歷史

    /// 把事件投影成策略要看的統計。
    ///
    /// 不消費任何事件的策略（archival）連讀都不讀：「它真的沒看使用歷史」這件事因此在程式碼上看得見。
    private func makeProjection(for strategies: [any MemoryStrategy], now: Date) throws -> Projection {
        let readers = strategies.filter { !$0.consumedSignals.isEmpty }
        guard let reader = readers.first, let eventStore else {
            return project([], at: now, resolvedBy: AnchoredTurns.none, key: anchorKey)
        }
        let events = try eventStore.events(from: .distantPast, to: now)
        let turns = try AnchoredTurns.load(events.map(\.anchor), corpusRoot: corpusRoot)
        // 擴散只授權給宣告它的策略；其他的拿係數 0，也就是關閉（#15）。一起比較的策略在這一點上彼此一致。
        let parameters =
            reader.appliesSpreadingActivation
            ? ProjectionParameters.default : ProjectionParameters(spreadingActivationFactor: 0)
        return project(events, at: now, resolvedBy: turns, key: anchorKey, parameters: parameters)
    }

    private func recordShown(
        _ hits: [QueryHit], policy: RankingPolicyID, in store: any EventStore, now: Date, presentation: PresentationID?
    ) throws -> Int {
        for hit in hits {
            try store.append(
                Event(
                    kind: .shown, anchor: hit.anchor, timestamp: now, generation: Self.generation, policy: policy,
                    noteRef: nil, presentation: presentation))
        }
        return hits.count
    }

    /// 對一次呈現裡的某個名次記一則 deliberate 事件（#35）。
    ///
    /// 使用歷史的淨強度只由 deliberate 事件推動；沒有這個入口，`human-like` 與 `archival` 永遠逐字相同，比較也永遠是
    /// 平手。收「呈現 + 名次」而不是 anchor：呼叫端手上只有一份印著名次的輸出，名次翻成 anchor 的知識已經在紀錄裡。
    ///
    /// - Parameter rank: **1-based**，與輸出上印的編號一致。
    @discardableResult
    public func mark(
        presentation: PresentationID, rank: Int, kind: EventKind, now: Date = Date()
    ) throws -> Anchor {
        guard kind != .shown else { throw ServiceError.markRequiresDeliberateKind }
        guard let eventStore else { throw ServiceError.markRequiresEventStore }
        guard let recordStore else { throw ServiceError.markRequiresRecordStore }
        guard let record = try recordStore.allRecords().first(where: { $0.id == presentation })
        else { throw ServiceError.presentationNotFound(presentation) }

        let presented = record.attribution.map(\.anchor)
        guard rank >= 1, rank <= presented.count else {
            throw ServiceError.rankOutOfRange(rank: rank, presented: presented.count)
        }
        let anchor = presented[rank - 1]
        // policy 用**紀錄自己的歸屬**，不是呼叫端說的。null comparison 沒有歸屬，那時用保留值。
        try eventStore.append(
            Event(
                kind: kind, anchor: anchor, timestamp: now, generation: record.generation,
                policy: record.credit(for: anchor) ?? .interleaved, noteRef: nil, presentation: presentation))
        return anchor
    }
}
