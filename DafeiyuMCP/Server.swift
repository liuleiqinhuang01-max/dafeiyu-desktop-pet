import Foundation
import Darwin

/// One MCP session per process. Only validated requests with a JSON-RPC ID
/// can reach the local command interface. Host metadata stays in this process.
@main
private struct DafeiyuServer {
    private typealias Object = [String: Any]
    private static let versions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
    private static let lineLimit = PetCommand.requestLimit
    private static let statusURI = "dafeiyu://pet/status"
    private let session = Session()
    private var version: String?
    private var ready = false

    private static func error(_ id: Any, _ code: Int, _ message: String) -> Object {
        ["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]]
    }

    private static func result(_ id: Any, _ body: Object) -> Object {
        ["jsonrpc": "2.0", "id": id, "result": body]
    }

    private static func validID(_ value: Any) -> Bool {
        if value is String { return true }
        guard let n = value as? NSNumber else { return false }
        return CFGetTypeID(n) != CFBooleanGetTypeID() && n.doubleValue.isFinite
    }

    private static func text(_ reply: Object) -> String? {
        guard JSONSerialization.isValidJSONObject(reply),
              let data = try? JSONSerialization.data(withJSONObject: reply, options: [.sortedKeys, .withoutEscapingSlashes])
        else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    private static func toolResponse(_ id: Any, _ reply: Object, version: String) -> Object {
        guard let body = text(reply) else { return error(id, -32603, "Invalid local reply") }
        var response: Object = [
            "content": [["type": "text", "text": body]],
            "isError": reply["ok"] as? Bool != true
        ]
        if version == "2025-06-18" || version == "2025-11-25" {
            response["structuredContent"] = reply
        }
        return result(id, response)
    }

    /// A single lock orders stdout lines with cancellation and unsubscribe.
    /// Reads from the pet always take place outside the lock. There is one
    /// subscription worker and at most two explicit waits per Host.
    private final class Session {
        private let lock = NSLock()
        private let watcher = DispatchQueue(label: "local.tide.mcp.status")
        private var subscription: UUID?
        private var waits = [AnyHashable: Bool]() // active, or false until cancelled IPC unwinds

        private func write(_ message: Object) {
            do {
                var data = try JSONSerialization.data(withJSONObject: message, options: .withoutEscapingSlashes)
                data.append(0x0a)
                try FileHandle.standardOutput.write(contentsOf: data)
            } catch { exit(0) } // Host closed the transport.
        }

        func send(_ message: Object) {
            lock.withLock { write(message) }
        }

        func close() {
            lock.withLock {
                subscription = nil
                waits.removeAll()
            }
        }

        func cancel(_ id: Any) {
            guard let key = id as? AnyHashable else { return }
            lock.withLock {
                if waits[key] != nil { waits[key] = false }
            }
        }

        func pending(_ id: Any) -> Bool {
            guard let key = id as? AnyHashable else { return false }
            return lock.withLock { waits[key] != nil }
        }

        func wait(_ id: Any, arguments: Object, version: String) -> Object? {
            let command: PetCommand
            do { command = try PetCommand(name: "wait_for_status", arguments: arguments) }
            catch let failure as PetCommand.Failure {
                return toolResponse(id, failure.response(), version: version)
            } catch { return DafeiyuServer.error(id, -32602, "Invalid params") }

            guard let key = id as? AnyHashable else { return error(id, -32600, "Invalid request ID") }
            let accepted = lock.withLock {
                guard waits.count < 2 else { return false }
                waits[key] = true
                return true
            }
            if !accepted {
                let busy = PetCommand.Failure(command.id, "busy", "本连接已有两次状态等待，请等待其中一次返回。")
                return toolResponse(id, busy.response(), version: version)
            }
            DispatchQueue.global(qos: .userInitiated).async { [self] in
                guard let key = id as? AnyHashable else { return }
                let reply = PetIPC.call(name: command.name, arguments: command.arguments, cancelled: { [self] in
                    lock.withLock { waits[key] != true }
                })
                let message = toolResponse(id, reply, version: version)
                lock.withLock {
                    if waits.removeValue(forKey: key) == true { write(message) }
                }
            }
            return nil
        }

        private func token(_ reply: Object) -> String? {
            guard reply["ok"] as? Bool == true,
                  let state = reply["state"] as? Object else { return nil }
            return state["status_token"] as? String
        }

        func subscribe(_ id: Any) {
            if lock.withLock({ subscription != nil }) { send(result(id, [:])); return }
            // Capture the baseline before acknowledging. A change in the gap
            // before the first wait is detected by the pet's status token.
            let baseline = token(PetIPC.call(name: "get_status", arguments: [:]))
            let key = UUID()
            lock.withLock {
                subscription = key
                write(result(id, [:]))
            }
            watch(key, after: baseline)
        }

        func unsubscribe() {
            lock.withLock { subscription = nil }
        }

        private func watch(_ key: UUID, after previous: String?) {
            // Offline probes are bounded. While connected the pet wakes our
            // long wait on changes; a timeout only renews it, without a push.
            let delay: DispatchTimeInterval = previous == nil ? .seconds(1) : .milliseconds(0)
            watcher.asyncAfter(deadline: .now() + delay) { [self] in
                let cancelled = { [self] in lock.withLock { subscription != key } }
                guard !cancelled() else { return }
                let reply: Object
                if let previous {
                    reply = PetIPC.call(name: "wait_for_status",
                                       arguments: ["after": previous, "timeout_ms": 10_000],
                                       cancelled: cancelled)
                } else {
                    reply = PetIPC.call(name: "get_status", arguments: [:])
                }
                let next = token(reply)
                let keepWatching = lock.withLock {
                    guard subscription == key else { return false }
                    if previous != next {
                        write(["jsonrpc": "2.0", "method": "notifications/resources/updated",
                               "params": ["uri": statusURI]])
                    }
                    return true
                }
                if keepWatching { watch(key, after: next) }
            }
        }
    }

    private mutating func dispatch(_ data: Data) -> Object? {
        guard String(data: data, encoding: .utf8) != nil, !data.contains(0),
              let value = try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed) else {
            return Self.error(NSNull(), -32700, "Parse error")
        }
        guard let request = value as? Object,
              request["jsonrpc"] as? String == "2.0",
              let method = request["method"] as? String, !method.isEmpty,
              request.keys.allSatisfy({ ["jsonrpc", "id", "method", "params"].contains($0) }) else {
            return Self.error(NSNull(), -32600, "Invalid Request")
        }
        let params = (request["params"] ?? Object()) as? Object
        guard let id = request["id"] else {
            // Even a notifications-shaped tools/call must never change the pet.
            if method == "notifications/initialized", version != nil, let params,
               params.keys.allSatisfy({ $0 == "_meta" }),
               params["_meta"] == nil || params["_meta"] is Object {
                ready = true
            } else if method == "notifications/cancelled", ready,
                      let target = params?["requestId"], Self.validID(target) {
                session.cancel(target)
            }
            return nil
        }
        guard Self.validID(id) else { return Self.error(NSNull(), -32600, "Invalid request ID") }
        if session.pending(id) { return Self.error(id, -32600, "Duplicate pending request ID") }
        func result(_ body: Object) -> Object { Self.result(id, body) }
        let invalid = Self.error(id, -32602, "Invalid params")
        guard var params, params["_meta"] == nil || params["_meta"] is Object else { return invalid }
        params.removeValue(forKey: "_meta")

        switch method {
        case "initialize":
            guard version == nil else { return Self.error(id, -32600, "Already initialized") }
            guard let requested = params["protocolVersion"] as? String, !requested.isEmpty,
                  params["capabilities"] is Object,
                  let info = params["clientInfo"] as? Object,
                  info["name"] is String, info["version"] is String else { return invalid }
            let negotiated = Self.versions.contains(requested) ? requested : Self.versions[0]
            version = negotiated
            return result([
                "protocolVersion": negotiated,
                "capabilities": ["tools": ["listChanged": false], "resources": ["subscribe": true, "listChanged": false]],
                "serverInfo": ["name": "dafeiyu", "version": "1.6.0"],
                "instructions": "先查询 get_status。speak_text 用本机 Fishy 说话，enqueue_piano 可直接接播 v3 乐谱。要接在当前曲后播放，请用 enqueue_song 或 enqueue_performance。直接点播会替换当前播放。订阅 dafeiyu://pet/status，收到更新后读取资源。仅支持工具的客户端可用 wait_for_status(after=state.status_token) 等待变化。音乐只用已核对内置曲目、用户实际提供且有权本机使用的原谱、出版至少95年且版本可靠的公版原谱或原创练习。不得仅凭歌名猜谱、补写或复刻受保护作品，不抓取外部保护音乐，不公开私谱；缺资料请用户提供原谱。import_score 只收结构化谱面，纯钢琴 v3 用 piano_only，唱谱 v1/2 用 piano_and_voice。用 get_status(query_id=命令 ID) 查看 operation.phase。"
            ])
        case "ping":
            return params.isEmpty ? result([:]) : invalid
        case "resources/list", "resources/templates/list":
            guard ready else { return Self.error(id, -32002, "Server not initialized") }
            guard params.isEmpty else { return invalid }
            if method == "resources/templates/list" { return result(["resourceTemplates": []]) }
            return result(["resources": [["uri": Self.statusURI, "name": "大肥鱼实时状态",
                "description": "本机桌宠状态、播放进度与队列。订阅后收到更新通知时重新读取。",
                "mimeType": "application/json"]]])
        case "resources/read", "resources/subscribe", "resources/unsubscribe":
            guard ready else { return Self.error(id, -32002, "Server not initialized") }
            guard params.count == 1, let uri = params["uri"] as? String else { return invalid }
            guard uri == Self.statusURI else { return Self.error(id, -32002, "Resource not found") }
            if method == "resources/subscribe" { session.subscribe(id); return nil }
            if method == "resources/unsubscribe" { session.unsubscribe(); return result([:]) }
            let snapshot = PetIPC.call(name: "get_status", arguments: [:])
            guard let body = Self.text(snapshot) else { return Self.error(id, -32603, "Invalid local reply") }
            return result(["contents": [["uri": uri, "mimeType": "application/json", "text": body]]])
        case "tools/list", "tools/call":
            guard ready, let version else { return Self.error(id, -32002, "Server not initialized") }
            if method == "tools/list" {
                guard params.isEmpty else { return invalid }
                var tools = PetCommand.tools
                if version == "2024-11-05" {
                    for index in tools.indices { tools[index].removeValue(forKey: "annotations") }
                }
                return result(["tools": tools])
            }
            guard params.keys.allSatisfy({ $0 == "name" || $0 == "arguments" }),
                  let name = params["name"] as? String, !name.isEmpty,
                  let arguments = (params["arguments"] ?? Object()) as? Object else { return invalid }
            if name == "wait_for_status" {
                return session.wait(id, arguments: arguments, version: version)
            }
            return Self.toolResponse(id, PetIPC.call(name: name, arguments: arguments), version: version)
        default:
            return Self.error(id, -32601, "Method not found")
        }
    }

    private mutating func run() {
        // Bounded framing also prevents an oversized suffix from being processed
        // as a new command. An EOF without a delimiter discards the partial line.
        var buffer = [UInt8](repeating: 0, count: 8192)
        var line = Data()
        var overflow = false
        defer { session.close() }
        while true {
            let count = buffer.withUnsafeMutableBytes { read(STDIN_FILENO, $0.baseAddress, $0.count) }
            if count < 0 && errno == EINTR { continue }
            if count <= 0 { return }
            for byte in buffer.prefix(count) {
                if byte == 0x0a {
                    autoreleasepool {
                        if overflow {
                            session.send(Self.error(NSNull(), -32600, "Message exceeds \(Self.lineLimit) bytes"))
                        } else if let response = dispatch(line) {
                            session.send(response)
                        }
                    }
                    line.removeAll(keepingCapacity: true)
                    overflow = false
                } else if line.count < Self.lineLimit {
                    line.append(byte)
                } else {
                    overflow = true
                }
            }
        }
    }

    static func main() {
        signal(SIGPIPE, SIG_IGN)
        var server = Self()
        server.run()
    }
}
