import CryptoKit
import Foundation

/// 一行在哪個檔的哪裡。
struct LineLocation: Sendable, Equatable {
    let file: Int
    let offset: Int
    let length: Int
}

/// 正規化文字的指紋。文字相同的 turn 只佔一個名額（#77）。
struct TextDigest: Sendable, Hashable {
    private let high: UInt64
    private let low: UInt64

    init(of text: String) {
        let digest = SHA256.hash(data: Data(text.utf8))
        (high, low) = digest.withUnsafeBytes {
            ($0.loadUnaligned(fromByteOffset: 0, as: UInt64.self), $0.loadUnaligned(fromByteOffset: 8, as: UInt64.self))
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

    func isSameTurn(as other: MatchedTurn) -> Bool { uuid == other.uuid && project == other.project }

    /// 同一種詞組合裡的先後：新的在前，再依 project 與 uuid。這是全序，結果因此不受執行緒數影響。
    func precedes(_ other: MatchedTurn) -> Bool {
        if timestamp != other.timestamp { return timestamp > other.timestamp }
        if project != other.project { return project < other.project }
        return uuid < other.uuid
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
        /// 這一群裡看過哪些 turn。只記到上限為止，所以由它得出的「另有幾則」是下界。
        var members: Set<String>
    }

    static let memberLimit = 32

    let limit: Int
    private(set) var buckets: [UInt8: [Group]] = [:]

    init(limit: Int) { self.limit = limit }

    mutating func add(_ turn: MatchedTurn) {
        insert(Group(newest: turn, holders: [turn], members: [Self.memberKey(turn)]))
    }

    mutating func merge(_ other: TurnSelection) {
        for groups in other.buckets.values { groups.forEach { insert($0) } }
    }

    private static func memberKey(_ turn: MatchedTurn) -> String { "\(turn.project)/\(turn.uuid)" }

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
