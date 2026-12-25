import Foundation
import LTMTestSupport
import Testing

private let hooks: URL = {
    var directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    while !FileManager.default.fileExists(atPath: directory.appendingPathComponent("Package.swift").path) {
        directory.deleteLastPathComponent()
    }
    return directory.appendingPathComponent("plugin/hooks")
}()

/// 在隔離的暫存目錄裡跑 hook。
private final class Hook {
    private let holder: SyntheticCorpus
    init() throws { holder = try SyntheticCorpus() }
    var root: URL { holder.root }

    func run(_ prompt: String, session: String = "s1", script: String = "ltm-recall-reminder.sh", adding extra: [String: String] = [:]) throws -> LTMProcess.Result {
        try run(raw: SyntheticCorpus.line(["prompt": prompt, "session_id": session, "cwd": "/", "source": "resume"]), script: script, adding: extra)
    }

    func run(raw input: String, script: String = "ltm-recall-reminder.sh", adding extra: [String: String] = [:]) throws -> LTMProcess.Result {
        // 兩個 hook 可能去找 `ltm` 的地方都放一支會留下痕跡的替身：hook 不該執行它。
        let bin = root.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let stub = bin.appendingPathComponent("ltm")
        try Data("#!/bin/sh\ntouch \"\(root.path)/ltm-was-run\"\n".utf8).write(to: stub)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stub.path)
        let environment = ["PATH": "\(bin.path):/usr/bin:/bin", "HOME": root.path, "TMPDIR": root.path].merging(extra) { $1 }
        let result = try LTMProcess.run(
            [], environment: environment, input: input, directory: root, executable: hooks.appendingPathComponent(script))
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("ltm-was-run").path), "hook 執行了 ltm")
        return result
    }
}

private func isReminder(_ result: LTMProcess.Result) -> Bool {
    result.code == 0 && result.out.contains("ltm_query") && result.out.filter { $0 == "\n" }.count == 1
}

private func isSilent(_ result: LTMProcess.Result) -> Bool { result.code == 0 && result.out.isEmpty }

// spectra-scenario: proactive-recall-hook / A cue produces the reminder / Which prompts are reminded
@Test("提到過去才提醒，一行；別的 hook 注入的文字與 Claude Code 自己產生的 prompt 不算", arguments: [
    (nil, "上次那個 flock 的決定是什麼", true),
    (nil, "What did we decide last time?", true),
    (nil, "Last time we picked sqlite, why?", true),
    (nil, "REMEMBER the flock decision?", true),
    (nil, "幫我改這個函式", false),
    (nil, "Stop hook feedback:\n上次說過", false),
    (nil, "<command-name>上次</command-name>", false),
    (nil, "<system-reminder>earlier</system-reminder> 改這個", false),
    (nil, "<system-reminder>x</system-reminder> 上次那個", true),
    ("off", "上次那個 flock 的決定是什麼", false),
    ("always", "幫我改這個函式", false),
    ("always", "上次那個", true),
])
func remindsWhenAPromptRefersToThePast(mode: String?, prompt: String, reminds: Bool) throws {
    let hook = try Hook()
    let result = try hook.run(prompt, adding: mode.map { ["LTM_RECALL_MODE": $0] } ?? [:])
    #expect(reminds ? isReminder(result) : isSilent(result), "\(result)")
    #expect(result.err.isEmpty == (mode != "always"), "\(result.err)")
}

@Test("不認得的模式每個 session 只說一次")
func namesAnUnknownModeOncePerSession() throws {
    let hook = try Hook()
    let lines = try ["a", "a", "b"].map { try hook.run("改", session: $0, adding: ["LTM_RECALL_MODE": "always"]).err }
    #expect(lines[0].contains("always") && lines[1].isEmpty && lines[2].contains("always"))
}

