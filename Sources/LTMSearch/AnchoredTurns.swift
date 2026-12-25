import Foundation
import LTMCore

/// 把記下來的 anchor 對回對話檔裡的 turn。
///
/// 使用歷史只存指標，要知道它指的內容還在不在，就得回去讀原文。只讀 anchor 指到的那些 project，每個檔走一次。
/// 整批讀完放進值型別：`CorpusReader` 會對每一筆事件問一次，不能每問一次就掃一次檔。
public struct AnchoredTurns: CorpusReader {
    private let turns: [String: Turn]
    /// 中途被叫停、或有檔讀不到：有些 turn 沒找到是因為沒讀到，不是不在了。
    public let isPartial: Bool

    /// 不讀任何檔案；給不看歷史的策略用。
    public static let none = AnchoredTurns(turns: [:], isPartial: false)

    private init(turns: [String: Turn], isPartial: Bool) {
        self.turns = turns
        self.isPartial = isPartial
    }

    public func turn(id: String, inSource source: String) -> Turn? { turns[Self.key(source, id)] }

    private static func key(_ source: String, _ id: String) -> String { "\(source)/\(id)" }

    /// - Parameter shouldStop: 每讀一個區塊前問一次。
    public static func load(
        _ anchors: [Anchor], corpusRoot: URL, shouldStop: @escaping @Sendable () -> Bool = { false }
    ) throws -> AnchoredTurns {
        let wanted = Dictionary(grouping: Set(anchors), by: \.source).mapValues { Set($0.map(\.turnID)) }
        guard !wanted.isEmpty else { return .none }
        let files = TranscriptFiles(corpusRoot: corpusRoot)
        var work: [(file: TranscriptFile, source: String, ids: Set<String>)] = []
        var isListed = true
        for project in try files.projects() {
            let source = ProjectFingerprint.of(project)
            guard let ids = wanted[source] else { continue }
            let listing = try files.list(.project(project))
            work += listing.files.map { ($0, source, ids) }
            if !listing.unreadableProjects.isEmpty { isListed = false }
        }
        let found = Slots<(turns: [String: Turn], finished: Bool)>(count: work.count)
        let items = work
        DispatchQueue.concurrentPerform(iterations: items.count) { i in
            autoreleasepool { found.set(i, read(items[i].file, source: items[i].source, ids: items[i].ids, shouldStop)) }
        }
        var turns: [String: Turn] = [:]
        // 同一則 turn 的副本內容相同；先到先得，順序固定所以結果固定。
        for part in found.values { turns.merge(part?.turns ?? [:]) { first, _ in first } }
        return AnchoredTurns(turns: turns, isPartial: !isListed || found.values.contains { $0?.finished != true })
    }

    private static let marker = ByteNeedle("\"uuid\":\"".utf8.map { ($0, false) })

    private static func read(
        _ file: TranscriptFile, source: String, ids: Set<String>, _ shouldStop: () -> Bool
    ) -> (turns: [String: Turn], finished: Bool) {
        var turns: [String: Turn] = [:]
        func search(_ bytes: UnsafePointer<UInt8>, _ range: Range<Int>) {
            var from = range.lowerBound
            while let hit = marker.firstOccurrence(in: bytes, from: from, to: range.upperBound) {
                let start = hit + marker.count
                from = start
                // 識別碼最長 64 個字元（`OpaqueIdentifier`）。
                let window = min(range.upperBound, start + 65)
                guard let close = memchr(bytes + start, 0x22, window - start) else { continue }
                let length = UnsafeRawPointer(close) - UnsafeRawPointer(bytes + start)
                let id = String(decoding: UnsafeBufferPointer(start: bytes + start, count: length), as: UTF8.self)
                guard ids.contains(id), turns[key(source, id)] == nil else { continue }
                let lineStart = (LineScanner.lastNewline(in: bytes, from: range.lowerBound, to: hit) ?? range.lowerBound - 1) + 1
                let lineEnd = LineScanner.newline(in: bytes, from: hit, to: range.upperBound) ?? range.upperBound
                let line = Data(bytes: bytes + lineStart, count: lineEnd - lineStart)
                // 巢狀的物件也可能有 `uuid`，所以要看解析出來的那一則是不是要找的。
                guard case .turn(let turn) = TurnReader.read(line), turn.uuid == id else { continue }
                turns[key(source, id)] = Turn(id: id, role: turn.role, timestamp: turn.timestamp, text: turn.text)
            }
        }
        let ending = LineScanner(blockSize: 1 << 20).scan(
            path: file.path, segment: FileSegment(file: 0, start: 0, end: nil), shouldStop: shouldStop,
            body: { bytes, range, _, _ in search(bytes, range) })
        return (turns, ending == .finished)
    }
}
