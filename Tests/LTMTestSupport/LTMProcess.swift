import Foundation

/// 執行這次建置出來的 `ltm`。
///
/// CLI 的行為測試走真的執行檔：要驗的正是 adapter 這一層（旗標、範圍、結束碼、輸出格式），直接呼叫 facade 會把它
/// 整個跳過。
public struct LTMProcess {
    public struct Result {
        public let code: Int32
        public let out: String
        public let err: String
    }

    public struct NotBuilt: Error {}

    /// 與測試 bundle 同一次建置的執行檔。
    ///
    /// 由 bundle 自己的位置往上找，不從 repo 根猜 `.build/debug`：建置目錄可以換（`--scratch-path`），猜的那一個
    /// 可能是很久以前建的，測試就會安靜地驗到舊程式。
    public static func executable() throws -> URL {
        var info = Dl_info()
        guard dladdr(#dsohandle, &info) != 0, let name = info.dli_fname else { throw NotBuilt() }
        var directory = URL(fileURLWithPath: String(cString: name)).deletingLastPathComponent()
        for _ in 0..<5 {
            let candidate = directory.appendingPathComponent("ltm")
            if FileManager.default.isExecutableFile(atPath: candidate.path) { return candidate }
            directory.deleteLastPathComponent()
        }
        throw NotBuilt()
    }

    /// - Parameter environment: **整份**環境，不繼承測試行程的：漏掉隔離的變數時會讀到真實的 `~/.claude`。
    public static func run(
        _ arguments: [String], environment: [String: String], input: String? = nil, directory: URL? = nil,
        executable binary: URL? = nil
    ) throws -> Result {
        let process = Process()
        process.executableURL = try binary ?? executable()
        process.arguments = arguments
        process.environment = environment
        process.currentDirectoryURL = directory
        let (stdin, stdout, stderr) = (Pipe(), Pipe(), Pipe())
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stderr
        try process.run()
        // 子行程可能沒讀完輸入就結束；那時寫入要得到錯誤，不是 SIGPIPE 殺掉整個測試行程（#57）。
        _ = fcntl(stdin.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        if let input { try? stdin.fileHandleForWriting.write(contentsOf: Data(input.utf8)) }
        try? stdin.fileHandleForWriting.close()
        // 兩條管線要同時讀：先讀完一條的話，另一條寫滿就互相等待。
        let errorText = Reader(stderr)
        let output = stdout.fileHandleForReading.readDataToEndOfFile()
        let error = errorText.finish()
        process.waitUntilExit()
        return Result(
            code: process.terminationStatus, out: String(decoding: output, as: UTF8.self),
            err: String(decoding: error, as: UTF8.self))
    }

    private final class Reader: @unchecked Sendable {
        private let done = DispatchSemaphore(value: 0)
        private var data = Data()
        init(_ pipe: Pipe) {
            let handle = pipe.fileHandleForReading
            Thread.detachNewThread { [self] in
                data = handle.readDataToEndOfFile()
                done.signal()
            }
        }
        func finish() -> Data {
            done.wait()
            return data
        }
    }
}

/// 一個隔離的家目錄與合成語料，給執行檔的測試用。
public struct LTMWorkspace {
    public let corpus: SyntheticCorpus
    /// 裝著家目錄與工作目錄的臨時目錄，與語料同一個生命週期。
    private let holder: SyntheticCorpus

    public init() throws {
        corpus = try SyntheticCorpus()
        holder = try SyntheticCorpus()
        for name in ["home", "work"] {
            try FileManager.default.createDirectory(
                at: holder.root.appendingPathComponent(name), withIntermediateDirectories: true)
        }
    }

    public var home: URL { holder.root.appendingPathComponent("home") }
    /// 一個在語料裡沒有對應 project 的工作目錄。
    public var directory: URL { holder.root.appendingPathComponent("work") }
    public var eventsFile: URL { home.appendingPathComponent(".claude-ltm/memory/events.jsonl") }

    public var environment: [String: String] {
        [
            // `NSHomeDirectory()` 不看 `HOME`，看的是 `CFFIXED_USER_HOME`。少了它，沒指名位置的東西會落到使用者真實的
            // `~/.claude-ltm`，而測試照樣是綠的（2026-12-25 發生過：測試寫進了真實的記憶層目錄）。
            "HOME": home.path, "CFFIXED_USER_HOME": home.path,
            "PATH": "/usr/bin:/bin", "LTM_CORPUS_ROOT": corpus.root.path,
            // 一把真的密鑰，只是來源不同：不注入的話會去問鑰匙圈，而測試的子行程沒有登入的鑰匙圈（#12）。
            "LTM_ANCHOR_KEY": String(repeating: "2a", count: 32),
        ]
    }

    public func run(_ arguments: [String], adding extra: [String: String] = [:], input: String? = nil) throws
        -> LTMProcess.Result
    {
        try LTMProcess.run(
            arguments, environment: environment.merging(extra) { $1 }, input: input, directory: directory)
    }
}
