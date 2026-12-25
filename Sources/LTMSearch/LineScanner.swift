import Foundation

/// 一個檔案裡的一段。只負責**起點**落在 `start..<end` 的那些行；最後一行可以超出 `end`。
struct FileSegment: Sendable, Equatable {
    let file: Int
    let start: Int
    /// `nil` 是一直到檔案結尾，包含列舉之後才寫進去的。
    let end: Int?

    static let length = 32 << 20

    /// 把檔案切成段，由後往前：對話檔的新內容在結尾。
    static func split(file: Int, size: Int, length: Int = length) -> [FileSegment] {
        let count = max(1, (size + length - 1) / length)
        return (0..<count).reversed().map { i in
            FileSegment(file: file, start: i * length, end: i == count - 1 ? nil : (i + 1) * length)
        }
    }
}

/// 逐區塊讀檔，把完整的行交出去。
///
/// 用 `pread` 讀進自己的緩衝區，不用 `mmap`：檔案在 mmap 期間被截短，讀到結尾之後的位址會讓整個行程收到 SIGBUS。
/// 緩衝區只有在單獨一行比它長的時候才變大。
final class LineScanner {
    enum Ending: Equatable {
        case finished
        case stopped
        case unreadable
    }

    private var buffer: UnsafeMutableRawPointer
    private var capacity: Int

    init(blockSize: Int) {
        capacity = max(blockSize, 16)
        buffer = .allocate(byteCount: capacity, alignment: 16)
    }

    deinit { buffer.deallocate() }

    /// - Parameters:
    ///   - shouldStop: 每次讀檔之前問一次。
    ///   - body: 收到一段連續的行、這一段在檔案裡的位移，以及行尾有沒有換行。沒有換行的只會是檔案的最後一行，
    ///     它可能正在被寫入。
    func scan(
        path: String, segment: FileSegment, shouldStop: () -> Bool,
        body: (UnsafePointer<UInt8>, Range<Int>, Int, Bool) -> Void
    ) -> Ending {
        let descriptor = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return .unreadable }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return .unreadable }
        let size = Int(info.st_size)

        // 從 `start` 的前一個位元組開始：它若是換行，第一行就從 `start` 開始；否則第一個換行之前屬於上一段。
        var offset = max(0, segment.start - 1)
        var skipsPartialLine = segment.start > 0
        var filled = 0
        while offset + filled < size {
            if shouldStop() { return .stopped }
            if filled == capacity { grow() }
            let count = pread(descriptor, buffer + filled, min(capacity - filled, size - offset - filled), off_t(offset + filled))
            if count < 0 {
                if errno == EINTR { continue }
                return .unreadable
            }
            // 檔案在讀的期間變短了。已經交出去的行都是完整的，到此為止。
            if count == 0 { return .finished }
            let searchedUpTo = filled
            filled += count
            let bytes = UnsafePointer(buffer.assumingMemoryBound(to: UInt8.self))

            var lineStart = 0
            if skipsPartialLine {
                guard let newline = Self.newline(in: bytes, from: 0, to: filled) else {
                    offset += filled
                    filled = 0
                    continue
                }
                lineStart = newline + 1
                skipsPartialLine = false
            }
            // 起點在 `end` 之後的行屬於下一段。
            if let end = segment.end, offset + lineStart >= end { return .finished }
            guard var completeEnd = Self.lastNewline(in: bytes, from: max(lineStart, min(searchedUpTo, filled)), to: filled)
            else {
                keepTail(from: lineStart, filled: &filled, offset: &offset)
                continue
            }
            completeEnd += 1
            var isLast = false
            if let end = segment.end, offset + completeEnd >= end {
                // 最後一行是起點在 `end` 之前的那一行：它的結尾是 `end - 1` 起的第一個換行。
                let boundary = max(lineStart, end - offset - 1)
                completeEnd = (Self.newline(in: bytes, from: boundary, to: filled) ?? completeEnd - 1) + 1
                isLast = true
            }
            if completeEnd > lineStart { body(bytes, lineStart..<completeEnd, offset, true) }
            if isLast { return .finished }
            keepTail(from: completeEnd, filled: &filled, offset: &offset)
        }
        if filled > 0, !skipsPartialLine {
            body(UnsafePointer(buffer.assumingMemoryBound(to: UInt8.self)), 0..<filled, offset, false)
        }
        return .finished
    }

    private func keepTail(from start: Int, filled: inout Int, offset: inout Int) {
        guard start > 0 else { return }
        memmove(buffer, buffer + start, filled - start)
        offset += start
        filled -= start
    }

    private func grow() {
        let larger = UnsafeMutableRawPointer.allocate(byteCount: capacity * 2, alignment: 16)
        larger.copyMemory(from: buffer, byteCount: capacity)
        buffer.deallocate()
        buffer = larger
        capacity *= 2
    }

    static func newline(in bytes: UnsafePointer<UInt8>, from: Int, to: Int) -> Int? {
        guard from < to, let hit = memchr(bytes + from, 0x0A, to - from) else { return nil }
        return UnsafeRawPointer(hit) - UnsafeRawPointer(bytes)
    }

    static func lastNewline(in bytes: UnsafePointer<UInt8>, from: Int, to: Int) -> Int? {
        var i = to - 1
        while i >= from {
            if bytes[i] == 0x0A { return i }
            i -= 1
        }
        return nil
    }

    /// 讀回一行。長度或內容對不上由呼叫端判斷。
    static func readLine(path: String, at location: LineLocation) -> Data? {
        let descriptor = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        var line = Data(count: location.length)
        let count = line.withUnsafeMutableBytes { target -> Int in
            var done = 0
            while done < location.length {
                let n = pread(descriptor, target.baseAddress! + done, location.length - done, off_t(location.offset + done))
                if n < 0, errno == EINTR { continue }
                if n <= 0 { break }
                done += n
            }
            return done
        }
        return count == location.length ? line : nil
    }
}
