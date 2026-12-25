import Foundation
import LTMSearch

// 量直接搜尋的耗時與記憶體（#91）。
//
// 查詢從 stdin 讀，一行一個。**只印數字**：查詢文字、project 名、路徑與命中的內容都不印，所以輸出可以放進公開的
// 量測紀錄。查詢不從 argv 收，因為 argv 會被 `ps` 看到，而且會隨呼叫它的指令進到對話紀錄裡。
//
// 用法：measure-search <project 名|--all> [--subagents] [--max-seconds N] [--runs N] < 查詢檔
//       measure-search --escapes          數語料裡把中文寫成 \uXXXX 的行（直接搜尋找不到那種寫法）
//
// 每一列：第幾個查詢、詞數、第幾次、牆鐘秒數、CPU 秒數、搜了幾個檔與多少 GB、解析了幾行、命中幾筆、剩幾個檔、記憶體。
// 記憶體是整個行程到那時為止的 physical footprint 峰值，所以只會變大；要單看一種情形就分開跑。

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("✗ \(message)\n".utf8))
    exit(2)
}

func cpuSeconds() -> Double {
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    func seconds(_ time: timeval) -> Double { Double(time.tv_sec) + Double(time.tv_usec) / 1e6 }
    return seconds(usage.ru_utime) + seconds(usage.ru_stime)
}

func peakFootprintMB() -> Double {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let result = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
        }
    }
    return result == KERN_SUCCESS ? Double(info.ledger_phys_footprint_peak) / 1e6 : -1
}

func value(_ name: String, in arguments: [String]) -> Int? {
    guard let index = arguments.firstIndex(of: name) else { return nil }
    guard arguments.indices.contains(index + 1), let number = Int(arguments[index + 1]), number > 0 else {
        fail("\(name) 要接一個正整數")
    }
    return number
}

let arguments = Array(CommandLine.arguments.dropFirst())
guard let target = arguments.first else { fail("缺少 project 名或 --all") }
let root = URL(
    fileURLWithPath: ProcessInfo.processInfo.environment["LTM_CORPUS_ROOT"]
        ?? NSHomeDirectory() + "/.claude/projects")
let search = TranscriptSearch(corpusRoot: root)

if target == "--escapes" {
    let report = try search.countEscapedHanLines()
    print("檔案 \(report.files)　\(String(format: "%.2f", Double(report.bytes) / 1e9)) GB　含 \\u4e00–\\u9fff 跳脫的行 \(report.lines)")
    exit(0)
}

let scope: SearchScope = target == "--all" ? .allProjects : .project(target)
var queries: [SearchQuery] = []
while let line = readLine() {
    if line.allSatisfy(\.isWhitespace) { continue }
    guard let query = try? SearchQuery(parsing: line) else { fail("第 \(queries.count + 1) 個查詢不能用") }
    queries.append(query)
}
guard !queries.isEmpty else { fail("stdin 沒有查詢") }

for (number, query) in queries.enumerated() {
    for run in 1...(value("--runs", in: arguments) ?? 1) {
        var request = SearchRequest(query: query, scope: scope, limit: 10)
        request.includeSubagents = arguments.contains("--subagents")
        request.timeLimit = value("--max-seconds", in: arguments).map(TimeInterval.init)
        let cpu = cpuSeconds()
        let start = Date()
        let outcome = try search.run(request)
        let wall = Date().timeIntervalSince(start)
        print(
            "#\(number + 1) 詞 \(query.terms.count) 第 \(run) 次",
            String(format: "牆鐘 %.2f s　CPU %.2f s", wall, cpuSeconds() - cpu),
            "檔 \(outcome.coverage.searched.files)",
            String(format: "%.2f GB", Double(outcome.coverage.searched.bytes) / 1e9),
            "解析 \(outcome.parsedLines) 行", "命中 \(outcome.turns.count)", "剩 \(outcome.coverage.cut?.remaining.files ?? 0) 檔",
            String(format: "峰值 %.0f MB", peakFootprintMB()), separator: "　")
    }
}
