import Foundation
import LTMTestSupport
import Testing

@testable import LTMSearch

private func passage(_ pieces: [String], _ query: String, limit: Int = Passage.maximumLength) throws -> Passage {
    Passage.best(
        of: pieces.map { TurnPiece(origin: nil, text: $0) }, terms: try SearchQuery(parsing: query).terms, limit: limit)
}

// spectra-scenario: retrieval / A long turn is cut around its matches / A term in the middle
@Test("長的 turn 截在命中處周圍，兩側都標明截過")
func cutsAroundTheMatch() throws {
    let text = String(repeating: "x", count: 2_500) + "flock" + String(repeating: "x", count: 2_495)
    let result = try passage([text], "flock")
    #expect(result.text.count <= 600)
    #expect(result.text.contains("flock"))
    #expect(text.contains(result.text))
    #expect(result.isCutBefore && result.isCutAfter)
}

@Test("放得下就整段回傳，不標截斷")
func returnsShortTextWhole() throws {
    #expect(try passage(["the flock decision"], "flock") == Passage(
        text: "the flock decision", origin: nil, isCutBefore: false, isCutAfter: false))
}

@Test("挑含最多種詞的那一處，不是第一次出現的地方")
func prefersTheDensestPlace() throws {
    let filler = String(repeating: "。", count: 700)
    let result = try passage(["flock\(filler)flock 與 inode\(filler)inode"], "flock inode")
    #expect(result.text.contains("flock 與 inode"))
}

@Test("命中在開頭或結尾時，把額度用在另一側")
func usesTheWholeLimitAtTheEdges() throws {
    let filler = String(repeating: "字", count: 2_000)
    let head = try passage(["鎖" + filler], "鎖")
    let tail = try passage([filler + "鎖"], "鎖")
    #expect(head.text.utf16.count == 600 && head.text.hasPrefix("鎖") && !head.isCutBefore && head.isCutAfter)
    #expect(tail.text.utf16.count == 600 && tail.text.hasSuffix("鎖") && tail.isCutBefore && !tail.isCutAfter)
}

@Test("其他段落沒有回傳也算截斷；工具欄位標明來源")
func countsOtherPiecesAsCut() throws {
    let terms = try SearchQuery(parsing: "zebra").terms
    let result = Passage.best(
        of: [TurnPiece(origin: nil, text: "前言"), TurnPiece(origin: "Bash command", text: "grep zebra", isCut: true)],
        terms: terms)
    #expect(result == Passage(text: "grep zebra", origin: "Bash command", isCutBefore: true, isCutAfter: true))
}

