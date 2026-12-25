import Foundation
import LTMCore
import LTMTestSupport
import Testing

@testable import LTMSearch

private typealias C = SyntheticCorpus

private func run(
    _ corpus: SyntheticCorpus, _ query: String, scope: SearchScope = .project("P"), limit: Int = 10,
    workers: Int = 1, configure: (inout SearchRequest) -> Void = { _ in }
) throws -> SearchOutcome {
    var search = TranscriptSearch(corpusRoot: corpus.root)
    search.workers = workers
    var request = SearchRequest(query: try SearchQuery(parsing: query), scope: scope, limit: limit)
    configure(&request)
    return try search.run(request)
}

// spectra-scenario: retrieval / Text outside the conversation does not match / Which records match the term zebra
@Test("哪些紀錄算命中 zebra")
func matchesConversationOnly() throws {
    let corpus = try SyntheticCorpus()
    try corpus.write([
        C.user("about zebra", id: "prompt"),
        C.assistant([C.text("the Zebra rule")], id: "text"),
        C.assistant([C.tool("Bash", ["command": "grep zebra"])], id: "bash"),
        C.assistant([C.tool("Write", ["file_path": "/a", "content": "zebra"])], id: "write"),
        C.user([["type": "tool_result", "tool_use_id": "t", "content": "zebra"]], id: "result"),
        C.line([
            "type": "attachment", "uuid": "hook", "sessionId": "S1", "timestamp": C.stamp(C.day(0)),
            "attachment": ["type": "hook_additional_context", "content": "zebra"],
        ]),
        C.assistant([C.tool("mcp__ltm__ltm_query", ["query": "zebra"])], id: "own"),
    ], to: "P/S1.jsonl")
    let outcome = try run(corpus, "zebra")
    #expect(Set(outcome.turns.map(\.uuid)) == ["prompt", "text", "bash"])
    #expect(outcome.turns.first { $0.uuid == "bash" }?.passage.origin == "Bash command")
}

@Test("ltm 自己加的標籤搜不到：tool、command、ok 都不是對話裡的字")
func labelsDoNotMatch() throws {
    let corpus = try SyntheticCorpus()
    try corpus.write([
        C.assistant([C.tool("Bash", ["command": "ls"])], id: "call"),
        C.user([["type": "tool_result", "tool_use_id": "t", "content": "x"], C.text("好")], id: "mixed"),
    ], to: "P/S1.jsonl")
    for word in ["tool", "command", "tool_result", "ok"] {
        #expect(try run(corpus, word).turns.isEmpty, "\(word)")
    }
    #expect(try run(corpus, "bash").turns.map(\.uuid) == ["call"])
}

