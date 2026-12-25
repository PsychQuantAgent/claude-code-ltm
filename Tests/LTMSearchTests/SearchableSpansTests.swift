import Foundation
import LTMTestSupport
import Testing

@testable import LTMSearch

/// 這一行裡搜得到的那幾段原始位元組；`nil` 是看不懂，要交給 `TurnReader`。
private func spans(_ line: String) -> [String]? {
    let bytes = Array(line.utf8)
    return bytes.withUnsafeBufferPointer { buffer in
        SearchableSpans.find(in: buffer.baseAddress!, length: buffer.count)?.spans.map {
            String(decoding: buffer[$0], as: UTF8.self)
        }
    }
}

@Test("只有對話文字與工具呼叫算搜得到；欄位名、工具輸出、檔案內容不算", arguments: [
    (#"{"type":"user","message":{"role":"user","content":"hi"}}"#, [#""hi""#]),
    (#"{"message":{"content":[{"type":"text","text":"a"},{"type":"tool_result","content":"b"}]},"toolUseResult":"c"}"#,
     [#"{"type":"text","text":"a"}"#]),
    (#"{"message":{"content":[{"id":"t","name":"Bash","input":{"command":"x"},"type":"tool_use"}]}}"#,
     [#"{"id":"t","name":"Bash","input":{"command":"x"},"type":"tool_use"}"#]),
    (#"{"type":"progress","data":{"message":{"content":"nested"}}}"#, []),
    (#"{"message":{"content":[]}}"#, []),
    (#"{"message":"content"}"#, []),
    (#"{"message":{"content":[{"type":"thinking","thinking":"z"}, "loose", 3, null]}}"#, []),
    // 字串裡的括號、跳脫的引號、以反斜線結尾的字串，都不能讓它數錯。
    (#"{"cwd":"C:\\","x":"}]\"{","message":{"content":"a\\\"b}"}}"#, [#""a\\\"b}""#]),
    ("{ \"message\" : {\t\"content\" : \"spaced\" } } \r", [#""spaced""#]),
    (#"{"message":{"content":"one"},"message":{"content":"two"}}"#, [#""one""#, #""two""#]),
])
func findsSearchableSpans(line: String, expected: [String]) {
    #expect(spans(line) == expected)
}

@Test("看不懂的寫法回 nil，不猜", arguments: [
    #"{"message":{"content":"cut"#, #"{"message":{"content":"x"}"#, #"{"message":{"content":"x"}} extra"#,
    #"{"\u006dessage":{"content":"x"}}"#, #"{"message" {"content":"x"}}"#, #"["message"]"#, "", "null", #"{"a":}"#, #"{"a":1,}"#,
])
func refusesToGuess(line: String) {
    #expect(spans(line) == nil)
}

@Test("隨機的 JSON：解碼後找得到的詞，一定落在找到的段落裡")
func neverHidesAMatch() throws {
    var random = SeededGenerator(seed: 91)
    let words = ["flock", "中文", "tool_result", "content", "}{", "\"", "\\", "\n", "text", "message", " "]
    func text() -> String { (0..<Int.random(in: 0...4, using: &random)).map { _ in words.randomElement(using: &random)! }.joined() }
    // 欄位名不用要跳脫的字：那種行本來就交給解析，見上一條測試。
    func key() -> String { ["type", "content", "message", "中文", "}{", "a b", ""].randomElement(using: &random)! }
    func value(_ depth: Int) -> Any {
        switch Int.random(in: 0..<(depth > 0 ? 7 : 4), using: &random) {
        case 0: return Int.random(in: -5...5, using: &random)
        case 1: return NSNull()
        case 2, 3: return text()
        case 4: return (0..<Int.random(in: 0...3, using: &random)).map { _ in value(depth - 1) }
        default: return object(depth - 1)
        }
    }
    func object(_ depth: Int) -> [String: Any] {
        Dictionary((0..<Int.random(in: 0...3, using: &random)).map { _ in (key(), value(depth)) }, uniquingKeysWith: { a, _ in a })
    }
    func block() -> [String: Any] {
        var block = object(2)
        block["type"] = ["text", "tool_use", "tool_result", "thinking"].randomElement(using: &random)!
        block["text"] = text()
        block["name"] = text()
        block["input"] = ["command": text(), "content": value(1)]
        return block
    }
    var checked = 0
    for _ in 0..<3_000 {
        var line = object(2)
        line["type"] = "user"
        let content: Any = Bool.random(using: &random) ? text() : (0..<Int.random(in: 0...4, using: &random)).map { _ in block() }
        line["message"] = ["role": "user", "content": content, "extra": value(1)]
        let options: JSONSerialization.WritingOptions = Bool.random(using: &random) ? [.withoutEscapingSlashes] : [.withoutEscapingSlashes, .prettyPrinted]
        let raw = String(decoding: try JSONSerialization.data(withJSONObject: line, options: options), as: UTF8.self)
        let found = try #require(spans(raw), "合法的 JSON 不該看不懂：\(raw)")
        for piece in TurnReader.pieces(of: content) where !piece.text.isEmpty {
            let encoded = String(decoding: Data(SearchTerm.jsonBytes(of: piece.text).map(\.byte)), as: UTF8.self)
            #expect(found.contains { $0.contains(encoded) }, "\(raw)")
            checked += 1
        }
    }
    #expect(checked > 1_000)
}

@Test("詞只在工具輸出或欄位名裡的行不必解析")
func skipsLinesWithoutParsingThem() throws {
    let corpus = try SyntheticCorpus()
    var lines = (0..<50).map { i in
        SyntheticCorpus.user([["type": "tool_result", "tool_use_id": "t", "content": "flock"]], id: "r\(i)", at: SyntheticCorpus.day(0))
    }
    lines.append(SyntheticCorpus.user("flock uuid", id: "hit", at: SyntheticCorpus.day(1)))
    try corpus.write(lines, to: "P/S.jsonl")
    // `uuid` 是每一行都有的欄位名。
    let outcome = try TranscriptSearch(corpusRoot: corpus.root).run(
        SearchRequest(query: try SearchQuery(parsing: "flock uuid"), scope: .project("P"), limit: 5))
    #expect(outcome.turns.map(\.uuid) == ["hit"])
    #expect(outcome.parsedLines == 1)
}

@Test("括號種類對不起來：看不懂，交給完整解析", arguments: [
    #"{"type":"user","uuid":"a","sessionId":"S","timestamp":"t","x":[1},"message":{"content":"zebra"}}"#,
    #"{"type":"user","uuid":"a","sessionId":"S","timestamp":"t","x":{"y":[1}],"message":{"content":"zebra"}}"#,
])
func rejectsMismatchedBrackets(line: String) {
    let bytes = Array(line.utf8)
    #expect(bytes.withUnsafeBufferPointer { SearchableSpans.find(in: $0.baseAddress!, length: $0.count) } == nil)
}
