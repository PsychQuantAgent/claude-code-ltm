import Foundation

/// 找出正在呼叫工具的是哪一段對話。
///
/// 使用者剛問的那句話就在最新的對話檔裡，含有全部的查詢詞，每次都會排第一。要把它排除，得先知道它是哪個 session。
/// 環境變數 `CLAUDE_CODE_SESSION_ID` 不夠：MCP server 一直拿著啟動時的值，`/clear` 之後就是上一段對話的了。
/// Claude Code 會在每次呼叫附上 tool-use 識別碼，而那個識別碼此刻就寫在正在進行的對話檔裡，所以拿它去找。
public enum CallingSession {
    /// 只看最近改過的檔，而且只看結尾：這次呼叫是剛剛才寫進去的。
    static let recentSeconds: TimeInterval = 600
    static let tailBytes = 4 << 20

    public static func find(toolUseID: String, project: String, corpusRoot: URL, now: Date = Date()) -> String? {
        guard !toolUseID.isEmpty, let listing = try? TranscriptFiles(corpusRoot: corpusRoot).list(.project(project))
        else { return nil }
        let needle = ByteNeedle(toolUseID.utf8.map { ($0, false) })
        for file in listing.files {
            // 由新到舊，所以第一個太舊的之後都太舊。
            guard now.timeIntervalSince(file.modified) < recentSeconds else { return nil }
            let length = min(file.size, tailBytes)
            guard length > 0,
                let tail = LineScanner.readLine(
                    path: file.path, at: LineLocation(file: 0, offset: file.size - length, length: length))
            else { continue }
            let isCaller = tail.withUnsafeBytes { raw -> Bool in
                guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return false }
                return needle.firstOccurrence(in: base, from: 0, to: raw.count) != nil
            }
            if isCaller { return file.sessionName }
        }
        return nil
    }
}
