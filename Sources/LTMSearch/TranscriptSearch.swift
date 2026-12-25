import Foundation
import LTMCore

public struct SearchRequest: Sendable {
    public var query: SearchQuery
    public var scope: SearchScope
    public var includeSubagents = false
    /// 這些 session 的對話檔（含它們的 subagent）不搜，別的檔裡帶著這些 session 的紀錄也不算。
    public var excludedSessions: Set<String> = []
    public var limit: Int
    /// 搜多久就停。`nil` 是搜完為止。
    public var timeLimit: TimeInterval?
    /// 每讀一個區塊前問一次；回 `true` 就放棄這次搜尋。
    public var isCancelled: @Sendable () -> Bool = { false }

    public init(query: SearchQuery, scope: SearchScope, limit: Int) {
        self.query = query
        self.scope = scope
        self.limit = limit
    }

    func withLimit(_ limit: Int) -> SearchRequest {
        var copy = self
        copy.limit = limit
        return copy
    }
}

/// 一則命中的 turn，附它的指標。
public struct ScoredTurn: Sendable, Equatable {
    /// 對話檔整份出現在兩個 project 底下時，是名字排在前面的那一個；每個檔的位置在 `sources`。
    public let project: String
    /// 含有這則 turn 的每一個（搜過的）檔各自的 session。集合，排序只為顯示穩定，**不得挑一個當代表**（#25）。
    public let sessions: [String]
    /// 那些檔相對於語料根的路徑。subagent 的檔名不是 session，所以光有 session 找不到檔。
    public let sources: [String]
    public let uuid: String
    public let timestamp: Date
    public let role: String
    /// 整則 turn 定址用的文字。
    public let text: String
    public let passage: Passage
    /// 命中的詞，依查詢裡的順序。
    public let matchedTerms: [String]
    /// 查詢的詞數減去命中的詞數：0 是全部命中。
    public let band: Int
    /// 命中的詞有多少見：Σ ln(M / df)。只在同一個 band 裡比較才有意義。
    public let score: Double
    /// 另外至少有幾則文字相同的 turn。
    public let repeats: Int
}

public struct FileTally: Sendable, Equatable {
    public var files = 0
    public var bytes = 0

    public init(files: Int = 0, bytes: Int = 0) {
        self.files = files
        self.bytes = bytes
    }

    mutating func add(_ file: TranscriptFile) {
        files += 1
        bytes += file.size
    }
}

/// 這次搜了哪裡、哪裡沒搜。
public struct CoverageReport: Sendable, Equatable {
    /// 時間到了，沒搜完。
    public struct Cut: Sendable, Equatable {
        public let remaining: FileTally
        /// 修改時間在這之後的檔案都搜過了。
        public let searchedBackTo: Date
    }

    public var scope: SearchScope
    public var searched = FileTally()
    /// 範圍內沒有搜的 subagent 對話。
    public var subagentsLeftOut = FileTally()
    public var otherProjects = 0
    public var excludedSessions: [String] = []
    /// 讀不到的 project 與檔案。
    public var unreadable: [String] = []
    /// 含有查詢的詞、但不是合法 JSON 的行。下界：括號對得上而內容不合法的行，進不了榜就不會檢查。
    public var damagedLines = 0
    /// 含有查詢的詞、但缺指標而不能回傳的對話。下界：欄位都在而值不能用的，進不了榜就不會檢查。
    public var unusableRecords = 0
    public var cut: Cut?
    /// 命中的比 `limit` 多，有些沒有列出來。
    public var hasMore = false

    public init(scope: SearchScope) { self.scope = scope }
}

public struct SearchOutcome: Sendable, Equatable {
    public let turns: [ScoredTurn]
    public let coverage: CoverageReport
    /// 完整解析了幾行，給量測看。
    public let parsedLines: Int
}

/// 直接在對話檔裡搜尋。
///
/// 先在原始位元組裡找詞，只解析含有詞的行，再用解碼後的文字確認。什麼都不存：每次查詢都讀當下的檔案。
public struct TranscriptSearch: Sendable {
    /// 檢索規則的版本：抽取、band 或分數的規則一改就要換，因為新舊的結果清單不能放在一起比。
    public static let ruleVersion = "direct-search-1"

    public struct Cancelled: Error, CustomStringConvertible {
        public var description: String { "搜尋已取消" }
    }

