import Foundation

/// 找出正在呼叫工具的是哪一段對話。
///
/// 使用者剛問的那句話就在最新的對話檔裡，含有全部的查詢詞，每次都會排第一。要把它排除，得先知道它是哪個 session。
/// 環境變數 `CLAUDE_CODE_SESSION_ID` 不夠：MCP server 一直拿著啟動時的值，`/clear` 之後就是上一段對話的了。
/// Claude Code 會在每次呼叫附上 tool-use 識別碼，而那個識別碼此刻就寫在正在進行的對話檔裡，所以拿它去找。
public enum CallingSession {
    /// 對話檔與 subagent 的檔各看最近改過的這麼多個，而且只看結尾：這次呼叫寫進去之後，那個檔就停在那裡等結果。
    ///
    /// 分開數，因為一段對話可以同時派出很多 subagent，它們寫檔都在這次呼叫之後。也不用「幾分鐘之內改過」當條件：
    /// 等使用者按同意可以等很久。認不出來的代價不小：上一段對話會被當成目前這段排除掉。
    static let recentFiles = 100
    static let tailBytes = 4 << 20

    /// - Parameters:
    ///   - project: `nil` 是不知道在哪個 project，那就全部找。
    ///   - shouldStop: 每讀一個檔之前問一次；回 `true` 就放棄，當作認不出來。
    public static func find(
        toolUseID: String, project: String?, corpusRoot: URL, shouldStop: () -> Bool = { false }
    ) -> String? {
        guard !toolUseID.isEmpty,
            let listing = try? TranscriptFiles(corpusRoot: corpusRoot).list(project.map { .project($0) } ?? .allProjects)
        else { return nil }
        let needle = ByteNeedle(toolUseID.utf8.map { ($0, false) })
        var room = [false: recentFiles, true: recentFiles]
        // 由新到舊。
        for file in listing.files {
            guard room[file.isSubagent, default: 0] > 0 else { continue }
            room[file.isSubagent]! -= 1
            guard !shouldStop() else { return nil }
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
