import Foundation

@main
struct CaptureSearchTests {
    static let now = Date(timeIntervalSince1970: 1_799_519_400)
    static func item(_ title: String, _ body: String, task: Bool = false) -> Capture {
        var row = Capture(id: UUID(), text: title, kind: task ? .task : .thought, link: nil,
                          createdAt: now, dueDate: nil, completed: false, updatedAt: now)
        if task {
            row.taskMarkdown = body
            row.dueDate = CaptureClassifier.dueDate(in: title, capturedAt: now)
        } else {
            row.noteTitle = title
            row.noteMarkdown = body
        }
        return row
    }

    static func title(_ row: Capture) -> String {
        row.noteTitle ?? row.taskDisplayTitle
    }

    static func main() {
        let terms = ["融资"]
        let automatic = item("整理明天的材料", "核对数字", task: true)
        precondition(automatic.dueDate != nil && automatic.taskDisplayTitle == "整理的材料")
        precondition(automatic.matchesSearch(["理的材料", "核对"]))
        precondition(!automatic.matchesSearch(["融资"]))

        let longNote = item("产品计划", String(repeating: "无关段落🍀\r\n", count: 3_000) + "讨论融资安排\n其他内容")
        let exact = item("融资", "周会")
        let partial = item("融资进展", "周会")
        let body = item("周会", "讨论融资金额")
        let rows = [longNote, partial, body, exact]
        precondition(InboxSearchMatch.ranked(rows, terms: terms, title: title).map(\.id)
                     == [exact, partial, longNote, body].map(\.id))
        precondition(InboxSearchMatch.ranked(rows, terms: [], title: title) == rows)
        precondition(longNote.searchExcerpt(primary: "产品计划", terms: ["产品", "融资"]) == "讨论融资安排")
        precondition(exact.searchExcerpt(primary: "融资", terms: terms) == nil)
        let phrase = [item("Alpha 文档", "test"), item("TEST alpha 周报", ""), item("Alpha Test", "")]
        precondition(InboxSearchMatch.ranked(phrase, terms: ["alpha", "test"], title: title).map(\.id)
                     == phrase.reversed().map(\.id))
        let clip = InboxSearchMatch.excerpt(in: [String(repeating: "🌻", count: 1000) + "Café"], terms: ["CAFE"])
        precondition(clip?.hasPrefix("…") == true && clip?.hasSuffix("Café") == true)
        var file = item("设计文档", "")
        file.attachment = .files([URL(fileURLWithPath: "/sample/fe0d6029c89f.pdf")])
        precondition(file.matchesSearch(["fe0d60", "周会"], extraFields: ["周会资料"]))
        precondition(file.searchExcerpt(primary: "设计文档", terms: ["6029"]) == "fe0d6029c89f.pdf")
        print("PASS search ranking, excerpt, title across inferred dates, multi-field, Unicode, attachments")

        let data = (0..<10_000).map { i -> Capture in
            if i % 3 == 0 {
                return Capture(id: UUID(), text: "整理明天的材料 \(i)", kind: .task, link: nil,
                               createdAt: now, dueDate: automatic.dueDate, completed: false, updatedAt: now,
                               taskMarkdown: "核对数字")
            }
            let heading = i == 17 ? "融资" : "项目复盘 \(i)"
            return item(heading, i.isMultiple(of: 20) ? "周五开会\n讨论融资计划" : "讨论下周产品的发布节奏与投放策略。")
        }
        let times = (0..<7).map { _ -> Double in
            let start = DispatchTime.now().uptimeNanoseconds
            let matches = data.filter { $0.matchesSearch(terms) }
            let ranked = InboxSearchMatch.ranked(matches, terms: terms, title: title)
            precondition(ranked.count == 334 && ranked.first?.noteTitle == "融资")
            return Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
        }
        print("10,000 records, 3,334 auto-dated tasks, 334 matches. Median \(times.sorted()[3]) ms. Runs \(times)")
    }
}
