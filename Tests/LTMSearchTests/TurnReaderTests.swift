import Foundation
import LTMCore
import LTMTestSupport
import Testing

@testable import LTMSearch

private func read(_ line: String) -> TurnReading { TurnReader.read(Data(line.utf8)) }

private func turn(_ line: String) -> TranscriptTurn? {
    guard case .turn(let turn) = read(line) else { return nil }
    return turn
}

@Test("純字串的 prompt 整段都可以搜；指標欄位齊全")
func readsAPlainPrompt() throws {
    let when = SyntheticCorpus.day(3)
    let result = try #require(turn(SyntheticCorpus.user("為什麼用 flock？", id: "u-1", session: "S9", at: when)))
    #expect(result == TranscriptTurn(
        uuid: "u-1", sessionID: "S9", timestamp: when, role: "user", text: "為什麼用 flock？",
        isWhole: true, pieces: [TurnPiece(origin: nil, text: "為什麼用 flock？")]))
}

@Test("工具呼叫只取工具名與七個欄位，欄位各取前 200 字並標明")
func readsToolMetadata() throws {
    let long = String(repeating: "a", count: 201)
    let result = try #require(turn(SyntheticCorpus.assistant([
        SyntheticCorpus.text("先看檔案"),
        SyntheticCorpus.tool("Bash", ["command": long, "description": "列出\n檔案", "content": "機密"]),
    ])))
    #expect(result.pieces == [
        TurnPiece(origin: nil, text: "先看檔案"), TurnPiece(origin: "tool", text: "Bash", isToolName: true),
        TurnPiece(origin: "Bash command", text: String(repeating: "a", count: 200), isCut: true),
        TurnPiece(origin: "Bash description", text: "列出\n檔案"),
    ])
    #expect(!result.text.contains("機密"))
    // 定址用的文字與索引版寫法相同，既有的 anchor 才對得回來。
    #expect(result.text == "先看檔案\n⟨tool Bash command=\(String(repeating: "a", count: 200))… description=列出 檔案⟩")
}

@Test("工具欄位是封閉的七個：每一個都收，內容欄位都不收")
func toolFieldsAreClosed() throws {
    let kept = ["command", "file_path", "path", "pattern", "query", "url", "description"]
    let dropped = ["content", "new_string", "old_string", "body", "prompt"]
    let input = Dictionary(uniqueKeysWithValues: (kept + dropped).map { ($0, "值-\($0)") })
    let result = try #require(turn(SyntheticCorpus.assistant([SyntheticCorpus.tool("X", input)])))
    #expect(result.pieces.dropFirst().map(\.text) == kept.map { "值-\($0)" })
}

@Test("只有 tool_result 的紀錄不是誰說的話；夾著文字時算，但工具輸出仍然搜不到")
func toolResultsAreNotConversation() throws {
    let output: [String: Any] = ["type": "tool_result", "tool_use_id": "t", "content": "輸出 zebra", "is_error": true]
    #expect(read(SyntheticCorpus.user([output])) == .nothingToSearch)
    #expect(read(SyntheticCorpus.user([output, SyntheticCorpus.text("  \n ")])) == .nothingToSearch)
    let mixed = try #require(turn(SyntheticCorpus.user([output, SyntheticCorpus.text("看這個")])))
    #expect(mixed.pieces == [TurnPiece(origin: nil, text: "看這個")])
    #expect(mixed.text == "⟨tool_result error⟩\n看這個")
}

@Test("ltm_query 自己的呼叫不留下可以搜的文字；同一則的其他內容照常")
func ownQueriesLeaveNoText() throws {
    let call = SyntheticCorpus.tool("mcp__plugin_ltm_ltm__ltm_query", ["query": "zebra"])
    #expect(read(SyntheticCorpus.assistant([call])) == .nothingToSearch)
    let mixed = try #require(turn(SyntheticCorpus.assistant([SyntheticCorpus.text("我查一下"), call])))
    #expect(mixed.text == "我查一下")
    #expect(TurnReader.isOwnQuery(toolName: "ltm_query"))
    #expect(!TurnReader.isOwnQuery(toolName: "my_ltm_query"))
}

