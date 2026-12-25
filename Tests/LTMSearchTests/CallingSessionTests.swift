import Foundation
import LTMTestSupport
import Testing

@testable import LTMSearch

private typealias C = SyntheticCorpus

@Test("用這次呼叫的識別碼找到正在進行的對話，subagent 的算在它的 session")
func findsTheCallerByToolUse() throws {
    let corpus = try C()
    // 一小時前寫的：等使用者按同意可以等很久。
    let now = Date().addingTimeInterval(-3_600)
    try corpus.write([C.assistant([["type": "tool_use", "id": "toolu_new", "name": "x", "input": [:]]])], to: "P/new.jsonl", modified: now)
    try corpus.write([C.user("x")], to: "P/old.jsonl", modified: now.addingTimeInterval(-60))
    try corpus.write([C.assistant([["type": "tool_use", "id": "toolu_sub", "name": "x", "input": [:]]])], to: "P/main/subagents/agent-1.jsonl", modified: now)
    func find(_ id: String) -> String? { CallingSession.find(toolUseID: id, project: "P", corpusRoot: corpus.root) }
    #expect(find("toolu_new") == "new")
    #expect(find("toolu_sub") == "main")
    #expect(find("toolu_none") == nil)
    #expect(find("") == nil)
    #expect(CallingSession.find(toolUseID: "toolu_new", project: "Q", corpusRoot: corpus.root) == nil)
}

@Test("只看檔案結尾：很長的對話也找得到最後面的呼叫，開頭的舊呼叫不算")
func looksAtTheTailOnly() throws {
    let corpus = try C()
    let filler = C.user(String(repeating: "x", count: CallingSession.tailBytes))
    let call = { (id: String) in C.assistant([["type": "tool_use", "id": id, "name": "x", "input": [:]]]) }
    try corpus.write([call("toolu_first"), filler, call("toolu_last")], to: "P/long.jsonl")
    #expect(CallingSession.find(toolUseID: "toolu_last", project: "P", corpusRoot: corpus.root) == "long")
    #expect(CallingSession.find(toolUseID: "toolu_first", project: "P", corpusRoot: corpus.root) == nil)
}

@Test("正在進行的對話之後又有很多檔被寫過，仍然認得出來")
func findsTheCallerBehindManyNewerFiles() throws {
    let corpus = try C()
    let call = C.assistant([["type": "tool_use", "id": "toolu_call", "name": "x", "input": [:]]])
    try corpus.write([call], to: "P/main.jsonl", modified: C.day(0))
    for n in 0..<150 { try corpus.write([C.user("x")], to: "P/main/subagents/agent-\(n).jsonl", modified: C.day(1)) }
    for n in 0..<30 { try corpus.write([C.user("x")], to: "P/other-\(n).jsonl", modified: C.day(1)) }
    #expect(CallingSession.find(toolUseID: "toolu_call", project: "P", corpusRoot: corpus.root) == "main")
    // 被叫停就放棄，不把剩下的檔讀完。
    var asked = 0
    #expect(CallingSession.find(toolUseID: "toolu_call", project: "P", corpusRoot: corpus.root) { asked += 1; return asked > 3 } == nil)
    #expect(asked == 4)
}
