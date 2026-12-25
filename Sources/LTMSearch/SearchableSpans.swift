import Foundation

/// 一行原始位元組裡，搜得到的文字在哪幾段，以及指標的欄位在不在。
///
/// 含有詞的行大多不是命中：詞在工具輸出、檔案內容或欄位名稱裡。完整解析那些行是搜尋裡最貴的一步，所以先問一個
/// 便宜的問題：詞有沒有落在 `message.content` 的文字或工具呼叫裡。這裡只認 JSON 的括號與字串，不解碼。
///
/// **只能用來略過，不能用來確認。** 確認仍然由 `TurnReader` 解碼之後做；看不懂的寫法一律回 `nil`，也交給它。
struct SearchableSpans {
    private struct Unreadable: Error {}

    struct Found: Equatable {
        var spans: [Range<Int>] = []
        /// `uuid`、`sessionId`、`timestamp` 三個欄位都有。
        var hasPointer = false
    }

    private let bytes: UnsafePointer<UInt8>
    private let end: Int

    static func find(in bytes: UnsafePointer<UInt8>, length: Int) -> Found? {
        try? SearchableSpans(bytes: bytes, end: length).find()
    }

    private func find() throws -> Found {
        var found: [Range<Int>] = []
        var (uuid, session, timestamp) = (false, false, false)
        let close = try members(at: skipSpace(0)) { key, value in
            if isKey(key, "uuid") { uuid = true }
            if isKey(key, "sessionId") { session = true }
            if isKey(key, "timestamp") { timestamp = true }
            guard isKey(key, "message"), bytes[value] == UInt8(ascii: "{") else { return try skipValue(value) }
            return try members(at: value) { key, value in
                guard isKey(key, "content") else { return try skipValue(value) }
                guard bytes[value] == UInt8(ascii: "[") else {
                    let end = try skipValue(value)
                    if bytes[value] == UInt8(ascii: "\"") { found.append(value..<end) }
                    return end
                }
                return try elements(at: value) { element in
                    guard bytes[element] == UInt8(ascii: "{") else { return try skipValue(element) }
                    var isSearchable = false
                    let end = try members(at: element) { key, value in
                        let end = try skipValue(value)
                        if isKey(key, "type"), isSearchableType(value..<end) { isSearchable = true }
                        return end
                    }
                    if isSearchable { found.append(element..<end) }
                    return end
                }
            }
        }
        guard skipSpace(close) == end else { throw Unreadable() }
        return Found(spans: found, hasPointer: uuid && session && timestamp)
    }

    /// `TurnReader.pieces` 會取文字的那兩種 block。帶跳脫的寫法不解碼，當作搜得到。
    private func isSearchableType(_ value: Range<Int>) -> Bool {
        isKey(value, "text") || isKey(value, "tool_use") || contains(0x5C, in: value)
    }

    /// 走過一個物件。`visit` 收到欄位名（含引號）與值的起點，回傳值的終點；整個函式回傳物件的終點。
    private func members(at start: Int, visit: (Range<Int>, Int) throws -> Int) throws -> Int {
        guard start < end, bytes[start] == UInt8(ascii: "{") else { throw Unreadable() }
        var i = skipSpace(start + 1)
        if i < end, bytes[i] == UInt8(ascii: "}") { return i + 1 }
        while true {
            guard i < end, bytes[i] == UInt8(ascii: "\"") else { throw Unreadable() }
            let key = i..<(try skipString(i))
            guard !contains(0x5C, in: key) else { throw Unreadable() }
            i = skipSpace(key.upperBound)
            guard i < end, bytes[i] == UInt8(ascii: ":") else { throw Unreadable() }
            i = skipSpace(i + 1)
            guard i < end else { throw Unreadable() }
            i = skipSpace(try visit(key, i))
            guard i < end else { throw Unreadable() }
            if bytes[i] == UInt8(ascii: "}") { return i + 1 }
            guard bytes[i] == UInt8(ascii: ",") else { throw Unreadable() }
            i = skipSpace(i + 1)
        }
    }

    private func elements(at start: Int, visit: (Int) throws -> Int) throws -> Int {
        var i = skipSpace(start + 1)
        if i < end, bytes[i] == UInt8(ascii: "]") { return i + 1 }
        while true {
            guard i < end else { throw Unreadable() }
            i = skipSpace(try visit(i))
            guard i < end else { throw Unreadable() }
            if bytes[i] == UInt8(ascii: "]") { return i + 1 }
            guard bytes[i] == UInt8(ascii: ",") else { throw Unreadable() }
            i = skipSpace(i + 1)
        }
    }

    private func skipValue(_ start: Int) throws -> Int {
        switch bytes[start] {
        case UInt8(ascii: "\""): return try skipString(start)
        case UInt8(ascii: "{"), UInt8(ascii: "["):
            // 每一層是哪一種括號，最內層在最低位。比這更深的交給完整解析。
            var (depth, kinds): (Int, UInt64) = (0, 0)
            var i = start
            while i < end {
                switch bytes[i] {
                case UInt8(ascii: "\""):
                    i = try skipString(i)
                    continue
                case UInt8(ascii: "{"), UInt8(ascii: "["):
                    guard depth < 64 else { throw Unreadable() }
                    kinds = kinds << 1 | (bytes[i] == UInt8(ascii: "[") ? 1 : 0)
                    depth += 1
                case UInt8(ascii: "}"), UInt8(ascii: "]"):
                    guard kinds & 1 == (bytes[i] == UInt8(ascii: "]") ? 1 : 0) else { throw Unreadable() }
                    kinds >>= 1
                    depth -= 1
                    if depth == 0 { return i + 1 }
                default: break
                }
                i += 1
            }
            throw Unreadable()
        default:
            var i = start
            while i < end, !Self.endsScalar(bytes[i]) { i += 1 }
            guard i > start else { throw Unreadable() }
            return i
        }
    }

    /// 從開頭的引號走到收尾引號的下一個位元組。
    private func skipString(_ start: Int) throws -> Int {
        var i = start + 1
        while i < end, let hit = memchr(bytes + i, 0x22, end - i) {
            let quote = UnsafeRawPointer(hit) - UnsafeRawPointer(bytes)
            var slashes = 0
            while quote - slashes > i, bytes[quote - slashes - 1] == 0x5C { slashes += 1 }
            if slashes % 2 == 0 { return quote + 1 }
            i = quote + 1
        }
        throw Unreadable()
    }

    private func skipSpace(_ start: Int) -> Int {
        var i = start
        while i < end, bytes[i] == 0x20 || bytes[i] == 0x0A || bytes[i] == 0x0D || bytes[i] == 0x09 { i += 1 }
        return i
    }

    private static func endsScalar(_ byte: UInt8) -> Bool {
        byte == UInt8(ascii: ",") || byte == UInt8(ascii: "}") || byte == UInt8(ascii: "]") || byte <= 0x20
    }

    private func contains(_ byte: UInt8, in range: Range<Int>) -> Bool {
        memchr(bytes + range.lowerBound, Int32(byte), range.count) != nil
    }

    /// `range` 是含引號的字串。
    private func isKey(_ range: Range<Int>, _ name: StaticString) -> Bool {
        range.count == name.utf8CodeUnitCount + 2 && memcmp(bytes + range.lowerBound + 1, name.utf8Start, name.utf8CodeUnitCount) == 0
    }
}
