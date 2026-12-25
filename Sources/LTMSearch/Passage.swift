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
        // 段落取自工具呼叫的欄位時，標題已經寫了那個呼叫的名稱，不算漏掉。
        let ownName = piece.origin != nil && !piece.isToolName ? pieces[..<chosen.piece].lastIndex(where: \.isToolName) : nil
        return Passage(
            text: String(text[lower..<upper]), origin: piece.origin,
            isCutBefore: lower > text.startIndex || (0..<chosen.piece).contains { $0 != ownName },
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

    /// 一種寫法找到哪裡了。
    private struct Occurrences {
        let term: Int
        let needle: ByteNeedle
        /// 下一次出現的起點。
        var next: Int?
        var end: Int? { next.map { $0 + needle.count } }
    }

    /// 含最多種詞的一段，以 UTF-16 位移表示。同樣多時取最先湊齊的。
    ///
    /// 依出現的**結尾**由前往後走一遍：湊得最齊的那一段一定結束在某次出現的結尾，而其他的詞都取已經結束的最後
    /// 一次。依起點走的話，一個長的詞還沒結束就會被當成在裡面。同一個詞出現幾萬次也不必全部記下來。
    private static func densestWindow(
        in text: String, terms: [SearchTerm], limit: Int
    ) -> (start: Int, end: Int, distinct: Int)? {
        let bytes = Array(text.utf8)
        return bytes.withUnsafeBufferPointer { buffer -> (start: Int, end: Int, distinct: Int)? in
            guard let base = buffer.baseAddress else { return nil }
            /// 接續位元組不算；四位元組的字元在 UTF-16 是兩個單位。
            func units(_ from: Int, _ to: Int) -> Int {
                var (count, i) = (0, from)
                while i < to {
                    let byte = base[i]
                    if byte & 0xC0 != 0x80 { count += byte >= 0xF0 ? 2 : 1 }
                    i += 1
                }
                return count
            }
            var searches: [Occurrences] = []
            for (index, term) in terms.enumerated() {
                for needle in term.textNeedles {
                    searches.append(Occurrences(
                        term: index, needle: needle, next: needle.firstOccurrence(in: base, from: 0, to: buffer.count)))
                }
            }
            var latest: [Int?] = Array(repeating: nil, count: terms.count)
            var best: (start: Int, end: Int, distinct: Int)?
            var (position, positionUnits) = (0, 0)
            while true {
                var first: Int?
                for i in searches.indices {
                    guard let end = searches[i].end else { continue }
                    if first == nil || end < searches[first!].end! { first = i }
                }
                guard let first, let start = searches[first].next, let end = searches[first].end else { break }
                positionUnits += units(position, end)
                position = end
                let startUnits = positionUnits - units(start, end)
                let term = searches[first].term
                latest[term] = max(latest[term] ?? 0, startUnits)
                // 從下一個位元組找起，不是從這次的結尾：「哈哈哈」裡有兩個「哈哈」。
                searches[first].next = searches[first].needle.firstOccurrence(in: base, from: start + 1, to: buffer.count)
                var (distinct, earliest) = (0, startUnits)
                for case let seen? in latest where positionUnits - seen <= limit {
                    distinct += 1
                    earliest = min(earliest, seen)
                }
                if distinct > best?.distinct ?? 0 { best = (earliest, positionUnits, distinct) }
                if distinct == terms.count { break }
            }
            // 詞本身比 `limit` 長時一個都放不下；那時給它的開頭。
            guard let found = best ?? latest.compactMap({ $0 }).first.map({ ($0, $0 + limit, 1) }) else { return nil }
            return (found.start, min(found.end, found.start + limit), found.distinct)
        }
    }
}