    let files: TranscriptFiles
    var blockSize = 1 << 20
    var segmentLength = FileSegment.length
    var workers = ProcessInfo.processInfo.activeProcessorCount
    var now: @Sendable () -> Date = { Date() }

    public init(corpusRoot: URL) { files = TranscriptFiles(corpusRoot: corpusRoot) }

    public func run(_ request: SearchRequest) throws -> SearchOutcome {
        precondition(request.limit > 0, "limit 要由呼叫端先驗過")
        return try search(request, deadline: request.timeLimit.map { now().addingTimeInterval($0) }, without: [])
    }

    /// - Parameter lost: 掃描之後讀不回來的檔。這一次不搜，但要說出來。
    private func search(_ request: SearchRequest, deadline: Date?, without lost: Set<String>) throws -> SearchOutcome {
        let listing = try files.list(request.scope)
        var coverage = CoverageReport(scope: request.scope)
        coverage.otherProjects = listing.otherProjects
        coverage.unreadable = listing.unreadableProjects

        var targets: [TranscriptFile] = []
        var excluded: Set<String> = []
        // 同一個檔可以從兩個路徑看到（連結）；搜一次、數一次。
        var once: Set<FileIdentity> = []
        var subagents: [TranscriptFile] = []
        for file in listing.files where !lost.contains(file.key) {
            if request.excludedSessions.contains(file.sessionName) {
                excluded.insert(file.sessionName)
            } else if file.isSubagent, !request.includeSubagents {
                subagents.append(file)
            } else if once.insert(file.identity).inserted {
                targets.append(file)
            }
        }
        for file in subagents where once.insert(file.identity).inserted { coverage.subagentsLeftOut.add(file) }

        // 多留一名：這樣才知道後面還有沒有。
        let limit = request.limit
        let request = request.withLimit(limit + 1)

        let segments = targets.enumerated().flatMap {
            FileSegment.split(file: $0.offset, size: $0.element.size, length: segmentLength)
        }
        let shared = SharedScan(segmentCount: segments.count, floor: MatchFloor(limit: request.limit))
        let clock = now
        let shouldStop: @Sendable () -> Bool = {
            if request.isCancelled() {
                shared.cancel()
                return true
            }
            if let deadline, clock() >= deadline {
                shared.expire()
                return true
            }
            return shared.isStopped
        }
        let targetsToScan = targets
        DispatchQueue.concurrentPerform(iterations: max(1, min(workers, segments.count))) { _ in
            let scan = SegmentScan(request: request, floor: shared.floor)
            let scanner = LineScanner(blockSize: blockSize)
            while let index = shared.claim() {
                let segment = segments[index]
                let file = targetsToScan[segment.file]
                switch scan.run(scanner, file: file, segment: segment, shouldStop: shouldStop) {
                case .finished: shared.finish(index)
                case .unreadable: shared.finish(index, unreadable: file.key)
                case .stopped: break
                }
            }
            shared.collect(scan)
        }
        guard !shared.isCancelled else { throw Cancelled() }

        let total = shared.total(request: request)
        let unreadable = lost.union(shared.unreadable)
        coverage.damagedLines = total.damagedLines
        coverage.unusableRecords = total.unusableRecords
        // 只說真的有、而且真的跳過的。打錯的識別碼什麼都沒排除，說成排除了就是騙人。
        coverage.excludedSessions = excluded.union(total.excludedHere).sorted()
        let unfinished = Set(segments.indices.filter { !shared.isFinished($0) }.map { segments[$0].file })
        var turns: [ScoredTurn] = []
        var vanished: Set<String> = []
        for candidate in rank(total) {
            if turns.count == limit {
                coverage.hasMore = true
                break
            }
            if let turn = load(candidate, from: targets, query: request.query) {
                turns.append(turn)
            } else {
                // 掃描之後檔案被刪掉或改寫了。那一筆回傳不了，但不能當作沒有這回事。
                vanished.formUnion(candidate.group.holders.map { targets[$0.location.file].key })
            }
        }
        // 每種命中組合只留了 `limit` 筆多一點，少了幾筆就補不滿，所以不看那些檔再搜一次。沒有時間了就給手上這些。
        if !vanished.isEmpty, unfinished.isEmpty, !shouldStop() {
            return try search(request.withLimit(limit), deadline: deadline, without: lost.union(vanished))
        }
        let notRead = unreadable.union(vanished)
        var remaining = FileTally()
        for (index, file) in targets.enumerated() where !notRead.contains(file.key) {
            if unfinished.contains(index) { remaining.add(file) } else { coverage.searched.add(file) }
        }
        // `targets` 是新到舊，所以第一個沒搜完的檔就是界線。
        if let first = unfinished.min() {
            coverage.cut = .init(remaining: remaining, searchedBackTo: targets[first].modified)
        }
        coverage.unreadable += notRead.sorted()
        return SearchOutcome(turns: turns, coverage: coverage, parsedLines: total.parsedLines)
    }

