import Combine
import CoreFoundation
import Foundation

/// The Mach port lives in this login session. The adapter never edits files behind CaptureStore.
private final class NowDotReply: @unchecked Sendable {
    let signal = DispatchSemaphore(value: 0)
    let deadline = DispatchTime.now() + 9
    var result: Data?
    func finish(_ value: NowDotWire.Object) {
        result = NowDotWire.encode(value)
        signal.signal()
    }
}

private func nowDotReceive(_ port: CFMessagePort?, _ message: Int32, _ input: CFData?, _ info: UnsafeMutableRawPointer?)
    -> Unmanaged<CFData>?
{
    guard let input, let name = CFMessagePortGetName(port) as String?, CFDataGetLength(input) <= NowDotWire.limit + 200,
        let request = NowDotWire.object(input as Data)
    else { return nil }
    let reply = NowDotReply()
    Task { @MainActor in
        NowDotBridge.shared.receive(name, request: request, reply: reply)
    }
    guard reply.signal.wait(timeout: reply.deadline) == .success, let result = reply.result else { return nil }
    return Unmanaged.passRetained(result as CFData)
}

@MainActor
final class NowDotBridge: ObservableObject {
    static let shared = NowDotBridge()
    struct Event: Codable, Identifiable {
        let id: UUID
        let date: Date
        let client: NowDotClient
        let operation: String
        let success: Bool
    }
    private let historyKey = "nowdot.mcp.events.v1"
    private var defaults = UserDefaults.standard
    private var registration = NowDotRegistration()
    private let queue = DispatchQueue(label: "com.neven.nowdot.mcp", qos: .userInitiated)
    private var ports: [NowDotClient: CFMessagePort] = [:]
    private var records: NowDotRecords?
    var memory: NowDotMemory? { records?.memory }
    @Published private(set) var access: [NowDotClient: NowDotAccess] = [:]
    @Published private(set) var events: [Event] = []
    @Published private(set) var seen: Set<NowDotClient> = []
    @Published private(set) var configured: Set<NowDotClient> = []
    @Published var issue: String?

    func start(_ records: NowDotRecords, registration: NowDotRegistration = .init()) {
        guard WorkspaceConfiguration.current.allowsPersonalConnections else { return }
        self.records = records
        self.defaults = records.defaults
        self.registration = registration
        if let data = defaults.data(forKey: historyKey) { events = (try? JSONDecoder().decode([Event].self, from: data)) ?? [] }
        for client in NowDotClient.allCases {
            guard let settings = NowDotAccess.load(client, defaults: defaults) else { continue }
            access[client] = settings
            do { try listen(client, settings) } catch { issue = error.localizedDescription }
        }
        refresh()
    }

    func refresh() {
        configured = Set(
            access.compactMap { client, settings in
                ports[client] != nil && registration.matches(client, secret: settings.secret) ? client : nil
            })
    }

    private func listen(_ client: NowDotClient, _ settings: NowDotAccess) throws {
        if let port = ports[client], CFMessagePortIsValid(port) { return }
        var context = CFMessagePortContext(version: 0, info: nil, retain: nil, release: nil, copyDescription: nil)
        guard
            let port = CFMessagePortCreateLocal(
                nil, NowDotWire.port(settings.secret) as CFString,
                nowDotReceive, &context, nil)
        else {
            throw NowDotRegistration.Problem("本机连接被占用，请退出重复打开的应用。")
        }
        CFMessagePortSetDispatchQueue(port, queue)
        ports[client] = port
    }

    func connect(_ client: NowDotClient) throws {
        guard WorkspaceConfiguration.current.allowsPersonalConnections, records != nil else {
            throw NowDotRegistration.Problem("当前版本未开启外部连接。")
        }
        var settings = access[client] ?? NowDotAccess()
        if client == .jarvis {
            settings.create = false
            settings.results = false
            settings.edit = false
            settings.attachments = false
        }
        try listen(client, settings)
        do { try registration.change(client, secret: settings.secret, connect: true) } catch {
            if access[client] == nil, let port = ports.removeValue(forKey: client) { CFMessagePortInvalidate(port) }
            throw error
        }
        settings.save(client, defaults: defaults)
        access[client] = settings
        refresh()
    }

    func set(_ settings: NowDotAccess, for client: NowDotClient) {
        guard settings.secret == access[client]?.secret else { return }
        settings.save(client, defaults: defaults)
        access[client] = settings
    }