// spectra-scenario: retrieval / A half-written last line is ignored / An unterminated record
@Test("寫到一半的最後一行不算結果，也不報成損壞")
func ignoresAHalfWrittenLine() throws {
    let corpus = try SyntheticCorpus()
    try corpus.write(
        [C.user("one zebra", id: "whole"), #"{"type":"user","message":{"content":"zebra"#], to: "P/S1.jsonl",
        terminated: false)
    let outcome = try run(corpus, "zebra")
    #expect(outcome.turns.map(\.uuid) == ["whole"])
    #expect(outcome.coverage.damagedLines == 0)
}

@Test("最後一行完整、只差換行時照樣算；中間壞掉的行要數出來")
func readsACompleteLastLineAndCountsDamage() throws {
    let corpus = try SyntheticCorpus()
    try corpus.write(
        [#"{"type":"user" zebra"#, #"{"type":"user","message":{"content":"zebra 沒有指標"}}"#, C.user("last zebra", id: "last")],
        to: "P/S1.jsonl", terminated: false)
    let outcome = try run(corpus, "zebra")
    #expect(outcome.turns.map(\.uuid) == ["last"])
    #expect(outcome.coverage.damagedLines == 1 && outcome.coverage.unusableRecords == 1)
}

// spectra-scenario: retrieval / More terms outrank rarer terms, and rarer terms outrank newer turns / Order for the query flock inode
@Test("先看命中幾個詞，再看詞有多少見，最後看時間")
func ordersByTermsThenRarityThenTime() throws {
    let corpus = try SyntheticCorpus()
    try corpus.write([
        C.user("flock inode", id: "A", at: C.day(1)), C.user("the inode", id: "B", at: C.day(2)),
        C.user("flock c", id: "C", at: C.day(9)), C.user("flock d", id: "D", at: C.day(8)),
        C.user("flock e", id: "E", at: C.day(7)),
    ], to: "P/S1.jsonl")
    let turns = try run(corpus, "flock inode").turns
    #expect(turns.map(\.uuid) == ["A", "B", "C", "D", "E"])
    #expect(turns.map(\.band) == [0, 1, 1, 1, 1])
    #expect(turns.map(\.matchedTerms) == [["flock", "inode"], ["inode"], ["flock"], ["flock"], ["flock"]])
    #expect(turns[1].score > turns[2].score && turns[2].score == turns[4].score)
}

// spectra-scenario: retrieval / Presentation and truncation use one order / A limit of one keeps the best band
@Test("只取一筆時，留下的是命中兩個詞的舊 turn")
func truncatesInPresentationOrder() throws {
    let corpus = try SyntheticCorpus()
    try corpus.write([C.user("flock inode", id: "old", at: C.day(1)), C.user("flock", id: "new", at: C.day(9))], to: "P/S1.jsonl")
    #expect(try run(corpus, "flock inode", limit: 1).turns.map(\.uuid) == ["old"])
}

// spectra-scenario: retrieval / A template does not fill the result list / Thirty copies and one decision
@Test("三十份相同的文字只佔一個名額")
func collapsesRepeatedText() throws {
    let corpus = try SyntheticCorpus()
    for n in 0..<30 {
        try corpus.write([C.user("Base directory zebra", id: "copy-\(n)", session: "T\(n)", at: C.day(10 + n))], to: "P/T\(n).jsonl")
    }
    try corpus.write([C.user("we chose zebra", id: "decision", at: C.day(1))], to: "P/S1.jsonl")
    let turns = try run(corpus, "zebra", limit: 2, workers: 4).turns
    #expect(turns.map(\.uuid) == ["copy-29", "decision"])
    #expect(turns[0].repeats >= 29 && turns[1].repeats == 0)
    // 內容相同的別則 turn 不是這一則的副本，不能算進它的 session。
    #expect(turns[0].sessions == ["T29"])
}

// spectra-scenario: retrieval / A hit for a resume-duplicated turn reports every holding source / One turn, two sessions
@Test("resume 複製的 turn 是一筆，列出兩個 session")
func reportsEveryHolder() throws {
    let corpus = try SyntheticCorpus()
    try corpus.write([C.user("zebra", id: "t-1", session: "s-A")], to: "P/s-A.jsonl")
    try corpus.write([C.user("zebra", id: "t-1", session: "s-B")], to: "P/s-B.jsonl")
    let turns = try run(corpus, "zebra", workers: 2).turns
    #expect(turns.count == 1)
    #expect(turns.first?.sessions == ["s-A", "s-B"] && turns.first?.repeats == 0)
    #expect(turns.first?.sources == ["P/s-A.jsonl", "P/s-B.jsonl"])
}

// spectra-scenario: retrieval / Pointer fields are present on all hits / A subagent turn points at its own file
@Test("subagent 的 turn 指到它自己的檔")
func pointsAtTheSubagentFile() throws {
    let corpus = try SyntheticCorpus()
    try corpus.write([C.user("zebra", id: "t", session: "S1")], to: "P/S1/subagents/agent-1.jsonl")
    let turn = try #require(try run(corpus, "zebra") { $0.includeSubagents = true }.turns.first)
    #expect(turn.sessions == ["S1"] && turn.sources == ["P/S1/subagents/agent-1.jsonl"])
}

// spectra-scenario: retrieval / Subagent transcripts are a separate choice / The same query with and without subagents
@Test("subagent 的對話要明說才搜")
func searchesSubagentsOnlyWhenAsked() throws {
    let corpus = try SyntheticCorpus()
    try corpus.write([C.user("nothing here")], to: "P/S1.jsonl")
    try corpus.write([C.user("zebra", id: "sub")], to: "P/S1/subagents/agent-1.jsonl")
    let narrow = try run(corpus, "zebra")
    #expect(narrow.turns.isEmpty && narrow.coverage.subagentsLeftOut.files == 1 && narrow.coverage.subagentsLeftOut.bytes > 0)
    let wide = try run(corpus, "zebra") { $0.includeSubagents = true }
    #expect(wide.turns.map(\.uuid) == ["sub"] && wide.coverage.subagentsLeftOut == FileTally())
}

// spectra-scenario: retrieval / Left-out parts are named / One project out of three
@Test("說出搜了幾個檔、哪些沒搜")
func reportsWhatWasLeftOut() throws {
    let corpus = try SyntheticCorpus()
    for n in 1...2 { try corpus.write([C.user("zebra \(n)")], to: "P/S\(n).jsonl") }
    for n in 1...3 { try corpus.write([C.user("zebra")], to: "P/S1/subagents/agent-\(n).jsonl") }
    try corpus.write([C.user("zebra")], to: "Q/S1.jsonl")
    try corpus.write([C.user("zebra")], to: "R/S1.jsonl")
    let coverage = try run(corpus, "zebra").coverage
    #expect(coverage.searched.files == 2 && coverage.searched.bytes > 0)
    #expect(coverage.subagentsLeftOut.files == 3 && coverage.otherProjects == 2)
    #expect(coverage.unreadable.isEmpty && coverage.cut == nil)
    let all = try run(corpus, "zebra", scope: .allProjects)
    #expect(all.coverage.searched.files == 4 && all.coverage.otherProjects == 0)
}

// spectra-scenario: retrieval / An unreadable directory is reported / A directory without permission
@Test("列不出來的目錄要說出來，不能當成空的")
func reportsAnUnreadableDirectory() throws {
    let corpus = try SyntheticCorpus()
    try corpus.write([C.user("zebra", id: "ok")], to: "P/S1.jsonl")
    try corpus.write([C.user("zebra")], to: "P/closed/S2.jsonl")
    let closed = corpus.root.appendingPathComponent("P/closed").path
    try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: closed)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: closed) }
    let outcome = try run(corpus, "zebra")
    #expect(outcome.turns.map(\.uuid) == ["ok"])
    #expect(outcome.coverage.unreadable == ["P"])
}