    private struct Ranked {
        let group: TurnSelection.Group
        let score: Double
    }

    /// 命中的詞數、詞的稀有度、時間，依序決定先後。
    private func rank(_ scan: SegmentScan) -> [Ranked] {
        let total = Double(scan.matchingLines)
        let rarity = scan.linesPerTerm.map { $0 > 0 ? log(total / Double($0)) : 0 }
        let ranked = scan.selection.buckets.flatMap { terms, groups in
            // 依固定順序加總，同一組詞才會得到逐位元相同的分數。
            let score = rarity.indices.reduce(0.0) { terms & (1 << $1) != 0 ? $0 + rarity[$1] : $0 }
            return groups.map { Ranked(group: $0, score: score) }
        }
        return ranked.sorted { a, b in
            let (countA, countB) = (a.group.newest.terms.nonzeroBitCount, b.group.newest.terms.nonzeroBitCount)
            if countA != countB { return countA > countB }
            if a.score != b.score { return a.score > b.score }
            return a.group.newest.precedes(b.group.newest)
        }
    }

    /// 回到檔案把那一行讀出來。掃描時不留文字，所以記憶體不隨命中數成長。
    private func load(_ ranked: Ranked, from targets: [TranscriptFile], query: SearchQuery) -> ScoredTurn? {
        let newest = ranked.group.newest
        // 副本可以只差在空白，所以從固定的那一個開始，段落才不會每次不同。
        for holder in ranked.group.holders.sorted(by: { $0.precedes($1) }) {
            // 檔案在這期間被改寫的話，內容會對不上；換下一個持有者，都對不上就不回傳這一筆。
            guard let line = LineScanner.readLine(path: targets[holder.location.file].path, at: holder.location),
                case .turn(let turn) = TurnReader.read(line), turn.uuid == newest.uuid
            else { continue }
            let terms = query.terms.enumerated().filter { newest.terms & (1 << $0.offset) != 0 }.map(\.element)
            return ScoredTurn(
                project: newest.project, sessions: Set(ranked.group.holders.map(\.sessionID)).sorted(),
                sources: Set(ranked.group.holders.map { targets[$0.location.file].key }).sorted(),
                uuid: newest.uuid, timestamp: newest.timestamp, role: turn.role, text: turn.text,
                passage: .best(of: turn.pieces, terms: terms), matchedTerms: terms.map(\.text),
                band: query.terms.count - terms.count, score: ranked.score, repeats: ranked.group.members.count - 1)
        }
        return nil
    }
}

/// 一個執行緒自己的掃描結果。掃描時只有那個執行緒碰它，全部掃完才合併，所以不必上鎖。
final class SegmentScan: @unchecked Sendable {
    private let query: SearchQuery
    private let excludedSessions: Set<String>
    private let floor: MatchFloor
    private(set) var selection: TurnSelection
    /// 原始位元組含有各個詞的行數，與含有任一個詞的行數。
    private(set) var linesPerTerm: [Int]
    private(set) var matchingLines = 0
    private(set) var damagedLines = 0
    private(set) var unusableRecords = 0
    private(set) var parsedLines = 0
    /// 在別的檔裡遇到、因為被排除而沒有算進來的 session。
    private(set) var excludedHere: Set<String> = []

    init(request: SearchRequest, floor: MatchFloor) {
        query = request.query
        excludedSessions = request.excludedSessions
        self.floor = floor
        selection = TurnSelection(limit: request.limit)
        linesPerTerm = Array(repeating: 0, count: request.query.terms.count)
    }