// spectra-scenario: proactive-recall-hook / A missing interpreter still reminds / No python3
@Test("沒有 python3、或輸入解析不了：由第一段比對決定")
func remindsWithoutPython() throws {
    let hook = try Hook()
    let bin = hook.root.appendingPathComponent("bin")
    try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
    for tool in ["bash", "cat", "date", "dirname", "grep", "mkdir", "sed"] {
        let source = ["/bin", "/usr/bin"].map { "\($0)/\(tool)" }.first { FileManager.default.isExecutableFile(atPath: $0) }
        try FileManager.default.createSymbolicLink(atPath: bin.appendingPathComponent(tool).path, withDestinationPath: try #require(source))
    }
    #expect(isReminder(try hook.run("上次那個 flock 的決定是什麼", adding: ["PATH": bin.path])))
    #expect(isSilent(try hook.run("幫我改這個函式", adding: ["PATH": bin.path])))
    #expect(isReminder(try hook.run(raw: "{ 上次 壞掉的輸入")))
}

@Test("專案目錄裡的 json.py 不會被載入")
func ignoresModulesInTheProjectDirectory() throws {
    let hook = try Hook()
    let planted = hook.root.appendingPathComponent("planted")
    try Data("open('\(planted.path)', 'w').close()\nraise SystemExit(1)\n".utf8).write(to: hook.root.appendingPathComponent("json.py"))
    #expect(isReminder(try hook.run("上次那個")))
    #expect(!FileManager.default.fileExists(atPath: planted.path))
}

// spectra-scenario: proactive-recall-hook / Stats never contain prompt text / Three labels
@Test("統計檔只有時間與封閉集合的標籤")
func recordsLabelsOnly() throws {
    let hook = try Hook()
    let stats = hook.root.appendingPathComponent("stats")
    for prompt in ["上次那個決定", "幫我改", "Stop hook feedback:\n上次"] {
        _ = try hook.run(prompt, adding: ["LTM_RECALL_STATS_FILE": stats.path])
    }
    _ = try hook.run("上次", adding: ["LTM_RECALL_STATS_FILE": stats.path, "LTM_RECALL_MODE": "off"])
    let lines = try String(contentsOf: stats, encoding: .utf8).split(separator: "\n").map { $0.split(separator: " ") }
    #expect(lines.map { $0.last.map(String.init) } == ["hit", "miss", "synthetic", "off"])
    #expect(lines.allSatisfy { $0.count == 2 && Int($0[0]) != nil })
}

// spectra-scenario: proactive-recall-hook / Custom cue file overrides the shipped one / One custom cue
@Test("自訂的線索表取代內附的")
func usesACustomCueFile() throws {
    let hook = try Hook()
    let cues = hook.root.appendingPathComponent("cues.txt")
    try Data("# 註解 上次\n\ndeploy\n".utf8).write(to: cues)
    #expect(isReminder(try hook.run("deploy 那件事", adding: ["LTM_RECALL_CUES": cues.path])))
    #expect(isSilent(try hook.run("上次那件事", adding: ["LTM_RECALL_CUES": cues.path])))
    try Data("# 只有註解\n".utf8).write(to: cues)
    #expect(isSilent(try hook.run("上次那件事", adding: ["LTM_RECALL_CUES": cues.path])))
}

// spectra-scenario: proactive-recall-hook / Unreadable cue file fails closed / A path that does not exist
@Test("線索表讀不到或不是一般檔案：不提醒，stderr 指名路徑一次，不卡住")
func failsClosedWithoutACueFile() throws {
    let hook = try Hook()
    let fifo = hook.root.appendingPathComponent("fifo")
    #expect(mkfifo(fifo.path, 0o600) == 0)
    for path in ["/nonexistent/cues.txt", fifo.path] {
        let result = try hook.run("上次那件事", adding: ["LTM_RECALL_CUES": path])
        #expect(isSilent(result) && result.err.components(separatedBy: path).count == 2)
    }
}

@Test("內附的線索表說明自己會漏、漏的代價、不能用錨點；每一條都是合法的 ERE 而且沒有錨點")
func theShippedCueFileDocumentsItself() throws {
    let text = try String(contentsOf: hooks.appendingPathComponent("recall-cues.txt"), encoding: .utf8)
    let lines = text.split(separator: "\n").map(String.init)
    let header = lines.filter { $0.hasPrefix("#") }.joined()
    #expect(header.contains("列舉") && header.contains("會漏") && header.contains("不會被提醒") && header.contains("不要用 ^ 或 $"))
    let hook = try Hook()
    for cue in lines.filter({ !$0.hasPrefix("#") }) {
        #expect(!cue.contains("^") && !cue.contains("$"))
        #expect(isReminder(try hook.run("x \(cue) y")), "\(cue)")
    }
}

// spectra-scenario: proactive-recall-hook / Resume also reminds / Every source
@Test("session 開始時印一行，任何 source 都一樣")
func sessionStartNamesTheTool() throws {
    let hook = try Hook()
    for source in ["startup", "resume", "clear", "compact"] {
        #expect(isReminder(try hook.run(raw: SyntheticCorpus.line(["source": source]), script: "ltm-session-start.sh")))
    }
}

@Test("提醒關掉時，開場那一句不說之後會再提醒")
func theOpeningLineMatchesTheMode() throws {
    let hook = try Hook()
    let on = try hook.run("", script: "ltm-session-start.sh")
    let off = try hook.run("", script: "ltm-session-start.sh", adding: ["LTM_RECALL_MODE": "off"])
    #expect(isReminder(on) && on.out.contains("再提醒"))
    #expect(isReminder(off) && !off.out.contains("再提醒"))
}
