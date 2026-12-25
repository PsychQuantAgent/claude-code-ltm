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

// spectra-scenario: retrieval / Two spellings that share one form are both searched / Two ways to write Taiwan
@Test("寫法重疊的兩個詞，只含其中一個的都找得到", arguments: ["台灣 臺灣", "臺灣 台灣"])
func findsEverySpelling(query: String) throws {
    let corpus = try SyntheticCorpus()
    try corpus.write([C.user("臺灣的資料", id: "a"), C.user("台灣的資料庫", id: "b"), C.user("台湾", id: "c")], to: "P/S1.jsonl")
    #expect(Set(try run(corpus, query).turns.map(\.uuid)) == ["a", "b", "c"])
}

@Test("壞掉的行與缺指標的紀錄有幾則，不受 limit 影響", arguments: [1, 10])
func countsDamageWhateverTheLimit(limit: Int) throws {
    let corpus = try SyntheticCorpus()
    let noPointer = C.line(["type": "user", "message": ["role": "user", "content": "flock"]])
    try corpus.write(
        [C.user("zebra flock", id: "good"), #"{"type":"user","message":{"content":"zebra"#, noPointer, C.user("zebra", id: "last")], to: "P/S1.jsonl")
    let coverage = try run(corpus, "zebra flock", limit: limit).coverage
    #expect(coverage.damagedLines == 1 && coverage.unusableRecords == 1)
}

@Test("打不開的檔不算在搜過的檔裡")
func unreadableFilesAreNotSearched() throws {
    let corpus = try SyntheticCorpus()
    try corpus.write([C.user("zebra")], to: "P/S1.jsonl")
    let locked = try corpus.write([C.user("zebra")], to: "P/S2.jsonl")
    try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
    let coverage = try run(corpus, "zebra").coverage
    #expect(coverage.searched.files == 1 && coverage.unreadable == ["P/S2.jsonl"])
}

@Test("符號連結的 project 照樣搜；project 裡連到別處的資料夾沒有搜，要說出來")
func followsALinkedProject() throws {
    let corpus = try SyntheticCorpus()
    let elsewhere = try SyntheticCorpus()
    try elsewhere.write([C.user("zebra", id: "moved")], to: "away/S1.jsonl")
    try corpus.write([C.user("zebra 二", id: "here")], to: "P/S2.jsonl")
    let link = { (name: String, target: String) in
        try FileManager.default.createSymbolicLink(
            atPath: corpus.root.appendingPathComponent(name).path, withDestinationPath: elsewhere.root.appendingPathComponent(target).path)
    }
    try link("L", "away")
    try link("P/linked", "away")
    try link("broken", "nowhere")
    // `memory` 是 Claude Code 放筆記的地方，不是對話；連到別處也沒有漏掉什麼。
    try link("L2", "away2")
    try elsewhere.write([C.user("zebra 三", id: "third")], to: "away2/S3.jsonl")
    try FileManager.default.createSymbolicLink(
        atPath: elsewhere.root.appendingPathComponent("away2/memory").path, withDestinationPath: elsewhere.root.appendingPathComponent("away").path)
    let everything = try run(corpus, "zebra", scope: .allProjects)
    #expect(Set(everything.turns.map(\.uuid)) == ["moved", "here", "third"] && everything.coverage.unreadable == ["P", "broken"])
    // 連不到的 project 不是「沒有這個 project」。
    let broken = try run(corpus, "zebra", scope: .project("broken"))
    #expect(broken.turns.isEmpty && broken.coverage.unreadable == ["broken"])
    #expect(try run(corpus, "zebra", scope: .project("L")).turns.map(\.uuid) == ["moved"])
    let here = try run(corpus, "zebra")
    #expect(here.turns.map(\.uuid) == ["here"] && here.coverage.unreadable == ["P"] && here.coverage.otherProjects == 3)
}

// spectra-scenario: retrieval / A file disappears during the search / The newest of two files
@Test("檔案在掃描之後、讀回之前不見了：說出來，名額讓給下一筆")
func reportsAFileThatVanished() throws {
    let corpus = try SyntheticCorpus()
    let gone = try corpus.write([C.user("zebra 新", id: "gone", at: C.day(9)), C.user("zebra 次新", id: "gone-2", at: C.day(8))], to: "P/S9.jsonl", modified: C.day(9))
    try corpus.write([C.user("zebra 舊", id: "kept", at: C.day(1)), C.user("zebra 更舊", id: "older", at: C.day(0))], to: "P/S1.jsonl", modified: C.day(1))
    let reads = SteppingClock()
    // 第一次讀的是 S9，第二次讀 S1；讀 S1 之前把 S9 刪掉。
    let outcome = try run(corpus, "zebra", limit: 1) {
        $0.isCancelled = {
            if reads.now().timeIntervalSince1970 == 1 { try? FileManager.default.removeItem(at: gone) }
            return false
        }
    }
    #expect(outcome.turns.map(\.uuid) == ["kept"])
    #expect(outcome.coverage.unreadable == ["P/S9.jsonl"])
    // 讀不到的檔不能同時算在搜過的裡；還有一筆沒列出來也要說。
    #expect(outcome.coverage.searched.files == 1 && outcome.coverage.hasMore)
}

@Test("被切成一半的表情符號不會讓整行讀不了")
func readsALineWithALoneSurrogate() throws {
    let corpus = try SyntheticCorpus()
    let line = C.user([["type": "text", "text": "quokka 甲"], ["type": "tool_result", "content": "CUT"]], id: "q")
    try corpus.write(
        [line.replacingOccurrences(of: "CUT", with: #"end \ud83d"#), C.user("x", id: "r").replacingOccurrences(of: "\"x\"", with: #""quokka \udc00 \\ud83d \ud83d\ude00""#)], to: "P/S1.jsonl")
    let outcome = try run(corpus, "quokka")
    #expect(Set(outcome.turns.map(\.uuid)) == ["q", "r"] && outcome.coverage.damagedLines == 0)
    #expect(outcome.turns.first { $0.uuid == "r" }?.passage.text == "quokka \u{FFFD} \\ud83d 😀")
}

@Test("前 200 字相同的兩個指令不是相同的文字；完全相同的指令才是")
func doesNotMergeToolCallsThatDiffer() throws {
    let corpus = try SyntheticCorpus()
    let long = "zebra " + String(repeating: "x", count: 200)
    let edit = { (new: String) in C.assistant([C.tool("Edit", ["file_path": "/zebra.py", "new_string": new])], id: "edit-\(new)") }
    try corpus.write([
        C.assistant([C.tool("Bash", ["command": long + "rm A"])], id: "a"), C.assistant([C.tool("Bash", ["command": long + "keep B"])], id: "b"),
        edit("1"), edit("2"),
        C.assistant([C.tool("Bash", ["command": "ls zebra"])], id: "same-1"), C.assistant([C.tool("Bash", ["command": "ls zebra"])], id: "same-2"),
    ], to: "P/S1.jsonl")
    let turns = try run(corpus, "zebra").turns
    #expect(turns.count == 5 && turns.map(\.repeats).reduce(0, +) == 1)
}

@Test("沒有這個 session 就不能說它被排除了")
func namesOnlySessionsItLeftOut() throws {
    let corpus = try SyntheticCorpus()
    try corpus.write([C.user("zebra")], to: "P/S1.jsonl")
    #expect(try run(corpus, "zebra") { $0.excludedSessions = ["S1-typo"] }.coverage.excludedSessions.isEmpty)
}

@Test("project 裡的連結指不到東西，或叫 .jsonl 卻指到資料夾：都要說出來", arguments: ["S9", "S9.jsonl"])
func reportsLinksThatLeadNowhere(name: String) throws {
    let corpus = try SyntheticCorpus()
    try corpus.write([C.user("zebra")], to: "P/S1.jsonl")
    let target = name.hasSuffix(".jsonl") ? corpus.root.path : "/nonexistent-ltm-target"
    try FileManager.default.createSymbolicLink(atPath: corpus.root.appendingPathComponent("P/\(name)").path, withDestinationPath: target)
    #expect(try run(corpus, "zebra").coverage.unreadable == ["P"])
}

@Test("缺指標的紀錄只在對話文字含有那個詞時才算：欄位名與寫進檔案的內容不算")
func countsOnlyUnusableRecordsThatMatch() throws {
    let corpus = try SyntheticCorpus()
    func record(_ block: [String: Any]) -> String { C.line(["type": "assistant", "message": ["role": "assistant", "content": [block]]]) }
    try corpus.write([record(C.text("nothing here")), record(C.tool("Write", ["content": "zebra"])), record(C.text("quokka"))], to: "P/S1.jsonl")
    for (query, count) in [("text", 0), ("zebra", 0), ("quokka", 1)] {
        #expect(try run(corpus, query).coverage.unusableRecords == count, "\(query)")
    }
}

@Test("指令在第 200 字附近換行：只差最後一個字的兩個指令不是相同的文字")
func doesNotMergeCommandsThatDifferAfterALineBreak() throws {
    let corpus = try SyntheticCorpus()
    let lines = ["A", "B"].map { C.assistant([C.tool("Bash", ["command": "zebra " + String(repeating: "x", count: 192) + "\r\n" + $0])], id: $0) }
    try corpus.write(lines, to: "P/S1.jsonl")
    let turns = try run(corpus, "zebra").turns
    #expect(Set(turns.map(\.uuid)) == ["A", "B"] && turns.allSatisfy { $0.repeats == 0 })
}

@Test("同一則 turn 在兩個 project 底下：是一筆，兩個檔都列出來，不說成另有一則", arguments: [true, false])
func aTurnHeldByTwoProjectsIsOneResult(isCommand: Bool) throws {
    let corpus = try SyntheticCorpus()
    func line(_ session: String) -> String {
        isCommand
            ? C.assistant([C.tool("Edit", ["file_path": "/zebra", "new_string": "x"])], id: "same", session: session)
            : C.user("zebra", id: "same", session: session)
    }
    try corpus.write([line("A")], to: "P/A.jsonl")
    try corpus.write([line("B")], to: "Q/B.jsonl")
    let turns = try run(corpus, "zebra", scope: .allProjects).turns
    #expect(turns.count == 1 && turns.first?.repeats == 0)
    #expect(turns.first?.sources == ["P/A.jsonl", "Q/B.jsonl"] && turns.first?.sessions == ["A", "B"])
}

@Test("連到同一份語料裡的 project 或檔：同一個檔只搜一次")
func searchesALinkedFileOnce() throws {
    let corpus = try SyntheticCorpus()
    let original = try corpus.write([C.user("zebra", id: "a")], to: "new/S1.jsonl")
    let link = { (name: String, target: String) in
        try FileManager.default.createSymbolicLink(
            atPath: corpus.root.appendingPathComponent(name).path, withDestinationPath: target)
    }
    try link("old", original.deletingLastPathComponent().path)
    try link("new/S2.jsonl", original.path)
    let outcome = try run(corpus, "zebra", scope: .allProjects)
    #expect(outcome.coverage.searched.files == 1 && outcome.turns.count == 1 && outcome.turns.first?.repeats == 0)
}

@Test("同一則 turn 的副本連時間都相同、只有空白不同：哪一次查都是同一個答案")
func theAnswerDoesNotDependOnTiming() throws {
    let corpus = try SyntheticCorpus()
    let texts = ["zebra 一", "zebra  一", "zebra\n一", "zebra 二", "zebra  二"]
    for (n, text) in texts.enumerated() { try corpus.write([C.user(text, id: "same")], to: "P/S\(n).jsonl", modified: C.day(0)) }
    let answers = try (0..<60).map { _ in try run(corpus, "zebra", workers: 8).turns.map { "\($0.passage.text)｜\($0.sources)" } }
    #expect(Set(answers).count == 1, "\(Set(answers))")
    #expect(answers.first?.count == 2)
}

@Test("同一個檔有一條路徑在 subagents 底下：搜過就不再說沒搜")
func aSearchedFileIsNotAlsoLeftOut() throws {
    let corpus = try SyntheticCorpus()
    let agent = try corpus.write([C.user("zebra")], to: "P/S1/subagents/agent-1.jsonl")
    try FileManager.default.createSymbolicLink(atPath: corpus.root.appendingPathComponent("P/linked.jsonl").path, withDestinationPath: agent.path)
    let coverage = try run(corpus, "zebra").coverage
    #expect(coverage.searched.files == 1 && coverage.subagentsLeftOut.files == 0)
}

@Test("別的檔裡被排除的 session 的紀錄沒有算進來，要說出來")
func namesASessionLeftOutOfAnotherFile() throws {
    let corpus = try SyntheticCorpus()
    try corpus.write([C.user("zebra", id: "a", session: "S"), C.user("zebra 二", id: "b", session: "T")], to: "P/T.jsonl")
    let outcome = try run(corpus, "zebra") { $0.excludedSessions = ["S"] }
    #expect(outcome.turns.map(\.uuid) == ["b"] && outcome.coverage.excludedSessions == ["S"])
}