    func merge(_ other: SegmentScan) {
        selection.merge(other.selection)
        linesPerTerm = zip(linesPerTerm, other.linesPerTerm).map(+)
        matchingLines += other.matchingLines
        damagedLines += other.damagedLines
        unusableRecords += other.unusableRecords
        parsedLines += other.parsedLines
        excludedHere.formUnion(other.excludedHere)
    }

    func run(
        _ scanner: LineScanner, file: TranscriptFile, segment: FileSegment, shouldStop: () -> Bool
    ) -> LineScanner.Ending {
        scanner.scan(path: file.path, segment: segment, shouldStop: shouldStop) { bytes, range, offset, isTerminated in
            search(bytes, range, at: offset, file: file, index: segment.file, isTerminated: isTerminated)
        }
    }

    private func search(
        _ bytes: UnsafePointer<UInt8>, _ range: Range<Int>, at offset: Int, file: TranscriptFile, index: Int,
        isTerminated: Bool
    ) {
        // 行的起點 → (終點, 命中的詞)。
        var lines: [Int: (end: Int, terms: UInt8)] = [:]
        for (bit, term) in query.terms.enumerated() {
            for needle in term.rawNeedles {
                var from = range.lowerBound
                while let hit = needle.firstOccurrence(in: bytes, from: from, to: range.upperBound) {
                    let start = (LineScanner.lastNewline(in: bytes, from: from, to: hit) ?? from - 1) + 1
                    let end = LineScanner.newline(in: bytes, from: hit, to: range.upperBound) ?? range.upperBound
                    lines[start, default: (end, 0)].terms |= 1 << bit
                    from = end + 1
                    if from >= range.upperBound { break }
                }
            }
        }
        for (start, line) in lines.sorted(by: { $0.key < $1.key }) {
            matchingLines += 1
            for bit in linesPerTerm.indices where line.terms & (1 << bit) != 0 { linesPerTerm[bit] += 1 }
            guard needsParsing(bytes + start, length: line.end - start, terms: line.terms) else { continue }
            parsedLines += 1
            autoreleasepool {
                consider(
                    bytes + start, length: line.end - start, isTerminated: isTerminated, file: file,
                    location: LineLocation(file: index, offset: offset + start, length: line.end - start))
            }
        }
    }

    /// 詞在對話文字裡，而且這一行還可能進榜。
    ///
    /// 看不懂結構的行、缺指標欄位的紀錄不管進不進得了榜都要解析：它們要數出來。別種損壞（數字寫錯、時間讀不懂）
    /// 要解析才看得到，進不了榜的行因此不會算進去，所以回報的數字說的是「至少」。
    private func needsParsing(_ bytes: UnsafePointer<UInt8>, length: Int, terms: UInt8) -> Bool {
        guard let found = SearchableSpans.find(in: bytes, length: length) else { return true }
        var count = 0
        for (bit, term) in query.terms.enumerated() where terms & (1 << bit) != 0 {
            let isThere = found.spans.contains { span in
                term.rawNeedles.contains { $0.firstOccurrence(in: bytes, from: span.lowerBound, to: span.upperBound) != nil }
            }
            if isThere { count += 1 }
        }
        return count > 0 && (!found.hasPointer || floor.allows(matchCount: count))
    }

    private func consider(
        _ bytes: UnsafePointer<UInt8>, length: Int, isTerminated: Bool, file: TranscriptFile, location: LineLocation
    ) {
        let line = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: bytes), count: length, deallocator: .none)
        switch TurnReader.read(line) {
        case .nothingToSearch: return
        case .invalidJSON:
            // 檔案結尾沒有換行的那一行可能正在被寫入，那不是損壞。
            if isTerminated { damagedLines += 1 }
        case .unusable(let pieces):
            if matchedTerms(in: pieces) != 0 { unusableRecords += 1 }
        case .turn(let turn):
            guard !excludedSessions.contains(turn.sessionID) else {
                excludedHere.insert(turn.sessionID)
                return
            }
            let terms = matchedTerms(in: turn.pieces)
            guard terms != 0 else { return }
            // 文字不代表整則內容時，只有同一則 turn 的副本算相同。
            let digest = TextDigest(of: turn.isWhole ? turn.text : "\(turn.uuid)\n\(turn.text)")
            floor.note(digest, matchCount: terms.nonzeroBitCount)
            selection.add(
                MatchedTurn(
                    terms: terms, timestamp: turn.timestamp, project: file.project, uuid: turn.uuid,
                    sessionID: turn.sessionID, digest: digest, location: location))
        }
    }

    /// 在解碼後的文字裡確認。原始位元組命中不代表對話裡有這個詞：它可能在工具輸出、檔案內容或欄位名稱裡。
    private func matchedTerms(in pieces: [TurnPiece]) -> UInt8 {
        var matched: UInt8 = 0
        for piece in pieces {
            var text = piece.text
            text.withUTF8 { buffer in
                guard let base = buffer.baseAddress else { return }
                for (bit, term) in query.terms.enumerated() where matched & (1 << bit) == 0 {
                    if term.textNeedles.contains(where: {
                        $0.firstOccurrence(in: base, from: 0, to: buffer.count) != nil
                    }) {
                        matched |= 1 << bit
                    }
                }
            }
        }
        return matched
    }
}

