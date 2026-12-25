import Foundation

/// 查詢裡的一個詞。
public struct SearchTerm: Sendable, Equatable {
    /// 使用者打的字。
    public let text: String
    /// 在 jsonl 的原始位元組裡找的樣子（JSON 字串的寫法），每個繁簡變體一個。
    let rawNeedles: [ByteNeedle]
    /// 在解碼後的文字裡找的樣子。
    let textNeedles: [ByteNeedle]

    init(_ text: String) {
        self.text = text
        let variants = QueryExpansion.variants(of: text)
        rawNeedles = variants.map { ByteNeedle(Self.jsonBytes(of: $0)) }
        textNeedles = variants.map { ByteNeedle(text: $0) }
    }

    /// 找得到這個詞的地方，用 `other` 都找得到。
    ///
    /// 只有一種寫法相同不算：「台灣」與「臺灣」的簡體都是「台湾」，把後者當成重複丟掉，寫「臺灣」的就找不到了。
    func isCovered(by other: SearchTerm) -> Bool { textNeedles.allSatisfy(other.textNeedles.contains) }

    /// `JSON.stringify` 會寫出的位元組：引號、反斜線與控制字元跳脫，其他字元原樣。
    ///
    /// 跳脫序列裡的字母要分大小寫（`\n` 不是 `\N`）。會把中文寫成 `\uXXXX` 的寫入者不在支援範圍內：Claude Code
    /// 不這樣寫，查法與檢查結果在 `docs/measurements/2026-12-25-direct-transcript-search.md`。
    static func jsonBytes(of text: String) -> [(byte: UInt8, foldsCase: Bool)] {
        var out: [(UInt8, Bool)] = []
        func escape(_ sequence: String) { out.append(contentsOf: sequence.utf8.map { ($0, false) }) }
        for byte in text.utf8 {
            switch byte {
            case 0x22: escape("\\\"")
            case 0x5C: escape("\\\\")
            case 0x08: escape("\\b")
            case 0x0C: escape("\\f")
            case 0x0A: escape("\\n")
            case 0x0D: escape("\\r")
            case 0x09: escape("\\t")
            case 0..<0x20: escape(String(format: "\\u%04x", byte))
            default: out.append((byte, true))
            }
        }
        return out
    }
}

public enum SearchQueryError: Error, Sendable, Equatable, CustomStringConvertible {
    case noTerms
    case tooManyTerms(received: Int)
    case termTooLong(length: Int)

    public var description: String {
        switch self {
        case .noTerms:
            return "查詢裡沒有任何詞。請給幾個短的關鍵詞，用空白分開。"
        case .tooManyTerms(let received):
            return "一次最多 \(SearchQuery.maximumTerms) 個詞，收到 \(received) 個。請挑最能認出那段對話的幾個。"
        case .termTooLong(let length):
            return "一個詞最長 \(SearchQuery.maximumTermLength) 個字，收到 \(length) 個。請改用其中最有辨識度的一小段。"
        }
    }
}

/// 一次查詢要找的詞。
///
/// 每個詞逐字比對、彼此獨立：turn 只要含其中一個就算命中，含越多排越前面。整句話幾乎不會逐字出現在過去的
/// 對話裡，所以這裡不把輸入當成一句話。
public struct SearchQuery: Sendable, Equatable {
    /// 上限存在的理由是記憶體：每一種「命中了哪些詞」的組合各留 k 筆，8 個詞是 255 種（見 `TurnSelection`）。
    public static let maximumTerms = 8
    /// 詞要放得進回傳的段落裡（`Passage.maximumLength`），所以長度也有上限。以 UTF-16 code unit 計。
    public static let maximumTermLength = 200

    public let terms: [SearchTerm]

    /// 以空白切開；成對的雙引號裡是一個詞，可以含空白。重複的詞（含同一個詞的繁簡寫法）只算一次。
    public init(parsing text: String) throws {
        var terms: [SearchTerm] = []
        for word in Self.words(in: text) {
            guard word.utf16.count <= Self.maximumTermLength else {
                throw SearchQueryError.termTooLong(length: word.utf16.count)
            }
            let term = SearchTerm(word)
            if terms.contains(where: { term.isCovered(by: $0) }) { continue }
            if let narrower = terms.firstIndex(where: { $0.isCovered(by: term) }) {
                terms[narrower] = term
            } else {
                terms.append(term)
            }
        }
        guard !terms.isEmpty else { throw SearchQueryError.noTerms }
        // 具名拒絕而不是取前 8 個：安靜地少找幾個詞，回答的就是另一個問題。
        guard terms.count <= Self.maximumTerms else {
            throw SearchQueryError.tooManyTerms(received: terms.count)
        }
        self.terms = terms
    }

    /// 逐 scalar 走：以字走的話，空白後面的組合符號會跟空白算成同一個字，一起被丟掉。
    private static func words(in text: String) -> [String] {
        var words: [String] = []
        var rest = Substring(text).unicodeScalars
        while true {
            rest = rest.drop(while: \.properties.isWhitespace)
            guard let first = rest.first else { return words }
            if first == "\"" {
                let body = rest.dropFirst()
                if let end = body.firstIndex(of: "\"") {
                    let phrase = body[..<end]
                    if !phrase.allSatisfy(\.properties.isWhitespace) { words.append(String(phrase)) }
                    rest = body[body.index(after: end)...]
                    continue
                }
                // 沒有收尾的引號當成普通字元。
            }
            let word = rest.prefix { !$0.properties.isWhitespace }
            words.append(String(word))
            rest = rest[word.endIndex...]
        }
    }
}
