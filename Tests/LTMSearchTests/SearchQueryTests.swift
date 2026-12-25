import Foundation
import LTMTestSupport
import Testing

@testable import LTMSearch

// spectra-scenario: retrieval / Terms are literal and independent / How a query is read
@Test("查詢怎麼切成詞", arguments: [
    ("flock inode", ["flock", "inode"]),
    ("\"write lock\" flock", ["write lock", "flock"]),
    ("Flock flock", ["Flock"]),
    ("檢索", ["檢索"]),
])
func readsTheQuery(query: String, terms: [String]) throws {
    #expect(try SearchQuery(parsing: query).terms.map(\.text) == terms)
}

@Test("繁簡互相命中，而且互為變體的兩個詞只算一個")
func matchesBothHanForms() throws {
    let term = try #require(try SearchQuery(parsing: "檢索").terms.first)
    #expect(Set(term.textNeedles.map { String(decoding: $0.folded, as: UTF8.self) }) == ["檢索", "检索"])
    #expect(try SearchQuery(parsing: "檢索 检索").terms.count == 1)
}

// spectra-scenario: retrieval / Too many terms are refused / Nine terms
@Test("九個詞被拒絕，訊息說出上限與收到幾個")
func refusesNineTerms() {
    let error = #expect(throws: SearchQueryError.tooManyTerms(received: 9)) {
        try SearchQuery(parsing: "a1 a2 a3 a4 a5 a6 a7 a8 a9")
    }
    #expect(error?.description.contains("8") == true && error?.description.contains("9") == true)
}

@Test("八個不同的詞可以；重複的不佔名額")
func acceptsEightDistinctTerms() throws {
    #expect(try SearchQuery(parsing: "a1 a2 a3 a4 a5 a6 a7 a8 A8 a1").terms.count == 8)
}

@Test("沒有詞的查詢被拒絕", arguments: ["", "  \n\t", "\u{3000}", "\"\"", "\"  \""])
func refusesAQueryWithoutTerms(query: String) {
    #expect(throws: SearchQueryError.noTerms) { try SearchQuery(parsing: query) }
}

@Test("沒有收尾的引號是普通字元；全形空白也切詞")
func treatsALoneQuoteLiterally() throws {
    #expect(try SearchQuery(parsing: "\"open flock").terms.map(\.text) == ["\"open", "flock"])
    #expect(try SearchQuery(parsing: "鎖\u{3000}檔").terms.map(\.text) == ["鎖", "檔"])
}

@Test("在 jsonl 裡找的樣子與 JSON 的寫法一致，包括引號、反斜線與控制字元")
func encodesTermsTheWayJSONDoes() throws {
    for text in ["say \"hi\"", #"C:\new"#, "a\tb\nc", "\u{01}x", "路徑/a"] {
        let line = SyntheticCorpus.user("前 \(text) 後")
        let needle = ByteNeedle(SearchTerm.jsonBytes(of: text))
        let bytes = Array(line.utf8)
        let found = bytes.withUnsafeBufferPointer { needle.firstOccurrence(in: $0.baseAddress!, from: 0, to: $0.count) }
        #expect(found != nil, "找不到：\(text.debugDescription)")
    }
    // 跳脫序列裡的字母要分大小寫：`\N` 不是換行。
    let newline = ByteNeedle(SearchTerm.jsonBytes(of: "\n"))
    let upper = Array(#"\N"#.utf8)
    #expect(upper.withUnsafeBufferPointer { newline.firstOccurrence(in: $0.baseAddress!, from: 0, to: 2) } == nil)
}

@Test("太長的詞具名拒絕：它放不進回傳的段落")
func refusesATermThatDoesNotFitAPassage() throws {
    #expect(throws: SearchQueryError.termTooLong(length: 201)) {
        try SearchQuery(parsing: String(repeating: "x", count: 201))
    }
    #expect(try SearchQuery(parsing: String(repeating: "x", count: 200)).terms.count == 1)
}

@Test("寫法互有重疊的兩個詞都留著；其中一個的寫法全都在另一個裡才算重複", arguments: [
    ("發 髮", 2), ("髮 發", 2), ("乾 幹", 2), ("檢索 检索", 1), ("检索 檢索", 1), ("flock FLOCK", 1),
])
func keepsTermsThatOnlyOverlap(text: String, count: Int) throws {
    #expect(try SearchQuery(parsing: text).terms.count == count)
}

@Test("詞以組合符號開頭時，那個符號不會跟著前面的空白一起不見")
func keepsALeadingCombiningMark() throws {
    let terms = try SearchQuery(parsing: "zzz \u{301}flock \"a \u{301}b\"").terms
    #expect(terms.map { Array($0.text.unicodeScalars) } == ["zzz", "\u{301}flock", "a \u{301}b"].map { Array($0.unicodeScalars) })
}
