
// Appended to each UI test's conversation class. No live model, account or stored messages.
enum AIResponseFixture {
    static let sample = """
    ## 今天的安排
    **重点：**今天先确认**评审时间**，再发通知。

    - 上午完成 [方案校对](https://example.org/review)
    - 下午核对 `2 * 3` 的结果

    | 事项 | 时间 | 状态 |
    | --- | ---: | --- |
    | 校对 | 10:00 | **已完成** |
    | 评审 | 15:00 | 待确认 |

    ```swift
    print("**保留星号**")
    ```
    """

    static func verify() {
        let parts = AIResponseMarkdown.blocks(sample)
        precondition(parts.count == 6 && String(parts[0].text.characters) == "今天的安排")
        let bold = parts[1].text.runs.filter { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true }
        precondition(bold.map { String(parts[1].text[$0.range].characters) } == ["重点：", "评审时间"])
        precondition(parts[2].marker == "•" && parts[2].text.runs.contains { $0.link?.host == "example.org" })
        precondition(parts[3].text.runs.contains { $0.inlinePresentationIntent?.contains(.code) == true })
        let rows = parts[4].rows
        precondition(rows.count == 3 && String(rows[1][2].characters) == "已完成")
        precondition(String(parts[5].text.characters).contains("**保留星号**"))

        let list = AIResponseMarkdown.blocks("1. 看**《方案》**原文\n   - 回复\n2. 复核\n\n> 说明\n> 下一行")
        precondition(list.map(\.marker) == ["1.", "•", "2.", nil] && list[1].depth == 2)
        precondition(String(list[0].text.characters) == "看《方案》原文")
        precondition(list[3].quoted && String(list[3].text.characters) == "说明\n下一行")
        let literal = AIResponseMarkdown.blocks(#"2 * 3 与 \*星号\* 和 `**原文**` [本机](file:///tmp/test)"#)
        precondition(String(literal[0].text.characters) == "2 * 3 与 *星号* 和 **原文** 本机")
        precondition(literal[0].text.runs.allSatisfy { $0.link == nil })
        let link = AIResponseMarkdown.blocks("[链接](https://example.org/**abc**/x)")
        precondition(link.first?.text.link?.absoluteString == "https://example.org/**abc**/x")
        let table = AIResponseMarkdown.blocks("名称|结果\n---|---\n| |**保留**")
        precondition(table[0].rows[1][0].characters.isEmpty && String(table[0].rows[1][1].characters) == "保留")
        let wide = String(repeating: "|---", count: 40)
        let sparse = "|标题" + String(repeating: "| ", count: 39) + "|\n" + wide + "|\n" + String(repeating: "|数据|\n", count: 40)
        precondition(AIResponseMarkdown.blocks(sparse).isEmpty)
        print("PASS native AI response Markdown, CJK emphasis, lists, breaks, links, code and table cells")
    }
}

#if os(macOS)
extension WorkspaceAIChat {
    static func markdownFixture() -> WorkspaceAIChat {
        let chat = WorkspaceAIChat(scope: .all)
        chat.messages = [.init(service: .init(config: nil, approval: "", journal: false),
                               question: "今天有哪些安排？", answer: AIResponseFixture.sample,
                               coverage: "模拟回复", availableIDs: [])]
        return chat
    }
}
#else
extension ContextConversations {
    func seedMarkdownReply() {
        precondition(sessions.count == 1)
        sessions.values.first!.seedReply()
    }
}
extension ContextConversation {
    fileprivate func seedReply() {
        turns = [.init(question: "今天有哪些安排？", answer: AIResponseFixture.sample, source: "模拟回复",
                       approval: nil, revisions: [:])]
    }
}
#endif
