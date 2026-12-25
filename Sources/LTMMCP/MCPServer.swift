import Foundation

/// 收訊息、依序執行工具、把回應寫出去。
///
/// 讀訊息與執行工具在不同的執行緒：工具在跑的時候還要收得到「取消」（#78）。工具一次只跑一個，一次搜尋本來就會
/// 用滿所有核心。
public final class MCPServer: @unchecked Sendable {
    private let tools: [MCPTool]
    private let name: String
    private let version: String
    private let respond: @Sendable (Data) -> Void
    private let calls = DispatchQueue(label: "ltm.mcp.calls", qos: .userInitiated, autoreleaseFrequency: .workItem)
    private let lock = NSLock()
    /// 收到但還沒回應的呼叫。
    private var pending: [String: Cancellation] = [:]

    /// - Parameter respond: 把一則完整的回應（不含換行）送出去。一次只會有一個執行緒在呼叫它。
    public init(tools: [MCPTool], name: String, version: String, respond: @escaping @Sendable (Data) -> Void) {
        self.tools = tools
        self.name = name
        self.version = version
        self.respond = respond
    }

    /// 處理一行輸入。工具呼叫只排進去就回來。
    public func receive(_ line: Data) {
        let message = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any]
        switch message?["method"] as? String {
        case "notifications/cancelled":
            let id = (message?["params"] as? [String: Any])?["requestId"]
            if let key = Self.key(id) { cancellation(for: key)?.cancel() }
        case "tools/call":
            guard let key = Self.key(message?["id"]) else { return }
            let cancellation = Cancellation()
            locked { pending[key] = cancellation }
            calls.async { [self] in
                defer { locked { if pending[key] === cancellation { pending[key] = nil } } }
                guard !cancellation.isCancelled else { return }
                let response = MCPProtocol.respond(
                    to: line, tools: tools, serverName: name, serverVersion: version,
                    isCancelled: { cancellation.isCancelled })
                // 取消之後不回應：client 已經不等了，多一則回應是協定違規。
                if let response, !cancellation.isCancelled { send(response) }
            }
        default:
            if let response = MCPProtocol.respond(to: line, tools: tools, serverName: name, serverVersion: version) {
                send(response)
            }
        }
    }

    /// 等已經收到的呼叫都回應完。輸入結束之後呼叫。
    public func finish() { calls.sync {} }

    private func send(_ response: Data) { locked { respond(response) } }

    private func cancellation(for key: String) -> Cancellation? { locked { pending[key] } }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    /// JSON-RPC 的 id 可以是字串或數字，兩者是不同的 id。
    private static func key(_ id: Any?) -> String? {
        if let text = id as? String { return "s\(text)" }
        if let number = id as? NSNumber { return "n\(number)" }
        return nil
    }
}

/// 一次呼叫的取消旗標。
private final class Cancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    func cancel() {
        lock.lock()
        flag = true
        lock.unlock()
    }
    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return flag
    }
}