    func disconnect(_ client: NowDotClient) {
        guard let settings = access.removeValue(forKey: client) else { return }
        defaults.removeObject(forKey: NowDotAccess.key(client))
        if let port = ports.removeValue(forKey: client) { CFMessagePortInvalidate(port) }
        records?.forget(settings)
        configured.remove(client)
        seen.remove(client)
        do { try registration.change(client, secret: settings.secret, connect: false) } catch {
            issue = "访问权限已撤销。客户端配置有变化，未覆盖原文件。"
        }
    }

    func clearLog() {
        events = []
        defaults.removeObject(forKey: historyKey)
    }

    private func log(_ client: NowDotClient, _ tool: String, _ success: Bool) {
        guard let operation = NowDotWire.operations[tool] else { return }
        let entry = Event(id: UUID(), date: Date(), client: client, operation: operation, success: success)
        events = [entry] + events.prefix(39)
        defaults.set(try? JSONEncoder().encode(events), forKey: historyKey)
    }

    private static func valid(_ args: NowDotWire.Object, schema: NowDotWire.Object) -> Bool {
        guard let fields = schema["properties"] as? NowDotWire.Object,
            let required = schema["required"] as? [String], required.allSatisfy({ args[$0] != nil })
        else { return false }
        for (key, value) in args {
            guard let field = fields[key] as? NowDotWire.Object else { return false }
            if field["type"] as? String == "integer" {
                guard let int = value as? Int, CFGetTypeID(value as CFTypeRef) != CFBooleanGetTypeID(),
                    int >= field["minimum"] as? Int ?? 0, int <= field["maximum"] as? Int ?? 10_000_000
                else { return false }
            } else {
                guard let text = value as? String, text.count <= 32000 else { return false }
                if let options = field["enum"] as? [String], !options.contains(text) { return false }
            }
        }
        return true
    }

    fileprivate func receive(_ port: String, request: NowDotWire.Object, reply: NowDotReply) {
        guard DispatchTime.now() < reply.deadline, let records,
            let secret = request["access"] as? String, NowDotWire.port(secret) == port,
            let client = access.first(where: { $0.value.secret == secret })?.key, let permission = access[client]
        else {
            reply.finish(NowDotWire.failure("连接已撤销。"))
            return
        }
        if !seen.contains(client) { seen.insert(client) }
        if request["method"] as? String == "tools/list" {
            let tools = NowDotWire.tools.filter { item in
                guard let name = item["name"] as? String else { return false }
                if name == "read_personal_memory" && !permission.modules.contains("memory") { return false }
                return client != .jarvis || NowDotRecords.voiceReads.contains(name)
            }
            reply.finish(["tools": tools, "_meta": ["read_scope": permission.modules.sorted()]])
            return
        }
        guard request["method"] as? String == "tools/call", let params = request["params"] as? NowDotWire.Object,
            let tool = params["name"] as? String,
            let fields = NowDotWire.tools.first(where: { $0["name"] as? String == tool })?["inputSchema"] as? NowDotWire.Object,
            let args = (params["arguments"] ?? NowDotWire.Object()) as? NowDotWire.Object, Self.valid(args, schema: fields)
        else {
            reply.finish(NowDotWire.failure("请检查操作名称和参数。"))
            return
        }
        if client == .jarvis && !NowDotRecords.voiceReads.contains(tool) {
            log(client, tool, false)
            reply.finish(NowDotWire.failure("语音连接只读。"))
            return
        }
        func perform(_ ready: Bool) {
            guard DispatchTime.now() < reply.deadline else { return }
            guard ready, permission == access[client] else {
                reply.finish(NowDotWire.failure("当前编辑尚未保存或权限发生变化，请重新核对。"))
                return
            }
            do {
                let output = try records.call(tool, args: args, client: client, access: permission)
                log(client, tool, true)
                reply.finish(output)
            } catch {
                log(client, tool, false)
                reply.finish(NowDotWire.failure((error as? NowDotRegistration.Problem)?.text ?? "读取或保存失败。"))
            }
        }
        if ["report_result", "append_text", "complete_task", "file_record"].contains(tool),
            let id = (args["id"] as? String).flatMap(UUID.init(uuidString:))
        {
            records.flush(id, perform)
        } else {
            perform(true)
        }
    }
}
