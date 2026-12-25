import Foundation
import LTMCore
import LTMTestSupport
import Testing

@testable import LTMSearch

/// 什麼都解析、什麼都留著、最後一次排序的版本。慢，但看得出它是對的。
private func exhaustive(_ root: URL, _ query: SearchQuery, limit: Int) throws -> [Expected] {
    func contains(_ text: String, _ term: SearchTerm, encoded: Bool) -> Bool {
        QueryExpansion.variants(of: term.text).contains { variant in
            var needle = variant
            if encoded {
                let quoted = String(decoding: try! JSONSerialization.data(withJSONObject: [variant], options: .withoutEscapingSlashes), as: UTF8.self)
                needle = String(quoted.dropFirst(2).dropLast(2))
            }
            return text.range(of: needle, options: [.caseInsensitive, .literal]) != nil
        }
    }
    var found: [String: (turn: TranscriptTurn, project: String, terms: [Int], sources: Set<String>, sessions: Set<String>)] = [:]
    var linesPerTerm = Array(repeating: 0, count: query.terms.count)
    var matching = 0
    for file in try TranscriptFiles(corpusRoot: root).list(.allProjects).files {
        for line in try String(contentsOfFile: file.path, encoding: .utf8).split(separator: "\n") {
            let raw = query.terms.indices.filter { contains(String(line), query.terms[$0], encoded: true) }
            if !raw.isEmpty { matching += 1 }
            for index in raw { linesPerTerm[index] += 1 }
            guard case .turn(let turn) = TurnReader.read(Data(line.utf8)) else { continue }
            let terms = query.terms.indices.filter { index in turn.pieces.contains { contains($0.text, query.terms[index], encoded: false) } }
            guard !terms.isEmpty else { continue }
            // 副本在哪個 project 底下都是同一則；寫出來的是名字在前的那一個。
            let key = turn.uuid
            var entry = found[key] ?? (turn, file.project, terms, [], [])
            entry.project = min(entry.project, file.project)
            entry.sources.insert(file.key)
            entry.sessions.insert(turn.sessionID)
            found[key] = entry
        }
    }
    let order = found.values.map { entry -> (entry: Expected, text: String, time: Date) in
        let score = entry.terms.reduce(0.0) { $0 + log(Double(matching) / Double(linesPerTerm[$1])) }
        return (
            Expected(
                project: entry.project, uuid: entry.turn.uuid, band: query.terms.count - entry.terms.count, score: score,
                sources: entry.sources.sorted(), sessions: entry.sessions.sorted()),
            // 顯示的文字不代表整則內容的 turn 不合併。
            entry.turn.isWhole ? Anchor.normalize(entry.turn.text) : entry.turn.uuid, entry.turn.timestamp
        )
    }.sorted { a, b in
        if a.entry.band != b.entry.band { return a.entry.band < b.entry.band }
        if a.entry.score != b.entry.score { return a.entry.score > b.entry.score }
        if a.time != b.time { return a.time > b.time }
        return (a.entry.uuid, a.entry.project) < (b.entry.uuid, b.entry.project)
    }
    var texts: Set<String> = []
    return Array(order.filter { texts.insert($0.text).inserted }.map(\.entry).prefix(limit))
}

private struct Expected: Equatable {
    let project: String
    let uuid: String
    let band: Int
    let score: Double
    let sources: [String]
    let sessions: [String]
}

