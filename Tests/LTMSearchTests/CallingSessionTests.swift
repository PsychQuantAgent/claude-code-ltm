import Foundation
import LTMTestSupport
import Testing

@testable import LTMSearch

private typealias C = SyntheticCorpus

@Test("用這次呼叫的識別碼找到正在進行的對話，subagent 的算在它的 session")
func findsTheCallerByToolUse() throws {
    let corpus = try C()
    let now = Date()
    try corpus.write([C.assistant([["type": "tool_use", "id": "toolu_new", "name": "x", "input": [:]]])], to: "P/new.jsonl", modified: now)
    try corpus.write([C.user("x")], to: "P/old.jsonl", modified: now.addingTimeInterval(-60))
    try corpus.write([C.assistant([["type": "tool_use", "id": "toolu_sub", "name": "x", "input": [:]]])], to: "P/main/subagents/agent-1.jsonl", modified: now)
    func find(_ id: String, at time: Date = now) -> String? {
        CallingSession.find(toolUseID: id, project: "P", corpusRoot: corpus.root, now: time)
    }
    #expect(find("toolu_new") == "new")
    #expect(find("toolu_sub") == "main")
    #expect(find("toolu_none") == nil)
    #expect(find("") == nil)
    #expect(find("toolu_new", at: now.addingTimeInterval(3_600)) == nil, "很久沒動的檔不是正在進行的對話")
    #expect(CallingSession.find(toolUseID: "toolu_new", project: "Q", corpusRoot: corpus.root, now: now) == nil)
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
