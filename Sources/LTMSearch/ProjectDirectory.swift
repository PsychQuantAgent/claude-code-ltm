import Foundation

/// 工作目錄 → 它在語料裡的 project 目錄名。
///
/// 把每個不是 ASCII 英數的字元換成 `-`；超過 200 個字元的，Claude Code 會截到 200 再接一段雜湊。這條規則是觀察來的，
/// 不是契約，所以產生候選之後要確認目錄真的存在：猜錯時「查不到東西」與「查錯專案」都不會有錯誤訊息。
public enum ProjectDirectory {
    static let maximumLength = 200

    public static func name(forWorkingDirectory cwd: String, corpusRoot: URL) -> String? {
        let files = TranscriptFiles(corpusRoot: corpusRoot)
        guard let projects = try? files.projects() else { return nil }
        let name = String(decoding: cwd.utf16.map(dashed), as: UTF8.self)
        guard name.count > maximumLength else {
            if projects.contains(name) { return name }
            // 資料夾改過大小寫：macOS 的檔案系統不分，目錄名沿用第一次的寫法。
            var info = stat()
            guard stat(corpusRoot.path + "/" + name, &info) == 0 else { return nil }
            return projects.first { $0.caseInsensitiveCompare(name) == .orderedSame }
        }
        // 雜湊的算法不知道，而前 200 個字元相同的可以是別的專案，所以看對話檔裡記的工作目錄是不是這一個。
        let prefix = name.prefix(maximumLength) + "-"
        return projects.first { $0.hasPrefix(prefix) && records(cwd, in: $0, files) }
    }

    /// 只看最近幾個檔的開頭：每一則紀錄都帶 `cwd`，不必讀完。
    private static func records(_ cwd: String, in project: String, _ files: TranscriptFiles) -> Bool {
        let path = String(decoding: SearchTerm.jsonBytes(of: cwd).map(\.byte), as: UTF8.self)
        let needle = ByteNeedle("\"cwd\":\"\(path)\"".utf8.map { ($0, false) })
        return ((try? files.list(.project(project)).files) ?? []).prefix(20).contains { file in
            guard let head = LineScanner.readLine(
                path: file.path, at: LineLocation(file: 0, offset: 0, length: min(file.size, 1 << 20)))
            else { return false }
            return head.withUnsafeBytes { raw in
                raw.bindMemory(to: UInt8.self).baseAddress.map { needle.firstOccurrence(in: $0, from: 0, to: raw.count) != nil } ?? false
            }
        }
    }

    private static func dashed(_ unit: UInt16) -> UInt8 {
        switch unit {
        case 0x30...0x39, 0x41...0x5A, 0x61...0x7A: UInt8(unit)
        default: UInt8(ascii: "-")
        }
    }
}
