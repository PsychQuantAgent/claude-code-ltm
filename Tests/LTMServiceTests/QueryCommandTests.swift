import Foundation
import LTMSearch
import LTMService
import Testing

@testable import ltm

@Test("選項接到搜尋的要求上")
func buildsTheSearchRequest() throws {
    func request(_ raw: [String]) throws -> SearchRequest {
        try QueryCommand.request(for: "flock", scope: .allProjects, Arguments(raw, valueOptions: ["k", "max-seconds", "exclude-session"]))
    }
    let full = try request(["--k", "3", "--max-seconds", "7", "--exclude-session", "S1", "--include-subagents"])
    #expect(full.limit == 3 && full.timeLimit == 7 && full.excludedSessions == ["S1"] && full.includeSubagents)
    let plain = try request([])
    #expect(plain.limit == 20 && plain.timeLimit == nil && plain.excludedSessions.isEmpty && !plain.includeSubagents)
}

@Test("終端機會執行的字元換成看得見的寫法；換行、定位、中文與表情符號不動")
func showsControlCharacters() {
    #expect(ResultText.forTerminal("a\u{1B}[2K\r\u{202E}b\u{9B}") == "a<U+001B>[2K<U+000D><U+202E>b<U+009B>")
    #expect(ResultText.forTerminal("中文\t😀👨‍👩‍👧\n") == nil)
}
