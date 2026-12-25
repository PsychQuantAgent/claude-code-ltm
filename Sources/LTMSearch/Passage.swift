import Foundation

/// 回傳給呼叫端的一段原文：一段連續、逐字的文字，加上兩側有沒有被截掉。
public struct Passage: Sendable, Equatable {
    public let text: String
    /// 這段文字來自工具呼叫的哪一欄；`nil` 是對話本身。
    public let origin: String?
    public let isCutBefore: Bool
    public let isCutAfter: Bool

    public var isCut: Bool { isCutBefore || isCutAfter }

    /// 上限，以 UTF-16 code unit 計。用它而不是 `Character`：一個 `Character` 可以帶上千個組合符號，而接收端
    /// 算長度用的是 UTF-16。
    public static let maximumLength = 600

    /// 更短的一段，仍然落在命中的詞周圍。
    public func shortened(to limit: Int, around terms: [String]) -> Passage {
        let shorter = Passage.best(
            of: [TurnPiece(origin: origin, text: text)], terms: terms.map { SearchTerm($0) }, limit: limit)
        return Passage(
            text: shorter.text, origin: origin, isCutBefore: isCutBefore || shorter.isCutBefore,
            isCutAfter: isCutAfter || shorter.isCutAfter)
    }
}

extension Passage {
    /// 挑一段最多 `limit` 長、含最多種命中詞的原文。同樣多時取最前面的。
    static func best(of pieces: [TurnPiece], terms: [SearchTerm], limit: Int = maximumLength) -> Passage {
        var best: (piece: Int, start: Int, end: Int, distinct: Int)?
        for (index, piece) in pieces.enumerated() {
            guard let window = densestWindow(in: piece.text, terms: terms, limit: limit) else { continue }
            if best == nil || window.distinct > best!.distinct {
                best = (index, window.start, window.end, window.distinct)
            }
        }
        // 呼叫端只對命中的 turn 取段落，所以照理一定找得到；找不到時給開頭，不給空的。
        let chosen = best ?? (0, 0, 0, 0)
        guard pieces.indices.contains(chosen.piece) else {
            return Passage(text: "", origin: nil, isCutBefore: false, isCutAfter: false)
        }
        let piece = pieces[chosen.piece]
        let text = piece.text
        let length = text.utf16.count
        let slack = max(0, limit - (chosen.end - chosen.start))
        // 命中之前留三分之一、之後留三分之二；一側用不完就給另一側。
        var start = max(0, chosen.start - slack / 3)
        let end = min(length, start + limit)
        start = max(0, min(start, end - limit))
        func index(_ offset: Int) -> String.Index { text.utf16.index(text.startIndex, offsetBy: offset) }
        // 對齊字元邊界時不能切掉命中的詞本身：詞的後面可能黏著組合符號，字元邊界在詞的裡面。
        let lower = min(aligned(index(start), in: text, forward: true), index(chosen.start))
        let upper = max(aligned(index(end), in: text, forward: false), index(chosen.end))
        return Passage(
            text: String(text[lower..<upper]), origin: piece.origin,
            isCutBefore: lower > text.startIndex || chosen.piece > 0,
            isCutAfter: upper < text.endIndex || piece.isCut || chosen.piece + 1 < pieces.count)
    }

    /// 移到最近的字元邊界。單一字元長到離譜時退而求其次，停在 Unicode scalar 的邊界。
    private static func aligned(_ index: String.Index, in text: String, forward: Bool) -> String.Index {
        var scalar = index
        while scalar > text.startIndex, scalar < text.endIndex, String.Index(scalar, within: text.unicodeScalars) == nil {
            scalar = forward ? text.utf16.index(after: scalar) : text.utf16.index(before: scalar)
        }
        var candidate = scalar
        for _ in 0..<64 {
            if candidate == text.startIndex || candidate == text.endIndex || String.Index(candidate, within: text) != nil {
                return candidate
            }
            candidate = forward
                ? text.unicodeScalars.index(after: candidate) : text.unicodeScalars.index(before: candidate)
        }
        return scalar
    }

    /// 含最多種詞的最短區間，以 UTF-16 位移表示。每個詞最多看前 200 次出現，一則塞滿同一個詞的 turn 不會拖慢它。
    private static func densestWindow(
        in text: String, terms: [SearchTerm], limit: Int
    ) -> (start: Int, end: Int, distinct: Int)? {
        let bytes = Array(text.utf8)
        var found: [(start: Int, end: Int, term: Int)] = []
        bytes.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return }
            for (index, term) in terms.enumerated() {
                for needle in term.textNeedles {
                    var from = 0
                    var seen = 0
                    while seen < 200, let at = needle.firstOccurrence(in: base, from: from, to: buffer.count) {
                        found.append((at, at + needle.count, index))
                        from = at + needle.count
                        seen += 1
                    }
                }
            }
        }
        guard !found.isEmpty else { return nil }
        found.sort { ($0.start, $0.end) < ($1.start, $1.end) }
        let offsets = utf16Offsets(of: Set(found.flatMap { [$0.start, $0.end] }).sorted(), in: bytes)

        var best = (start: offsets[found[0].start]!, end: offsets[found[0].end]!, distinct: 1)
        for i in found.indices {
            let start = offsets[found[i].start]!
            var covered: Set<Int> = []
            for j in i..<found.count {
                let end = offsets[found[j].end]!
                if end - start > limit { break }
                if covered.insert(found[j].term).inserted, covered.count > best.distinct {
                    best = (start, end, covered.count)
                }
            }
            if best.distinct == terms.count { break }
        }
        best.end = min(best.end, best.start + limit)
        return best
    }

    /// 位元組位移 → UTF-16 位移，一次走完。`wanted` 要遞增。
    private static func utf16Offsets(of wanted: [Int], in bytes: [UInt8]) -> [Int: Int] {
        var result: [Int: Int] = [:]
        var units = 0
        var next = 0
        for (position, byte) in bytes.enumerated() {
            while next < wanted.count, wanted[next] == position {
                result[position] = units
                next += 1
            }
            // 接續位元組不算；四位元組的字元在 UTF-16 是兩個單位。
            if byte & 0xC0 != 0x80 { units += byte >= 0xF0 ? 2 : 1 }
        }
        while next < wanted.count {
            result[wanted[next]] = units
            next += 1
        }
        return result
    }
}