/// 各執行緒共用的進度。
private final class SharedScan: @unchecked Sendable {
    let floor: MatchFloor
    private let lock = NSLock()
    private var next = 0
    private var finished: [Bool]
    private var expired = false
    private var cancelled = false
    private var scans: [SegmentScan] = []
    private var unreadableFiles: [String] = []

    init(segmentCount: Int, floor: MatchFloor) {
        finished = Array(repeating: false, count: segmentCount)
        self.floor = floor
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    /// 依序發號：段落已經由新到舊排好，先發的先搜。
    func claim() -> Int? {
        locked {
            guard !expired, !cancelled, next < finished.count else { return nil }
            defer { next += 1 }
            return next
        }
    }

    func finish(_ index: Int, unreadable key: String? = nil) {
        locked {
            finished[index] = true
            if let key { unreadableFiles.append(key) }
        }
    }

    func isFinished(_ index: Int) -> Bool { locked { finished[index] } }
    func expire() { locked { expired = true } }
    func cancel() { locked { cancelled = true } }
    var isStopped: Bool { locked { expired || cancelled } }
    var isCancelled: Bool { locked { cancelled } }
    var unreadable: [String] { locked { unreadableFiles } }
    func collect(_ scan: SegmentScan) { locked { scans.append(scan) } }

    func total(request: SearchRequest) -> SegmentScan {
        locked {
            let total = SegmentScan(request: request, floor: floor)
            for scan in scans { total.merge(scan) }
            return total
        }
    }
}

extension TranscriptSearch {
    /// 把漢字寫成 `\uXXXX` 的行有幾行。
    ///
    /// 直接搜尋在原始位元組裡找字，找不到這種寫法。這個計數是那條限制的查法，給 `scripts/measure-search` 用；
    /// 跳脫的反斜線（`\\u4e00` 是文字裡的字面）不算。
    public func countEscapedHanLines() throws -> (files: Int, bytes: Int, lines: Int) {
        let targets = try files.list(.allProjects).files
        let marker = ByteNeedle("\\u".utf8.map { ($0, false) })
        let counts = Slots<Int>(count: targets.count)
        DispatchQueue.concurrentPerform(iterations: targets.count) { i in
            var lines = 0
            _ = LineScanner(blockSize: blockSize).scan(
                path: targets[i].path, segment: FileSegment(file: i, start: 0, end: nil), shouldStop: { false }
            ) { bytes, range, _, _ in
                var from = range.lowerBound
                while let hit = marker.firstOccurrence(in: bytes, from: from, to: range.upperBound) {
                    from = hit + 2
                    guard hit + 6 <= range.upperBound else { continue }
                    var slashes = 0
                    while hit - slashes > range.lowerBound, bytes[hit - slashes - 1] == 0x5C { slashes += 1 }
                    let code = UInt32(String(decoding: UnsafeBufferPointer(start: bytes + hit + 2, count: 4), as: UTF8.self), radix: 16)
                    guard slashes % 2 == 0, let code, (0x4E00...0x9FFF).contains(code) else { continue }
                    lines += 1
                    from = LineScanner.newline(in: bytes, from: hit, to: range.upperBound) ?? range.upperBound
                }
            }
            counts.set(i, lines)
        }
        return (targets.count, targets.reduce(0) { $0 + $1.size }, counts.values.reduce(0) { $0 + ($1 ?? 0) })
    }
}
