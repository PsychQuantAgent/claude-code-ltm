import Foundation
import LTMCore
import LTMTestSupport
import Testing

@testable import LTMSearch

@Test("由 anchor 讀回原文：主對話與 subagent 都找得到，消失的與別的 project 的找不到")
func readsAnchoredTurnsBack() throws {
    let corpus = try SyntheticCorpus()
    try corpus.write([SyntheticCorpus.user("alpha", id: "a"), SyntheticCorpus.user("other", id: "z")], to: "P/S1.jsonl")
    try corpus.write([SyntheticCorpus.user("beta", id: "b")], to: "P/S1/subagents/agent-1.jsonl")
    // 同一個 uuid 在別的 project 是另一則 turn。
    try corpus.write([SyntheticCorpus.user("gamma", id: "a")], to: "Q/S2.jsonl")
    // 巢狀物件裡的 uuid 不是這一行的 uuid。
    try corpus.write([
        SyntheticCorpus.line([
            "type": "user", "uuid": "outer", "sessionId": "S", "timestamp": "2026-01-01T00:00:00Z",
            "message": ["content": "nested"], "extra": ["uuid": "inner"],
        ])
    ], to: "P/S3.jsonl")
    let source = ProjectFingerprint.of("P")
    func anchor(_ id: String) -> Anchor {
        Anchor(
            source: source, turn: Turn(id: id, role: "user", timestamp: Date(timeIntervalSince1970: 0), text: "x"),
            span: 0..<1, key: .forTesting)
    }
    let turns = try AnchoredTurns.load(["a", "b", "inner", "gone"].map(anchor), corpusRoot: corpus.root)
    #expect(turns.turn(id: "a", inSource: source)?.text == "alpha")
    #expect(turns.turn(id: "b", inSource: source)?.text == "beta")
    #expect(turns.turn(id: "inner", inSource: source) == nil)
    #expect(turns.turn(id: "gone", inSource: source) == nil)
    #expect(turns.turn(id: "a", inSource: ProjectFingerprint.of("Q")) == nil)
}

@Test("沒有 anchor 就不讀語料")
func readsNothingWithoutAnchors() throws {
    let missing = URL(fileURLWithPath: "/nonexistent-ltm-corpus")
    #expect(try AnchoredTurns.load([], corpusRoot: missing).turn(id: "a", inSource: "b") == nil)
}