@Test("打不開的檔案要說出來")
func reportsAnUnreadableFile() throws {
    let corpus = try SyntheticCorpus()
    try corpus.write([C.user("zebra", id: "ok")], to: "P/S1.jsonl")
    let locked = try corpus.write([C.user("zebra")], to: "P/S2.jsonl")
    try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
    let outcome = try run(corpus, "zebra")
    #expect(outcome.turns.map(\.uuid) == ["ok"] && outcome.coverage.unreadable == ["P/S2.jsonl"])
}

/// 每問一次就前進一格的時鐘；第一次是起點。
private final class SteppingClock: @unchecked Sendable {
    private let lock = NSLock()
    private var calls = 0
    func now() -> Date {
        lock.lock()
        defer { lock.unlock(); calls += 1 }
        return Date(timeIntervalSince1970: Double(calls))
    }
}

// spectra-scenario: retrieval / An expired deadline yields a partial answer / Time for the newest file only
@Test("時間只夠搜最新的檔：回傳找到的，說出還剩幾個檔與搜到哪裡")
func stopsAtTheDeadline() throws {
    let corpus = try SyntheticCorpus()
    for n in 1...3 { try corpus.write([C.user("zebra \(n)", id: "day-\(n)", at: C.day(n))], to: "P/S\(n).jsonl", modified: C.day(n)) }
    var search = TranscriptSearch(corpusRoot: corpus.root)
    search.workers = 1
    let clock = SteppingClock()
    search.now = { clock.now() }
    var request = SearchRequest(query: try SearchQuery(parsing: "zebra"), scope: .project("P"), limit: 10)
    // 起點是 0；讀第一個檔之前是 1，讀第二個檔之前是 2。
    request.timeLimit = 2
    let outcome = try search.run(request)
    #expect(outcome.turns.map(\.uuid) == ["day-3"])
    #expect(outcome.coverage.searched.files == 1)
    #expect(outcome.coverage.cut?.remaining.files == 2)
    #expect(outcome.coverage.cut?.searchedBackTo == C.day(2))
}

@Test("取消會拋出，不會回一份看起來完整的結果")
func cancellationThrows() throws {
    let corpus = try SyntheticCorpus()
    try corpus.write([C.user("zebra")], to: "P/S1.jsonl")
    #expect(throws: TranscriptSearch.Cancelled.self) { try run(corpus, "zebra") { $0.isCancelled = { true } } }
}

