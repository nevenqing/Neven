import SwiftUI

/// Only the displayed reply is formatted. History and follow-up prompts keep the model's source.
struct AIResponseMarkdown: View, Equatable {
    private let source: String
    init(_ source: String) { self.source = source }

    struct Block: Identifiable {
        let id: Int
        let kind: PresentationIntent.Kind
        var text = AttributedString()
        var marker: String?
        var depth = 0
        var quoted = false
        var rows: [[AttributedString]] = []
    }

    // CommonMark treats the punctuation in **重点：**今天 or 看**《书名》** as
    // a delimiter boundary. Pad only paired emphasis, then remove the temporary
    // word joiner from the display runs (including literal examples in code).
    private static let bold = try! NSRegularExpression(pattern: #"(?<![\\*])\*\*([^\s*](?:[^*\r\n]*?[^\s*\\])?)\*\*(?!\*)"#)
    private static let joiner = "\u{2060}"
    private static let encodedJoiner = joiner.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)!

    static func blocks(_ source: String) -> [Block] {
        let protect = source.contains("**") && !source.contains(joiner) && !source.contains(encodedJoiner)
        let input = protect ? bold.stringByReplacingMatches(in: source, range: NSRange(source.startIndex..., in: source),
            withTemplate: "**\(joiner)$1\(joiner)**") : source
        guard let parsed = try? AttributedString(markdown: input, options: .init(interpretedSyntax: .full)) else { return [] }

        var blocks: [Block] = []
        var seenItems = Set<Int>()
        // A sparse Markdown table can expand into many thousands of empty cells.
        // Fall back to the original, selectable reply instead of building an unbounded Grid.
        var remainingCells = 1024
        for run in parsed.runs {
            let path = run.presentationIntent?.components ?? []
            let leaf = path.first
            let parent = path.first { if case .table = $0.kind { return true }; return false } ?? leaf
            let id = parent?.identity ?? 0
            if blocks.last?.id != id {
                var block = Block(id: id, kind: parent?.kind ?? .paragraph)
                var item: Int?
                for part in path {
                    switch part.kind {
                    case .blockQuote: block.quoted = true
                    case .listItem(let ordinal):
                        block.depth += 1
                        if block.depth == 1, seenItems.insert(part.identity).inserted { item = ordinal }
                    case .orderedList:
                        if let item, block.depth == 1 { block.marker = "\(item)." }
                    case .unorderedList:
                        if item != nil, block.depth == 1 { block.marker = "•" }
                    default: break
                    }
                }
                blocks.append(block)
            }

            let intent = run.inlinePresentationIntent ?? []
            var value = String(parsed[run.range].characters)
            if protect { value = value.replacingOccurrences(of: joiner, with: "") }
            if intent.contains(.softBreak) || intent.contains(.lineBreak) { value = "\n" }
            var span = AttributedString(value)
            span.inlinePresentationIntent = intent
            if intent.contains(.code) {
                span.font = .system(.callout, design: .monospaced)
                span.backgroundColor = Color.secondary.opacity(0.10)
            }
            // Never load remote images or invoke app commands from generated content.
            if let url = run.link, let scheme = url.scheme?.lowercased(), ["https", "http"].contains(scheme),
               url.host != nil {
                span.link = protect ? URL(string: url.absoluteString.replacingOccurrences(of: encodedJoiner, with: "")) : url
            }

            let last = blocks.count - 1
            if case .table(let columns) = blocks[last].kind, case .tableCell(let column) = leaf?.kind,
               columns.indices.contains(column) {
                let row = path.compactMap { part -> Int? in
                    if case .tableRow(let index) = part.kind { return index }
                    return nil
                }.first ?? 0
                while blocks[last].rows.count <= row {
                    guard columns.count <= remainingCells else { return [] }
                    remainingCells -= columns.count
                    blocks[last].rows.append(Array(repeating: AttributedString(), count: columns.count))
                }
                blocks[last].rows[row][column].append(span)
            } else {
                blocks[last].text.append(span)
            }
        }
        return blocks
    }

    var body: some View {
        let blocks = Self.blocks(source)
        VStack(alignment: .leading, spacing: 8) {
            if blocks.isEmpty { Text(verbatim: source) }
            ForEach(blocks) { block in
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    if block.depth > 0 {
                        Text(verbatim: block.marker ?? "").foregroundStyle(.secondary)
                            .frame(minWidth: 12, alignment: .trailing)
                    }
                    content(block)
                }
                .padding(.leading, CGFloat(min(5, max(0, block.depth - 1))) * 16 + (block.quoted ? 11 : 0))
                .overlay(alignment: .leading) {
                    if block.quoted { Capsule().fill(.tertiary).frame(width: 3) }
                }
            }
        }
        .lineSpacing(3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
    }

    @ViewBuilder private func content(_ block: Block) -> some View {
        switch block.kind {
        case .header(let level):
            Text(block.text).font(level <= 2 ? .title3 : .headline).fontWeight(.semibold)
        case .thematicBreak:
            Divider()
        case .codeBlock:
            let code = String(block.text.characters)
            ScrollView(.horizontal) {
                Text(verbatim: code.hasSuffix("\n") ? String(code.dropLast()) : code)
                    .font(.system(.callout, design: .monospaced)).fixedSize()
                    .padding(10)
            }
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
        case .table(let columns):
            ScrollView(.horizontal) {
                Grid(alignment: .topLeading, horizontalSpacing: 0, verticalSpacing: 0) {
                    ForEach(block.rows.indices, id: \.self) { row in
                        GridRow {
                            ForEach(columns.indices, id: \.self) { column in
                                let align = columns[column].alignment
                                let position: HorizontalAlignment = align == .right ? .trailing : align == .center ? .center : .leading
                                Text(block.rows[row][column])
                                    .fontWeight(row == 0 ? .semibold : nil)
                                    .frame(maxWidth: 220, alignment: Alignment(horizontal: position, vertical: .top))
                                    .fixedSize(horizontal: false, vertical: true)
                                    .padding(.horizontal, 10).padding(.vertical, 6)
                                    .gridColumnAlignment(position)
                            }
                        }
                        .background(Color.secondary.opacity(row == 0 ? 0.12 : row.isMultiple(of: 2) ? 0.05 : 0))
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.quaternary))
            }
        default:
            Text(block.text).fixedSize(horizontal: false, vertical: true)
        }
    }
}
