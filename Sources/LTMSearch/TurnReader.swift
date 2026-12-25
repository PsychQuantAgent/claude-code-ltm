import Foundation
import LTMCore

/// 一則 turn 裡可以被搜到的一段文字。
struct TurnPiece: Sendable, Equatable {
    /// 這段文字來自哪裡。`nil` 是對話本身，否則是工具呼叫的哪一欄（例如 `Bash command`）。
    let origin: String?
    let text: String
    /// 原欄位比 `text` 長（工具欄位只取前 200 字）。
    var isCut = false
}

/// 從一行 jsonl 讀出的 turn。
struct TranscriptTurn: Sendable, Equatable {
    let uuid: String
    let sessionID: String
    let timestamp: Date
    let role: String
    /// 定址用的文字：`Anchor` 的內容指紋由它算出。
    let text: String
    let pieces: [TurnPiece]
}

enum TurnReading: Sendable, Equatable {
    case turn(TranscriptTurn)
    /// 不是對話，或沒有可以搜的文字。正常情形，不必回報。
    case nothingToSearch
    /// 是對話，但缺 uuid／sessionId／timestamp，或識別碼的形狀不對。沒有指標就不能回傳，所以要數出來。
    case unusable
    case invalidJSON
}

/// 一行 jsonl → turn。
///
/// 什麼算「可以搜的文字」只在這裡決定。語料是外來資料，任何不合預期的紀錄都回一個值，絕不 trap。
enum TurnReader {
    static func read(_ line: Data) -> TurnReading {
        guard let object = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else {
            return .invalidJSON
        }
        return read(object)
    }

    static func read(_ object: [String: Any]) -> TurnReading {
        // hook 注入的文字存成 `type: "attachment"`，所以在這裡就被擋掉，不必認得它的內容。
        guard let type = object["type"] as? String, type == "user" || type == "assistant",
            let message = object["message"] as? [String: Any]
        else { return .nothingToSearch }

        let content = message["content"]
        guard !isToolResultOnly(content) else { return .nothingToSearch }
        let text = addressedText(of: content)
        // `Anchor` 對空的 span 與正規化後是空的文字會 trap，所以在這裡先擋。
        guard !isBlank(text) else { return .nothingToSearch }

        guard let uuid = object["uuid"] as? String, let sessionID = object["sessionId"] as? String,
            let rawTimestamp = object["timestamp"] as? String, let timestamp = parseTimestamp(rawTimestamp),
            (try? OpaqueIdentifier.validate(uuid)) != nil, (try? OpaqueIdentifier.validate(sessionID)) != nil
        else { return .unusable }
        return .turn(
            TranscriptTurn(
                uuid: uuid, sessionID: sessionID, timestamp: timestamp,
                role: (message["role"] as? String) ?? type, text: text, pieces: pieces(of: content)))
    }

    /// `tool_use.input` 裡算作 metadata 的欄位。**封閉列舉，不得依性質相似類推第八個**：每一個都是「做了什麼」，
    /// 不是「結果是什麼」。`content`、`new_string`、`old_string`、`body`、`prompt` 是內容，刻意不在裡面（#6）。
    static let toolMetadataFields = [
        "command", "file_path", "path", "pattern", "query", "url", "description",
    ]

    /// 單一欄位取多長。指令本身可以夾帶整份內容（`echo "…" > f`），截斷讓「跑了什麼」留得住。
    static let toolMetadataFieldLimit = 200

    /// `ltm_query` 自己的呼叫。查詢字串是問題，不是記憶；讓它可以被搜到，每次查詢都會先找到上一次的查詢（#62）。
    static func isOwnQuery(toolName: String) -> Bool {
        toolName == "ltm_query" || toolName.hasSuffix("__ltm_query")
    }

    /// 可以被搜到的每一段，原樣，不含 ltm 為了顯示而加的標籤。
    static func pieces(of content: Any?) -> [TurnPiece] {
        if let text = content as? String { return [TurnPiece(origin: nil, text: text)] }
        guard let blocks = content as? [[String: Any]] else { return [] }
        var pieces: [TurnPiece] = []
        for block in blocks {
            switch block["type"] as? String {
            case "text":
                if let text = block["text"] as? String, !text.isEmpty {
                    pieces.append(TurnPiece(origin: nil, text: text))
                }
            case "tool_use":
                guard let name = block["name"] as? String, !name.isEmpty, !isOwnQuery(toolName: name) else { continue }
                pieces.append(TurnPiece(origin: "tool", text: name))
                let input = (block["input"] as? [String: Any]) ?? [:]
                for field in toolMetadataFields {
                    guard let raw = input[field] as? String, !raw.isEmpty else { continue }
                    let kept = raw.prefix(toolMetadataFieldLimit)
                    pieces.append(
                        TurnPiece(origin: "\(name) \(field)", text: String(kept), isCut: kept.endIndex < raw.endIndex))
                }
            default: continue
            }
        }
        return pieces
    }

