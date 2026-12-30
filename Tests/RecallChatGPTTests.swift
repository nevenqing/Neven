import Foundation

// The test binary doubles as a local fixture. No credentials, network or
// desktop agents are needed for a conversation or cancellation test.
@main enum RecallChatGPTTests {
    static func main() async throws {
        let arguments = CommandLine.arguments
        if arguments.contains("exec") {
            for flag in ["--ephemeral", "--ignore-user-config", "--no-subagents", "--no-read-memories",
                         "read-only", "never", "disabled", "shell_tool", "plugins", "computer_use", "hooks"] {
                guard arguments.contains(flag) else { exit(2) }
            }
            guard arguments.last == "-", !arguments.joined().contains("素材"),
                  ProcessInfo.processInfo.environment["OPENAI_API_KEY"] == nil,
                  FileManager.default.currentDirectoryPath.contains("bracket-recall-") else { exit(3) }
            let input = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
            switch input {
            case "慢回答": try await Task.sleep(for: .seconds(10))
            case "空回答": return
            case "出错": print("不能把出错内容当成回答"); exit(1)
            default: print("收到 \(input.utf8.count)")
            }
            return
        }
        let now = Date()
        let item = RecallSource(id: UUID(), kind: .task, day: RecallSearch.day(now),
                                title: "私有标题", detail: "私有正文", topic: "", status: "未完成",
                                revision: now, done: false)
        func query(_ q: String) -> RecallSearch {
            RecallSearch(q, sources: [item], previous: [], focus: .init(), now: now, semantic: false)
        }
        let count = RecallChatGPT.prompt(for: query("还有几项任务没完成"), prior: [])
        precondition(count.contains("共 1 条") && !count.contains("私有"))
        let turns = (0...5).map {
            RecallTurn(question: "第\($0)问", answer: "第\($0)答", evidence: [], dependencies: [], provider: "fixture")
        }
        let prompt = RecallChatGPT.prompt(for: query("刚才说的那个可以再解释一下吗"), prior: turns)
        precondition(prompt.contains("第5答") && !prompt.contains("第1问") && prompt.contains("刚才说的那个"))
        let binary = URL(fileURLWithPath: arguments[0]).standardizedFileURL
        let long = String(repeating: "素材", count: 8000)
        let output = try await RecallChatGPT.run(long, tool: binary)
        precondition(output == "收到 \(long.utf8.count)")
        for invalid in ["空回答", "出错"] {
            do { _ = try await RecallChatGPT.run(invalid, tool: binary); fatalError() }
            catch RecallChatGPT.Failure.response {}
        }
        do { _ = try await RecallChatGPT.run("慢回答", tool: binary, timeout: .milliseconds(160)); fatalError() }
        catch RecallChatGPT.Failure.timeout {}
        let pending = Task { try await RecallChatGPT.run("慢回答", tool: binary) }
        try await Task.sleep(for: .milliseconds(170))
        let start = ContinuousClock.now
        pending.cancel()
        do { _ = try await pending.value; fatalError() } catch is CancellationError {}
        precondition(start.duration(to: .now) < .seconds(1))
        let followUp = try await RecallChatGPT.run("新素材", tool: binary)
        precondition(followUp == "收到 9")
        print("PASS GPT conversation: private input, context, stable counts, empty/error, timeout, interruption, follow-up")
    }
}