@Test("不是對話的紀錄、空的文字與看不懂的形狀都安靜略過", arguments: [
    #"{"type":"attachment","uuid":"a","sessionId":"S","timestamp":"2026-01-01T00:00:00Z","attachment":{"type":"hook_additional_context","content":"zebra"}}"#,
    #"{"type":"queue-operation"}"#,
    #"{"type":"user"}"#,
    #"{"type":"user","message":"字串"}"#,
    #"{"type":"user","uuid":"a","sessionId":"S","timestamp":"2026-01-01T00:00:00Z","message":{"content":""}}"#,
    #"{"type":"user","uuid":"a","sessionId":"S","timestamp":"2026-01-01T00:00:00Z","message":{"content":[{"type":"thinking","thinking":"zebra"}]}}"#,
    #"{"type":"user","uuid":"a","sessionId":"S","timestamp":"2026-01-01T00:00:00Z","message":{"content":[1,"x"]}}"#,
])
func skipsWhatIsNotConversation(line: String) {
    #expect(read(line) == .nothingToSearch)
}

@Test("是對話但沒有可用的指標：數得出來，不 trap", arguments: [
    #"{"type":"user","sessionId":"S","timestamp":"2026-01-01T00:00:00Z","message":{"content":"x"}}"#,
    #"{"type":"user","uuid":"a","timestamp":"2026-01-01T00:00:00Z","message":{"content":"x"}}"#,
    #"{"type":"user","uuid":"a","sessionId":"S","message":{"content":"x"}}"#,
    #"{"type":"user","uuid":"a","sessionId":"S","timestamp":"昨天","message":{"content":"x"}}"#,
    #"{"type":"user","uuid":"不合法 的識別碼","sessionId":"S","timestamp":"2026-01-01T00:00:00Z","message":{"content":"x"}}"#,
    #"{"type":"user","uuid":"a","sessionId":"","timestamp":"2026-01-01T00:00:00Z","message":{"content":"x"}}"#,
])
func reportsTurnsWithoutAPointer(line: String) {
    #expect(read(line) == .unusable([TurnPiece(origin: nil, text: "x")]))
}

@Test("是 JSON 但不是物件：不是一則紀錄，也不是損壞", arguments: ["[1]", "null", "3", #""flock""#])
func ignoresOtherJSON(line: String) {
    #expect(read(line) == .nothingToSearch)
}

@Test("不是 JSON", arguments: ["", "{", "flock", #"{"type":"user""#])
func reportsBrokenJSON(line: String) {
    #expect(read(line) == .invalidJSON)
}

@Test("時間的快速算法與 Foundation 一致；不合格式的日期交給它判斷")
func parsesTimestampsLikeFoundation() {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    var random = SeededGenerator(seed: 3)
    for _ in 0..<2_000 {
        let milliseconds = Int64.random(in: 0...4_102_444_799_999, using: &random)
        let raw = formatter.string(from: Date(timeIntervalSince1970: Double(milliseconds) / 1_000))
        #expect(TurnReader.parseTimestamp(raw)?.timeIntervalSince1970 == formatter.date(from: raw)?.timeIntervalSince1970)
    }
    #expect(TurnReader.parseTimestamp("2024-02-29T12:00:00Z") != nil)
    #expect(TurnReader.parseTimestamp("2026-12-25T12:00:00+08:00") == TurnReader.parseTimestamp("2026-12-25T04:00:00Z"))
    let plain = ISO8601DateFormatter()
    for raw in ["2026-13-01T00:00:00Z", "2026-02-30T00:00:00Z", "2026-1x-01T00:00:00Z", "2025-02-29T00:00:00Z"] {
        #expect(TurnReader.parseTimestamp(raw) == plain.date(from: raw), "\(raw)")
    }
    for raw in ["", "昨天", "2026-01-01"] { #expect(TurnReader.parseTimestamp(raw) == nil, "\(raw)") }
}
