import Foundation
import LTMSearch

/// 外來的文字放進輸出時的寫法。CLI 與 MCP 共用。
///
/// 對話裡的文字、project 名與檔名都可以含換行。原樣印出來，一段對話就能偽造出看起來像 ltm 自己說的一行。
public enum ResultText {
    /// 原文每一行前面都有這個，讀者看得出哪些字是對話裡的。
    public static let passagePrefix = "   │ "

    /// 一段原文 → 帶前綴的幾行。
    ///
    /// 在每一種 Unicode 換行處切開，否則原文裡的 `U+2028` 就能另起一行、脫離前綴。各種換行因此都印成同一種；
    /// 逐字的原樣在 `--json`。
    public static func passageLines(_ text: String) -> [String] {
        text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map { passagePrefix + $0 }
    }

    /// 終端機會執行的字元換成看得見的寫法。沒有的話回 `nil`。
    ///
    /// 對話裡的 `ESC [2K` 能擦掉前綴，雙向文字的控制字元能把一行倒過來，都可以讓原文看起來像 ltm 說的話。只在
    /// 輸出到終端機時換：寫進檔案或管線的要維持原樣。
    public static func forTerminal(_ text: String) -> String? {
        func isUnsafe(_ scalar: Unicode.Scalar) -> Bool {
            switch scalar.value {
            case 0x09, 0x0A: false
            case 0..<0x20, 0x7F..<0xA0, 0x061C, 0x200E, 0x200F, 0x202A...0x202E, 0x2066...0x2069: true
            default: false
            }
        }
        guard text.unicodeScalars.contains(where: isUnsafe) else { return nil }
        return text.unicodeScalars.map { isUnsafe($0) ? String(format: "<U+%04X>", $0.value) : String($0) }.joined()
    }

    /// 壓成一行。用在名字與路徑。
    public static func singleLine(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.map { CharacterSet.newlines.contains($0) ? "␤" : $0 }))
    }

    /// 壓成一行，太長就截斷。只用在讀者手上本來就有原文的東西（查詢的詞、環境變數的值）。
    public static func abbreviated(_ text: String, to limit: Int = 40) -> String {
        let line = singleLine(text)
        return line.count > limit ? line.prefix(limit) + "…" : line
    }

    /// 一筆結果：標題、逐字的段落、指標。
    ///
    /// - Parameter maximumLength: 超過就把段落縮短（以 UTF-16 計）。指標不會被拿掉：找不回原文的段落沒有用。
    public static func block(_ rank: Int, _ hit: QueryHit, maximumLength: Int = .max) -> String {
        let pointers = pointerLines(hit, maximumLength: maximumLength / 2)
        // 段落縮到比命中的詞還短，就看不出為什麼命中了。
        let shortest = hit.matchedTerms.map(\.utf16.count).max() ?? 0
        var passage = hit.passage
        while true {
            let text = ([heading(rank, hit, passage)] + passageLines(passage.text) + pointers).joined(separator: "\n")
            guard text.utf16.count > maximumLength else { return text }
            let shorter = passage.shortened(
                to: max(shortest, passage.text.utf16.count * 3 / 4), around: hit.matchedTerms)
            guard shorter.text.utf16.count < passage.text.utf16.count else { return text }
            passage = shorter
        }
    }

    private static func heading(_ rank: Int, _ hit: QueryHit, _ passage: Passage) -> String {
        var line = "\(rank). [\(singleLine(hit.project))] \(ISO8601DateFormatter().string(from: hit.timestamp)) \(singleLine(hit.role))"
        line += "　命中 \(hit.matchedTerms.map { abbreviated($0) }.joined(separator: "、"))"
        if let origin = passage.origin { line += "　在工具呼叫的 \(abbreviated(origin))" }
        switch (passage.isCutBefore, passage.isCutAfter) {
        case (true, true): line += "　（節錄，前後還有）"
        case (true, false): line += "　（節錄，前面還有）"
        case (false, true): line += "　（節錄，後面還有）"
        case (false, false): break
        }
        if hit.repeats > 0 { line += "　另有至少 \(hit.repeats) 則文字相同" }
        return line
    }

    /// session 是集合：全部列出，不挑一個當代表（#25）。檔案多到放不下時列出放得下的，並說還有幾個。
    private static func pointerLines(_ hit: QueryHit, maximumLength: Int) -> [String] {
        let label = hit.sessionSources.count > 1 ? "sessions" : "session"
        let (sessions, moreSessions) = fitting(hit.sessionSources.map(singleLine), within: maximumLength / 2)
        let (sources, moreSources) = fitting(hit.sources.map(singleLine), within: maximumLength / 2)
        let rest = moreSessions > 0 ? "，另有 \(moreSessions) 個" : ""
        return ["   ↳ \(label) \(sessions.joined(separator: ", "))\(rest)  turn \(hit.uuid)"]
            + sources.map { "     \($0)" }
            + (moreSources > 0 ? ["     另有 \(moreSources) 個檔也有這一則"] : [])
    }

    private static func fitting(_ items: [String], within limit: Int) -> (shown: ArraySlice<String>, hidden: Int) {
        var length = 0
        let shown = items.prefix {
            length += $0.utf16.count
            return length <= limit
        }
        let count = max(shown.count, min(1, items.count))
        return (items.prefix(count), items.count - count)
    }
}

