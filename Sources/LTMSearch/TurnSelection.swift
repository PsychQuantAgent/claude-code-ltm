import CryptoKit
import Foundation

/// 一行在哪個檔的哪裡。
struct LineLocation: Sendable, Equatable {
    let file: Int
    let offset: Int
    let length: Int
}

/// 文字的指紋，不計空白的差異。文字相同的 turn 只佔一個名額（#77）。
struct TextDigest: Sendable, Hashable {
    private let high: UInt64
    private let low: UInt64

    init(of text: String) {
        let digest = SHA256.hash(data: Self.collapsingWhitespace(in: text))
        (high, low) = digest.withUnsafeBytes {
            ($0.loadUnaligned(fromByteOffset: 0, as: UInt64.self), $0.loadUnaligned(fromByteOffset: 8, as: UInt64.self))
        }
    }

    /// 連續的空白收成一個空格，頭尾的拿掉。
    ///
    /// 直接看 UTF-8 位元組，不用 `Anchor.normalize`：每一則命中的 turn 都要算一次，而後者逐字查 Unicode 屬性。
    /// 差別只有它不做 NFC，所以同一句話的兩種合成寫法會被當成不同的文字，各佔一個名額。
    static func collapsingWhitespace(in text: String) -> [UInt8] {
        var text = text
        return text.withUTF8 { bytes in
            var out: [UInt8] = []
            out.reserveCapacity(bytes.count)
            var i = 0
            while i < bytes.count {
                let length = whitespaceLength(bytes, i)
                if length > 0 {
                    if let last = out.last, last != 0x20 { out.append(0x20) }
                    i += length
                } else {
                    out.append(bytes[i])
                    i += 1
                }
            }
            if out.last == 0x20 { out.removeLast() }
            return out
        }
    }

    /// 在 `i` 開始的空白字元佔幾個位元組；不是空白就是 0。Unicode 的 White_Space 是固定的 25 個碼位。
    private static func whitespaceLength(_ bytes: UnsafeBufferPointer<UInt8>, _ i: Int) -> Int {
        let first = bytes[i]
        if first < 0x80 { return first == 0x20 || (0x09...0x0D).contains(first) ? 1 : 0 }
        guard first == 0xC2 || (0xE1...0xE3).contains(first), i + 1 < bytes.count else { return 0 }
        let second = bytes[i + 1]
        if first == 0xC2 { return second == 0x85 || second == 0xA0 ? 2 : 0 }
        guard i + 2 < bytes.count else { return 0 }
        switch (first, second, bytes[i + 2]) {
        case (0xE1, 0x9A, 0x80), (0xE2, 0x80, 0x80...0x8A), (0xE2, 0x80, 0xA8), (0xE2, 0x80, 0xA9), (0xE2, 0x80, 0xAF),
            (0xE2, 0x81, 0x9F), (0xE3, 0x80, 0x80):
            return 3
        default: return 0
        }
    }
}

/// 一則命中的 turn，還沒有文字。
struct MatchedTurn: Sendable {
    /// 命中了哪些詞，一個詞一個 bit。
    let terms: UInt8
    let timestamp: Date
    let project: String
    let uuid: String
    let sessionID: String
    let digest: TextDigest
    let location: LineLocation

    /// 對話檔可以整份出現在兩個 project 底下，所以只看 uuid。只在文字也相同時才問。
    func isSameTurn(as other: MatchedTurn) -> Bool { uuid == other.uuid }

    /// 同一種詞組合裡的先後：新的在前，再依 uuid、project 與在哪個檔的哪裡。這是全序，結果因此不受執行緒數影響。
    ///
    /// uuid 要在 project 之前：副本可以在不同的 project 底下，反過來比的話，同一則 turn 的兩個副本會落在別的 turn
    /// 兩側，留下哪些副本就看讀檔的先後。
    func precedes(_ other: MatchedTurn) -> Bool {
        if timestamp != other.timestamp { return timestamp > other.timestamp }
        if uuid != other.uuid { return uuid < other.uuid }
        if project != other.project { return project < other.project }
        return (location.file, location.offset) < (other.location.file, other.location.offset)
    }
}

/// 有上界的挑選。
///
/// 詞的稀有度要掃完才知道，所以掃描途中沒辦法只留一份前 k 名。但命中同一組詞的 turn 分數必然相同，不論稀有度
/// 最後是多少，於是每一種組合各留最新的 k 組就夠了：最後的答案一定在裡面。組合最多 2⁸ − 1 種，記憶體因此有上界。
struct TurnSelection: Sendable {
    /// 文字相同的一群 turn，以最新的那一則代表。
    struct Group: Sendable {
        var newest: MatchedTurn
        /// 含有代表那一則 turn 的每一行（resume 會把同一則 turn 複製到好幾個檔）。
        var holders: [MatchedTurn]
        /// 這一群裡看過哪些 turn。只記到上限為止，而且一群被擠出去再回來時從頭數，所以由它得出的「另有幾則」是下界，
    /// 每次查也可能不同。
        var members: Set<String>
    }

    static let memberLimit = 32

    let limit: Int
    private(set) var buckets: [UInt8: [Group]] = [:]

    init(limit: Int) { self.limit = limit }

    mutating func add(_ turn: MatchedTurn) {
        insert(Group(newest: turn, holders: [turn], members: [turn.uuid]))
    }

    mutating func merge(_ other: TurnSelection) {
        for groups in other.buckets.values { groups.forEach { insert($0) } }
    }

    private mutating func insert(_ group: Group) {
        // 先拿出來再放回去：留在字典裡改的話，每次都會複製整個陣列。
        var groups = buckets.removeValue(forKey: group.newest.terms) ?? []
        defer { buckets[group.newest.terms] = groups }
        var merged = group
        if let known = groups.firstIndex(where: { $0.newest.digest == group.newest.digest }) {
            merged = Self.combine(groups.remove(at: known), group)
        } else if groups.count == limit, let worst = groups.last, !group.newest.precedes(worst.newest) {
            return
        }
        let position = groups.firstIndex { merged.newest.precedes($0.newest) } ?? groups.count
        groups.insert(merged, at: position)
        if groups.count > limit { groups.removeLast() }
    }

    private static func combine(_ a: Group, _ b: Group) -> Group {
        var (winner, other) = b.newest.precedes(a.newest) ? (b, a) : (a, b)
        if winner.newest.isSameTurn(as: other.newest) { winner.holders += other.holders }
        for member in other.members where winner.members.count < memberLimit { winner.members.insert(member) }
        return winner
    }
}

/// 「再命中這麼少的詞，已經不可能進榜」的門檻，所有執行緒共用。
///
/// 一行的原始位元組含 c 個詞，解碼後最多也只命中 c 個。已經有 k 群命中得比 c 多，這一行就不必解析。
final class MatchFloor: @unchecked Sendable {
    private let lock = NSLock()
    private let limit: Int
    /// 各命中數看過的文字指紋。每一種記到 k 個就停。
    private var seen: [Int: Set<TextDigest>] = [:]
    private var floor = 0

    init(limit: Int) { self.limit = limit }

    func allows(matchCount: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return matchCount >= floor
    }

    func note(_ digest: TextDigest, matchCount: Int) {
        lock.lock()
        defer { lock.unlock() }
        guard matchCount > floor, seen[matchCount, default: []].count < limit else { return }
        seen[matchCount, default: []].insert(digest)
        var better = 0
        for count in seen.keys.sorted(by: >) {
            better += seen[count]!.count
            if better >= limit {
                floor = max(floor, count)
                return
            }
        }
    }
}
