import Foundation
import LTMTestSupport
import Testing

@testable import LTMCore
@testable import LTMMemory
@testable import LTMQuery
@testable import LTMSearch
@testable import LTMService

private typealias C = SyntheticCorpus

/// 合成語料加上記憶層的兩個檔。
struct ServiceWorkspace {
    let corpus: SyntheticCorpus
    private let memory: SyntheticCorpus

    init() throws {
        corpus = try SyntheticCorpus()
        memory = try SyntheticCorpus()
    }

    var eventsURL: URL { memory.root.appendingPathComponent("events.jsonl") }
    var recordsURL: URL { memory.root.appendingPathComponent("presentations.jsonl") }

    /// 每則文字一則 turn，後面的比較新。
    func write(_ texts: [String], project: String = "P", session: String = "S1") throws {
        try corpus.write(
            texts.enumerated().map { C.user($1, id: "\(session)-\($0)", session: session, at: C.day($0)) },
            to: "\(project)/\(session).jsonl")
    }

    func service(withEvents: Bool = false) throws -> LTMService {
        LTMService(
            corpusRoot: corpus.root, eventStore: withEvents ? try FileEventStore(url: eventsURL) : nil,
            anchorKey: .forTesting)
    }

    func request(_ query: String, limit: Int = 10) throws -> SearchRequest {
        SearchRequest(query: try SearchQuery(parsing: query), scope: .allProjects, limit: limit)
    }

    /// 給一筆寫幾次 deliberate 事件。不用 `shown`：它只計曝光，不推動強度。
    func cite(_ anchor: Anchor, times: Int = 3) throws {
        let store = try FileEventStore(url: eventsURL)
        for _ in 0..<times {
            try store.append(
                Event(
                    kind: .cited, anchor: anchor, timestamp: Date(timeIntervalSince1970: 1_700_000_000),
                    generation: GenerationID("g-test"), policy: RankingPolicyID("human-like"), noteRef: nil,
                    presentation: nil))
        }
    }
}

@Test("每次查詢讀當下的檔案：之後才寫進去的 turn 下一次就找得到")
func readsTheCurrentTranscripts() throws {
    let workspace = try ServiceWorkspace()
    try workspace.write(["the zebra decision"])
    let service = try workspace.service()
    #expect(try service.query(workspace.request("zebra")).hits.map(\.uuid) == ["S1-0"])
    try workspace.write(["the zebra decision", "a second zebra"])
    #expect(try service.query(workspace.request("zebra")).hits.map(\.uuid) == ["S1-1", "S1-0"])
}

@Test("archival 的順序就是搜尋的順序，位移全是零，每筆帶齊指標")
func archivalKeepsTheSearchOrder() throws {
    let workspace = try ServiceWorkspace()
    try workspace.write(["flock inode", "flock", "inode", "flock again", "unrelated"])
    let outcome = try workspace.service().query(workspace.request("flock inode"))
    let searched = try TranscriptSearch(corpusRoot: workspace.corpus.root).run(workspace.request("flock inode"))
    #expect(outcome.strategyID == "archival")
    #expect(outcome.hits.map(\.uuid) == searched.turns.map(\.uuid) && outcome.hits.count == 4)
    #expect(outcome.hits.allSatisfy { $0.displacement == 0 && $0.presentation == nil })
    #expect(outcome.hits.allSatisfy { !$0.project.isEmpty && $0.sessionSources == ["S1"] && $0.sources == ["P/S1.jsonl"] })
    #expect(outcome.coverage == searched.coverage && outcome.eventsRecorded == 0)
}

// spectra-scenario: retrieval / Default query order is pure retrieval order / Three bands stay in order
@Test("沒指名策略時三個 band 依序排列，位移都是零")
func bandsArriveInOrder() throws {
    let workspace = try ServiceWorkspace()
    try workspace.write(["flock inode mutex", "flock inode", "flock"])
    let hits = try workspace.service().query(workspace.request("flock inode mutex")).hits
    #expect(hits.map(\.uuid) == ["S1-0", "S1-1", "S1-2"])
    #expect(hits.map(\.band) == [0, 1, 2] && hits.allSatisfy { $0.displacement == 0 })
}

