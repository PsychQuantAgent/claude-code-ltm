import Foundation

/// 要搜哪些 project。
public enum SearchScope: Sendable, Equatable {
    /// 語料根底下的一個目錄名。
    case project(String)
    case allProjects
}

/// 檔案系統裡的同一個檔，不論從哪個路徑看到。
struct FileIdentity: Sendable, Hashable {
    let device: Int32
    let inode: UInt64
}

/// 語料裡的一個對話檔。
struct TranscriptFile: Sendable, Equatable {
    let project: String
    /// 相對於語料根的路徑。
    let key: String
    let path: String
    let size: Int
    let modified: Date
    let identity: FileIdentity

    /// Claude Code 把 subagent 的對話存在名為 `subagents` 的目錄底下。
    var isSubagent: Bool { key.split(separator: "/").dropFirst().dropLast().contains("subagents") }

    /// 這個檔屬於哪個 session：`P/S.jsonl` 與 `P/S/…` 都是 S。
    var sessionName: String {
        let parts = key.split(separator: "/")
        guard parts.count > 1 else { return key }
        if parts.count > 2 { return String(parts[1]) }
        return parts[1].hasSuffix(".jsonl") ? String(parts[1].dropLast(6)) : String(parts[1])
    }
}

/// 一次列舉的結果。
struct TranscriptListing: Sendable {
    /// 範圍內 project 的全部對話檔（含 subagent 的），依修改時間新到舊；同時的依路徑。
    var files: [TranscriptFile] = []
    /// 範圍外的 project 有幾個。
    var otherProjects = 0
    /// 有東西列不出來的 project。它們的檔案清單不完整，不能當成「沒有」。
    var unreadableProjects: [String] = []
}

public enum CorpusError: Error, Sendable, Equatable, CustomStringConvertible {
    case rootUnreadable(path: String)
    case projectNotFound(String)

    public var description: String {
        switch self {
        case .rootUnreadable(let path):
            return "讀不到對話紀錄的目錄：\(path)"
        case .projectNotFound(let name):
            return "對話紀錄裡沒有這個 project：\(name)"
        }
    }
}

/// 列舉對話檔。
///
/// 直接用 `readdir` 與 `fts`，不用 `FileManager`：project 目錄可以有上萬個，為每一個建 URL、查屬性的成本每次查詢
/// 都要付；而且 `FileManager` 對同一個目錄會給出 `/var/…` 與 `/private/var/…` 兩種寫法，算相對路徑會落空。
struct TranscriptFiles: Sendable {
    let corpusRoot: URL