@Test("隨機文字：段落逐位元組出現在原文裡、不超過上限、含有命中的詞，截斷標記正確")
func passagesAreVerbatimOnRandomText() throws {
    var random = SeededGenerator(seed: 7)
    let alphabet = ["a", "鎖", "👩‍👩‍👧", "e\u{301}", "\n", " ", "🇹🇼", "\u{200D}", "zebra", "檢索"]
    for _ in 0..<1_500 {
        let text = "." + (0..<Int.random(in: 0...80, using: &random)).map { _ in alphabet.randomElement(using: &random)! }.joined()
            + ["zebra", "檢索"].randomElement(using: &random)!
            + (0..<Int.random(in: 0...80, using: &random)).map { _ in alphabet.randomElement(using: &random)! }.joined()
        let limit = Int.random(in: 12...90, using: &random)
        let result = try passage([text], "zebra 檢索", limit: limit)
        #expect(result.text.utf16.count <= limit)
        let whole = Array(text.utf8), part = Array(result.text.utf8)
        let position = try #require((0...(whole.count - part.count)).first { whole[$0..<($0 + part.count)].elementsEqual(part) })
        // 逐 scalar 比：詞的後面可能黏著組合符號，那時以字元比會說沒有。
        #expect(["zebra", "檢索"].contains { result.text.range(of: $0, options: .literal) != nil })
        if !result.isCutBefore { #expect(position == 0) }
        if !result.isCutAfter { #expect(whole.suffix(part.count).elementsEqual(part)) }
        #expect(!result.text.unicodeScalars.contains("\u{FFFD}"))
    }
}

@Test("再縮短的段落仍然含有命中的詞，原本就有的截斷標記留著")
func shortensAroundTheMatch() throws {
    let text = String(repeating: "前", count: 300) + "flock" + String(repeating: "後", count: 200)
    let passage = Passage(text: text, origin: "Bash command", isCutBefore: false, isCutAfter: true)
    let shorter = passage.shortened(to: 60, around: ["flock"])
    #expect(shorter.text.count <= 60 && shorter.text.contains("flock"))
    #expect(shorter.origin == "Bash command" && shorter.isCutBefore && shorter.isCutAfter)
}

@Test("同一個詞先出現幾百次，仍然挑得到所有的詞都在的那一處")
func looksPastManyRepeats() throws {
    let text = String(repeating: "flock ", count: 300) + String(repeating: "x", count: 900) + " flock 與 inode"
    #expect(try passage([text], "flock inode").text.contains("flock 與 inode"))
}

@Test("工具呼叫的名稱不算「前面還有」；別的內容才算")
func aWholeCommandIsNotCut() throws {
    func cut(_ blocks: [[String: Any]]) throws -> [Bool] {
        let passage = Passage.best(of: TurnReader.pieces(of: blocks), terms: try SearchQuery(parsing: "zebra").terms)
        return [passage.isCutBefore, passage.isCutAfter]
    }
    let command = SyntheticCorpus.tool("Bash", ["command": "rm zebra"])
    #expect(try cut([command]) == [false, false])
    #expect(try cut([SyntheticCorpus.text("先刪掉"), command]) == [true, false])
    #expect(try cut([command, SyntheticCorpus.tool("Bash", ["command": "ls"])]) == [false, true])
    #expect(try cut([SyntheticCorpus.tool("Bash", ["command": "rm zebra", "description": "x"])]) == [false, true])
    // 沒有欄位可取的呼叫，名稱本身就是搜得到的文字：段落沒帶到它就是還有。
    #expect(try cut([SyntheticCorpus.text("zebra"), SyntheticCorpus.tool("TodoWrite", [:])]) == [false, true])
    #expect(try cut([SyntheticCorpus.tool("TodoWrite", [:]), SyntheticCorpus.text("zebra")]) == [true, false])
    #expect(try cut([SyntheticCorpus.tool("TodoWrite", [:]), command]) == [true, false])
}

@Test("段落裡有幾種詞，跟逐一試過每個位置的最大值相同：詞會重疊，也會包住別的詞")
func passagesHoldAsManyTermsAsFit() throws {
    var random = SeededGenerator(seed: 91)
    let words = ["哈", "哈哈", "a哈", "zz", "哈哈a", "b"]
    for _ in 0..<1_500 {
        let text = (0..<Int.random(in: 2...8, using: &random)).map { _ in
            Bool.random(using: &random)
                ? String(repeating: ".", count: Int.random(in: 1...7, using: &random))
                : ["哈哈哈", "a哈哈a", "zz", "哈", "b"].randomElement(using: &random)!
        }.joined()
        let terms = Set((0..<3).map { _ in words.randomElement(using: &random)! }).sorted()
        let limit = Int.random(in: 4...12, using: &random)
        // 全部是一個 UTF-16 單位的字，所以位置可以直接用字數算。
        let characters = Array(text)
        func held(_ slice: ArraySlice<Character>) -> Int { terms.count { String(slice).contains($0) } }
        let most = characters.indices.map { held(characters[$0..<min(characters.count, $0 + limit)]) }.max() ?? 0
        guard most > 0 else { continue }
        let result = try passage([text], terms.joined(separator: " "), limit: limit)
        #expect(held(ArraySlice(result.text)) == most, "\(text)｜\(terms)｜\(limit)｜\(result.text)")
    }
}