@Test("有歷史時 human-like 會重排，而且不跨 band")
func historyMovesResultsWithinABand() throws {
    let workspace = try ServiceWorkspace()
    try workspace.write(["flock inode", "flock a", "flock b", "flock c"])
    let service = try workspace.service(withEvents: true)
    let baseline = try service.query(workspace.request("flock inode"))
    let last = try #require(baseline.hits.last)
    #expect(last.uuid == "S1-1")
    try workspace.cite(last.anchor)
    let archival = try service.query(workspace.request("flock inode"))
    let humanLike = try service.query(workspace.request("flock inode"), strategy: HumanLikeStrategy())
    #expect(archival.hits.map(\.uuid) == baseline.hits.map(\.uuid), "archival 不看歷史")
    // 上移一位（human-like 的位移上限），還在自己的 band 裡。
    #expect(humanLike.hits.map(\.uuid) == ["S1-0", "S1-3", "S1-1", "S1-2"])
    #expect(humanLike.hits[2].displacement == 1 && humanLike.hits[2].historyDescription != "none")
}

// spectra-scenario: memory-events / Anchor survives a session resume / One turn observed through two session files
@Test("session 被 resume 之後，使用歷史仍然對得上同一則 turn")
func historySurvivesResume() throws {
    let workspace = try ServiceWorkspace()
    try workspace.corpus.write([C.user("flock", id: "t", session: "A"), C.user("flock b", id: "u", session: "A", at: C.day(1))], to: "P/A.jsonl")
    let service = try workspace.service(withEvents: true)
    let before = try service.query(workspace.request("flock"))
    try workspace.cite(try #require(before.hits.last).anchor)
    try workspace.corpus.write([C.user("flock", id: "t", session: "B")], to: "P/B.jsonl")
    let after = try service.query(workspace.request("flock"), strategy: HumanLikeStrategy())
    #expect(after.hits.first?.uuid == "t" && after.hits.first?.sessionSources == ["A", "B"])
    #expect(after.hits.first?.anchor == before.hits.last?.anchor)
}

// spectra-scenario: memory-events / Events and their presentation agree on the generation / The generation of a recorded query
@Test("記錄時每筆命中寫一則 shown，帶同一個呈現識別碼與檢索規則的版本；不記錄就什麼都不寫")
func recordsWhatWasShown() throws {
    let workspace = try ServiceWorkspace()
    try workspace.write(["zebra 一", "zebra 二"])
    let service = try workspace.service(withEvents: true)
    _ = try service.query(workspace.request("zebra"))
    #expect(!FileManager.default.fileExists(atPath: workspace.eventsURL.path))
    let first = try service.query(workspace.request("zebra"), recordEvents: true)
    let second = try service.query(workspace.request("zebra"), recordEvents: true)
    let events = try FileEventStore(url: workspace.eventsURL).allEvents()
    #expect(first.eventsRecorded == 2 && events.count == 4)
    #expect(events.allSatisfy { $0.kind == .shown && $0.generation == GenerationID("direct-search-1") })
    #expect(Set(events.prefix(2).map(\.presentation)) == Set(first.hits.map(\.presentation)))
    #expect(Set(first.hits.map(\.presentation)).isDisjoint(with: second.hits.map(\.presentation)))
    #expect(events.prefix(2).map(\.anchor) == first.hits.map(\.anchor))
}

@Test("conservative 不吃到擴散：同一次呈現裡別的 turn 被打開，不會推動這一則（#15）")
func spreadingIsForHumanLikeOnly() throws {
    let workspace = try ServiceWorkspace()
    try workspace.write(["zebra 一", "zebra 二", "zebra 三"])
    let service = try workspace.service(withEvents: true)
    let shown = try service.query(workspace.request("zebra"), recordEvents: true)
    try FileEventStore(url: workspace.eventsURL).append(
        .interaction(
            .opened, anchor: shown.hits[0].anchor, at: Date(), generation: GenerationID("g-test"),
            policy: RankingPolicyID("conservative"), presentation: shown.hits[0].presentation!))
    let untouched = shown.hits[1].anchor
    let conservative = try service.query(workspace.request("zebra"), strategy: ConservativeStrategy())
    #expect(conservative.hits.first { $0.anchor == untouched }?.historyDescription == "none")
    // 對照：human-like 在同樣的歷史下會擴散，而且說得出強度來自同一次呈現，不是這一則自己的互動（#92）。
    let humanLike = try service.query(workspace.request("zebra"), strategy: HumanLikeStrategy())
    let history = try #require(humanLike.hits.first { $0.anchor == untouched }?.historyDescription)
    let strength = try #require(history.components(separatedBy: "netStrength: ").last?.dropLast())
    #expect(try #require(Double(strength)) > 0)
    #expect(history == "counted(signals: [:], coPresentedReinforcement: \(strength), netStrength: \(strength))")
}

@Test("查詢與記錄都不動語料")
func neverWritesTheCorpus() throws {
    let workspace = try ServiceWorkspace()
    try workspace.write(["zebra 一", "zebra 二"])
    let before = try C.snapshot(of: workspace.corpus.root)
    let service = try workspace.service(withEvents: true)
    _ = try service.query(workspace.request("zebra"), strategy: HumanLikeStrategy(), recordEvents: true)
    _ = try service.query(workspace.request("zebra"), strategy: HumanLikeStrategy(), recordEvents: true)
    #expect(try C.snapshot(of: workspace.corpus.root) == before)
}

@Test("project 名照 Claude Code 的規則推導，而且目錄要真的存在")
func derivesTheProjectName() throws {
    let corpus = try C()
    let long = "/" + String(repeating: "a", count: 250)
    let cut = "-" + String(repeating: "a", count: 199) + "-x1y2z3"
    try corpus.write([], to: "-Users-me-my-app-v1-2---/S.jsonl")
    try corpus.write([SyntheticCorpus.line(["cwd": long])], to: "\(cut)/S.jsonl")
    func name(_ cwd: String) -> String? { LTMService.projectName(forWorkingDirectory: cwd, corpusRoot: corpus.root) }
    #expect(name("/Users/me/my_app/v1.2/專案") == "-Users-me-my-app-v1-2---")
    #expect(name(long) == cut)
    #expect(name("/Users/me") == nil)
    #expect(name("/users/ME/my_app/v1.2/專案") == "-Users-me-my-app-v1-2---", "macOS 的路徑不分大小寫，目錄名沿用第一次的寫法")
}

@Test("太長而被截斷的 project 名：看對話檔裡記的工作目錄，不憑前綴猜")
func identifiesTruncatedProjects() throws {
    let corpus = try SyntheticCorpus()
    let shared = "/" + String(repeating: "a", count: 230)
    let directory = { (hash: String) in "-" + String(repeating: "a", count: 199) + "-" + hash }
    func name(_ cwd: String) -> String? { LTMService.projectName(forWorkingDirectory: cwd, corpusRoot: corpus.root) }
    func write(_ cwd: String, _ hash: String) throws {
        try corpus.write([SyntheticCorpus.line(["type": "system", "cwd": cwd]), SyntheticCorpus.user("x")], to: "\(directory(hash))/S.jsonl")
    }
    try write(shared + "/sibling", "h1")
    #expect(name(shared + "/mine") == nil, "只有別的專案符合前綴")
    try write(shared + "/mine", "h2")
    #expect(name(shared + "/mine") == directory("h2") && name(shared + "/sibling") == directory("h1"))
}

@Test("時限也管使用歷史：讀不完就說，不當成對話不見了")
func theTimeLimitCoversTheHistory() throws {
    let workspace = try ServiceWorkspace()
    try workspace.write(["zebra 一", "zebra 二"])
    let service = try workspace.service(withEvents: true)
    _ = try service.query(workspace.request("zebra"), recordEvents: true)
    let human = try #require(StrategyRegistry.make(RankingPolicyID("human-like")))
    #expect(try !service.query(workspace.request("zebra"), strategy: human).isHistoryPartial)
    var hurried = try workspace.request("zebra")
    hurried.timeLimit = 0
    #expect(try service.query(hurried, strategy: human).isHistoryPartial)
}