    /// 語料根底下的 project 目錄名，順序不定。
    func projects() throws -> [String] {
        // 根列不出來要拋錯：把它當成空的，等於宣稱「什麼都沒說過」。
        guard let directory = opendir(corpusRoot.path) else { throw CorpusError.rootUnreadable(path: corpusRoot.path) }
        defer { closedir(directory) }
        var names: [String] = []
        errno = 0
        while let entry = readdir(directory) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) { String(cString: $0) }
            }
            if !name.hasPrefix("."), isDirectory(entry.pointee.d_type, named: name) { names.append(name) }
            errno = 0
        }
        // `readdir` 失敗與列完都回 nil，只有 errno 分得出來。
        guard errno == 0 else { throw CorpusError.rootUnreadable(path: corpusRoot.path) }
        return names
    }

    /// 搬到別處再連回來的 project 也算，所以符號連結要看它指到什麼。連不到的也列進來：之後列舉它會失敗，而那要說
    /// 出來，不能當成沒有這個 project。
    private func isDirectory(_ type: UInt8, named name: String) -> Bool {
        guard type == DT_LNK || type == DT_UNKNOWN else { return type == DT_DIR }
        var info = stat()
        guard stat(corpusRoot.path + "/" + name, &info) == 0 else { return type == DT_LNK }
        return info.st_mode & S_IFMT == S_IFDIR
    }

    func list(_ scope: SearchScope) throws -> TranscriptListing {
        let all = try projects()
        let wanted: [String]
        switch scope {
        case .allProjects: wanted = all
        case .project(let name):
            // 名字必須是列出來的其中一個。直接拼路徑的話，`../..` 會讀到語料以外的地方。
            guard all.contains(name) else { throw CorpusError.projectNotFound(name) }
            wanted = [name]
        }
        let slots = Slots<(files: [TranscriptFile], complete: Bool)>(count: wanted.count)
        DispatchQueue.concurrentPerform(iterations: wanted.count) { i in slots.set(i, walk(wanted[i])) }
        var listing = TranscriptListing(otherProjects: all.count - wanted.count)
        for (name, walked) in zip(wanted, slots.values) {
            listing.files += walked?.files ?? []
            if walked?.complete != true { listing.unreadableProjects.append(name) }
        }
        listing.unreadableProjects.sort()
        listing.files.sort {
            $0.modified != $1.modified ? $0.modified > $1.modified : $0.key.utf8.lexicographicallyPrecedes($1.key.utf8)
        }
        return listing
    }

    private func walk(_ project: String) -> (files: [TranscriptFile], complete: Bool) {
        let root = corpusRoot.path + "/" + project
        guard let start = strdup(root) else { return ([], false) }
        defer { free(start) }
        var roots: [UnsafeMutablePointer<CChar>?] = [start, nil]
        guard let tree = fts_open(&roots, FTS_PHYSICAL | FTS_COMFOLLOW | FTS_NOCHDIR, nil) else { return ([], false) }
        defer { fts_close(tree) }
        var files: [TranscriptFile] = []
        var complete = true
        errno = 0
        while let entry = fts_read(tree) {
            defer { errno = 0 }
            let kind = Int32(entry.pointee.fts_info)
            switch kind {
            case FTS_DNR, FTS_ERR, FTS_NS:
                // 列不出來不等於沒有東西（#26）。
                complete = false
            case FTS_D where entry.pointee.fts_level > 0 && Self.firstByte(ofNameIn: entry) == UInt8(ascii: "."):
                fts_set(tree, entry, FTS_SKIP)
            case FTS_F, FTS_SL, FTS_SLNONE:
                guard entry.pointee.fts_level > 0 else {
                    // project 本身是一個連不到的連結。
                    complete = false
                    continue
                }
                let path = String(cString: entry.pointee.fts_path)
                guard Self.firstByte(ofNameIn: entry) != UInt8(ascii: ".") else { continue }
                // `memory` 是 Claude Code 放筆記的資料夾，不是對話；worktree 之間會用連結共用它。
                if kind == FTS_SL, path.hasSuffix("/memory") { continue }
                let isTranscript = path.hasSuffix(".jsonl")
                guard isTranscript || kind != FTS_F else { continue }
                var info = stat()
                // 跟著符號連結走一次。指不到東西的、指到資料夾的（不跟，可能繞成一圈）都可能藏著對話，所以要說出來。
                guard stat(path, &info) == 0, info.st_mode & S_IFMT != S_IFDIR else {
                    complete = false
                    continue
                }
                // 只讀一般檔案：打開一個沒有寫端的 fifo 會永遠停在那裡。
                guard isTranscript, info.st_mode & S_IFMT == S_IFREG else { continue }
                files.append(
                    TranscriptFile(
                        project: project, key: project + path.dropFirst(root.count), path: path, size: Int(info.st_size),
                        modified: Date(
                            timeIntervalSince1970: Double(info.st_mtimespec.tv_sec)
                                + Double(info.st_mtimespec.tv_nsec) / 1e9),
                        identity: FileIdentity(device: info.st_dev, inode: info.st_ino)))
            default: continue
            }
        }
        // `fts_read` 失敗與走完也都回 nil。
        if errno != 0 { complete = false }
        return (files, complete)
    }

    private static func firstByte(ofNameIn entry: UnsafeMutablePointer<FTSENT>) -> UInt8 {
        // `fts_name` 在 C 裡是長度可變的結尾陣列，Swift 看到的是第一個元素。
        UInt8(bitPattern: withUnsafePointer(to: &entry.pointee.fts_name) {
            $0.withMemoryRebound(to: CChar.self, capacity: 1) { $0.pointee }
        })
    }
}

/// 平行工作各寫各的格子。
final class Slots<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [Value?]
    init(count: Int) { storage = Array(repeating: nil, count: count) }
    func set(_ index: Int, _ value: Value) {
        lock.lock()
        defer { lock.unlock() }
        storage[index] = value
    }
    var values: [Value?] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}