    /// 定址用的文字。與索引版的寫法相同（同一則 turn 算出同一個內容指紋），只差 `ltm_query` 的呼叫不再算進來。
    static func addressedText(of content: Any?) -> String {
        if let text = content as? String { return text }
        guard let blocks = content as? [[String: Any]] else { return "" }
        var parts: [String] = []
        for block in blocks {
            switch block["type"] as? String {
            case "text":
                if let text = block["text"] as? String, !text.isEmpty { parts.append(text) }
            case "tool_use":
                let name = (block["name"] as? String) ?? "?"
                if !isOwnQuery(toolName: name) { parts.append(toolSummary(name: name, block: block)) }
            case "tool_result":
                // 只記成敗，不記內容（#6）。
                parts.append("⟨tool_result \((block["is_error"] as? Bool) ?? false ? "error" : "ok")⟩")
            default: continue
            }
        }
        return parts.joined(separator: "\n")
    }

    private static func toolSummary(name: String, block: [String: Any]) -> String {
        var parts = ["⟨tool \(name)"]
        let input = (block["input"] as? [String: Any]) ?? [:]
        for field in toolMetadataFields {
            guard let raw = input[field] as? String, !raw.isEmpty else { continue }
            let flat = raw.replacingOccurrences(of: "\n", with: " ")
            let kept = flat.prefix(toolMetadataFieldLimit)
            parts.append("\(field)=\(kept)" + (kept.endIndex < flat.endIndex ? "…" : ""))
        }
        return parts.joined(separator: " ") + "⟩"
    }

    /// 與「`Anchor.normalize` 之後是空的」同義，但看到第一個不是空白的字就停。
    static func isBlank(_ text: String) -> Bool { text.allSatisfy(\.isWhitespace) }

    /// 除了 tool_result 沒有別的文字。Claude Code 把每個工具結果寫成獨立的 user 紀錄，那些不是誰說的話（#67）。
    static func isToolResultOnly(_ content: Any?) -> Bool {
        guard let blocks = content as? [[String: Any]] else { return false }
        var sawResult = false
        for block in blocks {
            switch block["type"] as? String {
            case "tool_result": sawResult = true
            case "tool_use": return false
            case "text":
                if let text = block["text"] as? String, !isBlank(text) { return false }
            default: continue
            }
        }
        return sawResult
    }

    /// ISO 8601。Claude Code 寫的是 `2026-12-25T04:27:09.123Z`，那一種直接算；其他寫法交給 Foundation。
    static func parseTimestamp(_ raw: String) -> Date? {
        if let seconds = parseUTC(Array(raw.utf8)) { return Date(timeIntervalSince1970: seconds) }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: raw) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: raw)
    }

    /// 恰好是 `YYYY-MM-DDTHH:MM:SS(.fff)?Z`，否則 `nil`。
    private static func parseUTC(_ b: [UInt8]) -> Double? {
        guard b.count == 20 || b.count == 24, b.last == UInt8(ascii: "Z"), b[4] == 0x2D, b[7] == 0x2D,
            b[10] == UInt8(ascii: "T"), b[13] == 0x3A, b[16] == 0x3A
        else { return nil }
        func number(_ range: Range<Int>) -> Int? {
            var value = 0
            for i in range {
                guard (0x30...0x39).contains(b[i]) else { return nil }
                value = value * 10 + Int(b[i] - 0x30)
            }
            return value
        }
        guard let year = number(0..<4), let month = number(5..<7), let day = number(8..<10),
            let hour = number(11..<13), let minute = number(14..<16), let second = number(17..<19),
            year >= 1970, (1...12).contains(month), hour < 24, minute < 60, second < 60
        else { return nil }
        let leap = (year % 4 == 0 && year % 100 != 0) || year % 400 == 0
        let lengths = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
        guard day >= 1, day <= lengths[month - 1] else { return nil }
        var milliseconds = 0
        if b.count == 24 {
            guard b[19] == 0x2E, let fraction = number(20..<23) else { return nil }
            milliseconds = fraction
        }
        let y = year - 1
        let daysBeforeYear = y * 365 + y / 4 - y / 100 + y / 400 - 719_162
        let days = daysBeforeYear + lengths[..<(month - 1)].reduce(0, +) + day - 1
        return Double(days * 86_400 + hour * 3_600 + minute * 60 + second) + Double(milliseconds) / 1_000
    }
}
