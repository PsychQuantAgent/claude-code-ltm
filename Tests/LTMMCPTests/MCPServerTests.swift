import Foundation
import Testing

@testable import LTMMCP

/// 收集 server 寫出來的回應。
private final class Outbox: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [Data] = []
    func add(_ data: Data) {
        lock.lock()
        lines.append(data)
        lock.unlock()
    }
    /// 回應的 id，依寫出的順序。
    var ids: [String] {
        lock.lock()
        defer { lock.unlock() }
        return lines.map { data in
            let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            return object?["id"].map { "\($0)" } ?? "?"
        }
    }
}

private func message(_ object: [String: Any]) -> Data { try! JSONSerialization.data(withJSONObject: object) }

private func call(_ id: Any, _ tool: String) -> Data {
    message(["jsonrpc": "2.0", "id": id, "method": "tools/call", "params": ["name": tool, "arguments": [:] as [String: Any]]])
}

private func cancel(_ id: Any) -> Data {
    message(["jsonrpc": "2.0", "method": "notifications/cancelled", "params": ["requestId": id]])
}

private func server(started: DispatchSemaphore = .init(value: 0), _ outbox: Outbox) -> MCPServer {
    let untilCancelled = MCPTool(name: "wait", description: "", inputSchema: [:]) { call in
        started.signal()
        // 上限只是不讓壞掉的實作卡住整個測試。
        for _ in 0..<2_000 where !call.isCancelled() { usleep(5_000) }
        return "stopped"
    }
    let quick = MCPTool(name: "quick", description: "", inputSchema: [:]) { _ in
        usleep(100_000)
        return "done"
    }
    return MCPServer(tools: [untilCancelled, quick], name: "t", version: "0") { outbox.add($0) }
}

// spectra-scenario: mcp-query-tool / A cancelled call is silent / Cancel, then ask again
@Test("取消跑到一半的呼叫：它不回應，之後的照常")
func aCancelledCallIsSilent() {
    let outbox = Outbox()
    let started = DispatchSemaphore(value: 0)
    let server = server(started: started, outbox)
    server.receive(call(1, "wait"))
    #expect(started.wait(timeout: .now() + 10) == .success)
    server.receive(cancel(1))
    server.receive(call(2, "quick"))
    server.finish()
    #expect(outbox.ids == ["2"])
}

@Test("還在排隊的呼叫也能取消，而且不會被執行；id 1 與 \"1\" 是不同的呼叫")
func aWaitingCallCanBeCancelled() {
    let outbox = Outbox()
    let started = DispatchSemaphore(value: 0)
    let server = server(started: started, outbox)
    server.receive(call(1, "wait"))
    server.receive(call(2, "wait"))
    server.receive(call("1", "quick"))
    server.receive(cancel(2))
    server.receive(cancel(99))
    #expect(started.wait(timeout: .now() + 10) == .success)
    server.receive(cancel(1))
    server.finish()
    #expect(outbox.ids == ["1"])
    #expect(started.wait(timeout: .now()) == .timedOut, "取消的那一個不該開始跑")
}

@Test("輸入結束時，已收到的呼叫都先回應完；工具在跑的時候其他方法照常回應")
func finishAnswersWhatWasReceived() {
    let outbox = Outbox()
    let server = server(outbox)
    server.receive(call(1, "quick"))
    server.receive(call(2, "quick"))
    server.receive(message(["jsonrpc": "2.0", "id": 3, "method": "tools/list"]))
    server.receive(Data("{ 壞掉".utf8))
    server.finish()
    #expect(outbox.ids.filter { ["1", "2"].contains($0) } == ["1", "2"])
    #expect(outbox.ids.first == "3" && outbox.ids.count == 4)
}