/// 「搜了哪裡、哪裡沒搜」的說法。
///
/// CLI 與 MCP 說的是同一件事，只差怎麼擴大範圍的寫法。
public enum CoverageText {
    public enum Surface: Sendable {
        case commandLine
        case tool

        var subagents: String { self == .tool ? "include_subagents: true" : "--include-subagents" }
        var allProjects: String { self == .tool ? "all_projects: true" : "--all-projects" }
        var limit: String { self == .tool ? "limit" : "--k" }
        var session: String { self == .tool ? "include_current_session: true" : "拿掉 --exclude-session" }
        var moreTime: String {
            self == .tool
                ? "請使用者把環境變數 LTM_MCP_SEARCH_SECONDS 調大（單位是秒），再重開 Claude Code" : "把 --max-seconds 調大或拿掉"
        }
    }

    /// - Parameter root: 語料根。結果裡的路徑是相對於它的，不說的話讀者找不到檔。
    public static func lines(_ coverage: CoverageReport, for surface: Surface, root: URL) -> [String] {
        var lines = ["搜了 \(size(coverage.searched))，都在 \(ResultText.singleLine(root.path)) 底下。"]
        if coverage.hasMore { lines.append("還有別的命中沒有列出來：把 \(surface.limit) 調大，或多給一個詞。") }
        if let cut = coverage.cut {
            // 進到下一秒：寫出來的時間沒有小數，捨去的話，同一秒裡還沒搜的檔就被說成搜過了。
            let searchedBackTo = Date(timeIntervalSince1970: cut.searchedBackTo.timeIntervalSince1970.rounded(.up))
            lines.append(
                "⚠ 時間到了，還有 \(size(cut.remaining)) 沒搜完；\(ISO8601DateFormatter().string(from: searchedBackTo)) "
                    + "之後改過的檔都搜過了。要搜完：\(surface.moreTime)。")
        }
        if !coverage.unreadable.isEmpty {
            let shown = coverage.unreadable.prefix(3).map(ResultText.singleLine).joined(separator: "、")
            let more = coverage.unreadable.count > 3 ? " 等" : ""
            lines.append("⚠ 有 \(coverage.unreadable.count) 個專案或檔案讀不到、或沒有讀完，結果可能不完整：\(shown)\(more)")
        }
        if coverage.damagedLines > 0 { lines.append("⚠ 有至少 \(coverage.damagedLines) 行含有查詢的詞，但不是合法的 JSON，沒有算進來。") }
        if coverage.unusableRecords > 0 { lines.append("⚠ 有至少 \(coverage.unusableRecords) 則對話含有查詢的詞，但缺少識別碼或時間，沒有算進來。") }

        var leftOut: [String] = []
        if coverage.subagentsLeftOut.files > 0 {
            leftOut.append("- subagent 的對話，\(size(coverage.subagentsLeftOut))：\(surface.subagents)")
        }
        if coverage.otherProjects > 0 {
            leftOut.append("- 其他 \(coverage.otherProjects) 個專案：\(surface.allProjects)")
        }
        for session in coverage.excludedSessions {
            let name = surface == .tool ? "目前這段對話（session \(ResultText.singleLine(session))）" : "session \(ResultText.singleLine(session))"
            leftOut.append("- \(name)：\(surface.session)")
        }
        if !leftOut.isEmpty { lines += ["沒有搜的範圍，與加進來的方法："] + leftOut }
        return lines
    }

    static func size(_ tally: FileTally) -> String {
        let megabytes = Double(tally.bytes) / 1e6
        let amount = megabytes >= 1_000 ? String(format: "%.1f GB", megabytes / 1_000) : String(format: "%.1f MB", megabytes)
        return "\(tally.files) 個檔（\(amount)）"
    }
}

/// 舊版留下的索引。
///
/// 裡面有對話文字，現在沒有任何東西讀它，所以要告訴使用者可以刪。**ltm 不自己刪**：那是使用者的資料。
public enum LeftoverIndex {
    public static func notice(environment: [String: String], home: String = NSHomeDirectory()) -> String? {
        let directory = environment["LTM_DERIVED_ROOT"] ?? home + "/.claude-ltm/derived"
        let isLeftOver = ["index.sqlite3", "vectors.bin"].contains {
            FileManager.default.fileExists(atPath: directory + "/" + $0)
        }
        guard isLeftOver else { return nil }
        return "舊版的索引還在 \(ResultText.singleLine(directory))。ltm 已經不用它了；裡面有對話文字，可以刪除。"
    }
}