@Test("排除的 session 不佔名額")
func excludedSessionsLeaveTheirSlots() throws {
    let corpus = try SyntheticCorpus()
    try corpus.write([C.user("zebra 1", id: "x1", session: "S", at: C.day(9)), C.user("zebra 2", id: "x2", session: "S", at: C.day(8))], to: "P/S.jsonl")
    try corpus.write([C.user("zebra", id: "x3", session: "S", at: C.day(9))], to: "P/S/subagents/agent-1.jsonl")
    for n in 1...3 { try corpus.write([C.user("zebra t\(n)", id: "t\(n)", session: "T\(n)", at: C.day(n))], to: "P/T\(n).jsonl") }
    let outcome = try run(corpus, "zebra", limit: 2) { $0.excludedSessions = ["S"]; $0.includeSubagents = true }
    #expect(outcome.turns.map(\.uuid) == ["t3", "t2"])
    #expect(outcome.coverage.excludedSessions == ["S"] && outcome.coverage.searched.files == 3)
}

@Test("別的檔裡帶著被排除的 session 的紀錄也不算")
func excludesRecordsOfTheSessionElsewhere() throws {
    let corpus = try SyntheticCorpus()
    try corpus.write([C.user("zebra", id: "a", session: "S"), C.user("zebra b", id: "b", session: "T")], to: "P/T.jsonl")
    #expect(try run(corpus, "zebra") { $0.excludedSessions = ["S"] }.turns.map(\.uuid) == ["b"])
}

@Test("project 的名字必須是列得出來的目錄；語料根讀不到要拋錯", arguments: ["../P", "P/..", "", ".", "沒有這個"])
func refusesNamesThatAreNotProjects(name: String) throws {
    let corpus = try SyntheticCorpus()
    try corpus.write([C.user("zebra")], to: "P/S1.jsonl")
    #expect(throws: CorpusError.projectNotFound(name)) { try run(corpus, "zebra", scope: .project(name)) }
    #expect(throws: CorpusError.rootUnreadable(path: corpus.root.path + "/missing")) {
        try TranscriptSearch(corpusRoot: corpus.root.appendingPathComponent("missing"))
            .run(SearchRequest(query: SearchQuery(parsing: "zebra"), scope: .allProjects, limit: 1))
    }
}

@Test("空的檔、沒有命中的檔與不是一般檔案的 .jsonl 都不影響結果")
func toleratesOddFiles() throws {
    let corpus = try SyntheticCorpus()
    try corpus.write([C.user("zebra", id: "ok")], to: "P/S1.jsonl")
    try Data().write(to: corpus.root.appendingPathComponent("P/empty.jsonl"))
    try corpus.write(["", "", "\u{FEFF}"], to: "P/blank.jsonl")
    #expect(mkfifo(corpus.root.appendingPathComponent("P/pipe.jsonl").path, 0o600) == 0)
    #expect(try run(corpus, "zebra").turns.map(\.uuid) == ["ok"])
}

@Test("檔案怎麼切段、區塊多大、幾個執行緒，都不影響結果")
func segmentationDoesNotChangeTheAnswer() throws {
    let corpus = try SyntheticCorpus()
    var random = SeededGenerator(seed: 11)
    let lines = (0..<200).map { n in
        C.user((Bool.random(using: &random) ? "zebra " : "") + String(repeating: "字", count: Int.random(in: 0...120, using: &random)) + "\(n)", id: "t\(n)", at: C.day(n))
    }
    try corpus.write(lines, to: "P/S1.jsonl")
    let expected = try run(corpus, "zebra", limit: 1_000)
    #expect(expected.turns.count > 50)
    for (segment, block, workers) in [(1, 16, 1), (100, 64, 3), (997, 1_000, 4), (5_000, 100, 2), (1 << 20, 16, 1)] {
        var search = TranscriptSearch(corpusRoot: corpus.root)
        search.segmentLength = segment
        search.blockSize = block
        search.workers = workers
        #expect(try search.run(SearchRequest(query: SearchQuery(parsing: "zebra"), scope: .project("P"), limit: 1_000)) == expected)
    }
}

@Test("已知限制：把中文寫成 \\uXXXX 的行找不到，而量測工具數得出有幾行")
func escapedHanIsAKnownLimit() throws {
    let corpus = try SyntheticCorpus()
    let escaped = #"{"type":"user","uuid":"e","sessionId":"S1","timestamp":"2026-01-01T00:00:00Z","message":{"content":"\u6aa2\u7d22"}}"#
    let literal = #"{"type":"user","uuid":"l","sessionId":"S1","timestamp":"2026-01-01T00:00:00Z","message":{"content":"字面 \\u6aa2"}}"#
    try corpus.write([escaped, literal, C.user("檢索", id: "plain")], to: "P/S1.jsonl")
    #expect(try run(corpus, "檢索").turns.map(\.uuid) == ["plain"])
    #expect(try TranscriptSearch(corpusRoot: corpus.root).countEscapedHanLines().lines == 1)
}
