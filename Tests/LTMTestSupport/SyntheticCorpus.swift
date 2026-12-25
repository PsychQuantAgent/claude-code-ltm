import Foundation

/// 測試用的合成語料：一個臨時目錄，結束時刪掉。內容全部是編的，不從真實對話複製。
public final class SyntheticCorpus {
    public let root: URL

    public init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ltm-corpus-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    @discardableResult
    public func write(_ lines: [String], to key: String, modified: Date? = nil, terminated: Bool = true) throws -> URL {
        let url = root.appendingPathComponent(key)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data((lines.joined(separator: "\n") + (terminated ? "\n" : "")).utf8).write(to: url)
        if let modified {
            try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
        }
        return url
    }

    public static func day(_ n: Int) -> Date { Date(timeIntervalSince1970: 1_760_000_000 + Double(n) * 86_400) }

    public static func stamp(_ date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    }

    /// 一行 jsonl，寫法與 `JSON.stringify` 相同（不跳脫斜線與中文，沒有多餘空白）。
    public static func line(_ object: [String: Any]) -> String {
        let data = try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
        return String(decoding: data, as: UTF8.self)
    }

    public static func user(_ content: Any, id: String = UUID().uuidString, session: String = "S1", at date: Date = day(0)) -> String {
        record("user", content, id: id, session: session, at: date)
    }

    public static func assistant(
        _ blocks: [[String: Any]], id: String = UUID().uuidString, session: String = "S1", at date: Date = day(0)
    ) -> String {
        record("assistant", blocks, id: id, session: session, at: date)
    }

    public static func record(_ type: String, _ content: Any, id: String, session: String, at date: Date) -> String {
        line([
            "type": type, "uuid": id, "sessionId": session, "timestamp": stamp(date),
            "message": ["role": type, "content": content],
        ])
    }

    public static func tool(_ name: String, _ input: [String: Any]) -> [String: Any] {
        ["type": "tool_use", "id": "toolu_1", "name": name, "input": input]
    }

    public static func text(_ text: String) -> [String: Any] { ["type": "text", "text": text] }

    /// 目錄樹的內容與修改時間，用來確認沒有東西被動過。
    public static func snapshot(of root: URL) throws -> [String: String] {
        var result: [String: String] = [:]
        let walker = FileManager.default.enumerator(atPath: root.path)
        while let path = walker?.nextObject() as? String {
            let full = root.appendingPathComponent(path).path
            let attributes = try FileManager.default.attributesOfItem(atPath: full)
            let modified = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            let content = (attributes[.type] as? FileAttributeType) == .typeRegular
                ? (FileManager.default.contents(atPath: full)?.base64EncodedString() ?? "") : "dir"
            result[path] = "\(modified) \(content)"
        }
        return result
    }
}

/// 固定種子的亂數，每次執行都產生同一串。
public struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64
    public init(seed: UInt64) { state = seed }
    public mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