// spectra-scenario: retrieval / Selection agrees with an exhaustive ranking / Randomized corpora
@Test("有上界的挑選與全部排序的結果相同：200 份固定種子的隨機語料")
func agreesWithAnExhaustiveRanking() throws {
    var random = SeededGenerator(seed: 20_261_225)
    let words = ["flock", "Inode", "鎖", "檢索", "检索", "say \"x\"", "a/b", "plain", "noise", "其他"]
    let queries = ["flock", "flock inode", "檢索 鎖 inode", "flock 鎖 a/b \"say \"", "noise flock 鎖 檢索"]
    var compared = 0
    for round in 0..<200 {
        let corpus = try SyntheticCorpus()
        var copies: [String] = []
        for file in 0..<Int.random(in: 1...5, using: &random) {
            var lines: [String] = []
            for _ in 0..<Int.random(in: 0...12, using: &random) {
                // 三成是別的檔裡已有的同一則 turn（resume），或文字相同的另一則。
                if !copies.isEmpty, Int.random(in: 0..<10, using: &random) < 2 {
                    lines.append(copies.randomElement(using: &random)!)
                    continue
                }
                let text = (0..<Int.random(in: 1...3, using: &random)).map { _ in words.randomElement(using: &random)! }.joined(separator: " ")
                // 時間只有四種，才會有同時的。
                let when = SyntheticCorpus.day(Int.random(in: 0..<4, using: &random))
                let id = String(format: "%08llx", random.next() & 0xFFFF_FFFF)
                let line: String
                switch Int.random(in: 0..<10, using: &random) {
                case 0: line = SyntheticCorpus.user([["type": "tool_result", "tool_use_id": "t", "content": text]], id: id, at: when)
                case 1: line = SyntheticCorpus.assistant([SyntheticCorpus.tool("Bash", ["command": text, "content": "flock"])], id: id, at: when)
                default: line = SyntheticCorpus.user(text, id: id, at: when)
                }
                lines.append(line)
                copies.append(line)
            }
            try corpus.write(lines, to: "\(["P", "Q"].randomElement(using: &random)!)/S\(file).jsonl", modified: SyntheticCorpus.day(file))
        }
        let projects = (try? FileManager.default.contentsOfDirectory(atPath: corpus.root.path)) ?? []
        guard !projects.isEmpty else { continue }
        let query = try SearchQuery(parsing: queries[round % queries.count])
        for limit in [1, 3, 10] {
            let expected = try exhaustive(corpus.root, query, limit: limit)
            for workers in [1, 4] {
                var search = TranscriptSearch(corpusRoot: corpus.root)
                search.workers = workers
                let turns = try search.run(SearchRequest(query: query, scope: .allProjects, limit: limit)).turns
                let actual = turns.map {
                    Expected(project: $0.project, uuid: $0.uuid, band: $0.band, score: $0.score, sources: $0.sources, sessions: $0.sessions)
                }
                #expect(actual == expected, "第 \(round) 份語料，limit \(limit)，\(workers) 個執行緒")
                compared += expected.count
            }
        }
    }
    // 防止這條測試因為語料全是空的而什麼都沒比。
    #expect(compared > 1_000)
}

@Test("門檻只擋真的進不了榜的行：k 群命中得更多之後，少的才不必解析")
func floorRisesOnlyWhenTheListIsFull() {
    let floor = MatchFloor(limit: 2)
    floor.note(TextDigest(of: "a"), matchCount: 3)
    floor.note(TextDigest(of: "a"), matchCount: 3)
    #expect(floor.allows(matchCount: 1), "同一份文字出現兩次只佔一個名額")
    floor.note(TextDigest(of: "b"), matchCount: 2)
    #expect(!floor.allows(matchCount: 1) && floor.allows(matchCount: 2))
}

@Test("重複文字的指紋：空白怎麼寫都一樣，其他字差一個就不同；空白的定義與 Anchor.normalize 相同")
func digestIgnoresWhitespaceOnly() {
    var random = SeededGenerator(seed: 77)
    let spaces = ["\u{9}", "\n", "\r\n", " ", "\u{85}", "\u{A0}", "\u{1680}", "\u{2000}", "\u{200A}", "\u{2028}", "\u{2029}", "\u{202F}", "\u{205F}", "\u{3000}"]
    // 長得像空白、或位元組跟空白只差一點，但不是空白。
    let words = ["鎖", "a", "。", "、", "\u{200B}", "\u{2010}", "é", "\u{303F}", "\u{AA}", "🙂", "\u{2060}"]
    for _ in 0..<2_000 {
        let text = (0..<Int.random(in: 0...6, using: &random)).map { _ in
            Bool.random(using: &random) ? spaces.randomElement(using: &random)! : words.randomElement(using: &random)!
        }.joined()
        #expect(String(decoding: TextDigest.collapsingWhitespace(in: text), as: UTF8.self) == Anchor.normalize(text), "\(text.unicodeScalars.map(\.value))")
        #expect(TurnReader.isBlank(text) == Anchor.normalize(text).isEmpty)
    }
    #expect(TextDigest(of: " a\n b ") == TextDigest(of: "a b") && TextDigest(of: "a b") != TextDigest(of: "ab"))
}
