import Foundation

enum CaptureMarkdown {
    struct Edit {
        let range: NSRange
        let replacement: String
        let selection: NSRange
    }

    static let list = try! NSRegularExpression(pattern:
        #"^([ \t]*)([-+*]|[0-9]{1,9}[.)])([ \t]+)(?:(\[[ xX]\])(?:[ \t]+|$))?"#,
        options: .anchorsMatchLines)
    static let heading = try! NSRegularExpression(pattern: #"(?m)^ {0,3}#{1,6}[ \t]+(.+)$"#)
    private static let block = try! NSRegularExpression(pattern: #"(?m)^ {0,3}(?:#{1,6}[ \t]|>|`{3,}|~{3,})"#)
    private static let indentedCode = try! NSRegularExpression(pattern: #"^(?: {4}| {0,3}\t)"#)
    private static let thematicBreak = try! NSRegularExpression(pattern: #"^ {0,3}([*_-])(?:[ \t]*\1){2,}[ \t]*$"#)
    private static let setext = try! NSRegularExpression(pattern: #"^ {0,3}(?:=+|-+)[ \t]*$"#)
    private static let tablePipe = try! NSRegularExpression(pattern: #"(?<!\\)\|"#)
    private static let tableAlignment = try! NSRegularExpression(pattern: #"^:?-+:?$"#)
    private static let fencedLine = try! NSRegularExpression(pattern: #"^ {0,3}(`{3,}|~{3,})(.*)$"#)
    private static func match(_ pattern: NSRegularExpression, in line: String) -> NSTextCheckingResult? {
        pattern.firstMatch(in: line, range: NSRange(location: 0, length: line.utf16.count))
    }

    static func usesMultilineInput(_ text: String) -> Bool {
        text.contains(where: \.isNewline) || [list, block, indentedCode, thematicBreak, tablePipe].contains {
            match($0, in: text) != nil
        }
    }

    private static func tableCells(_ row: Substring) -> [String] {
        // Only unescaped pipes separate cells. Keep intentional empty columns inside the row.
        let row = row.trimmingCharacters(in: .whitespaces)
        let separated = tablePipe.stringByReplacingMatches(in: row, range: NSRange(row.startIndex..., in: row), withTemplate: "\n")
        var values = separated.components(separatedBy: "\n")
        if values.first == "" { values.removeFirst() }
        if values.last == "" { values.removeLast() }
        return values.map { $0.trimmingCharacters(in: .whitespaces) }
    }

    static func tableTitle(in source: String) -> String? {
        let rows = source.drop(while: \.isNewline)
            .split(maxSplits: 2, omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        guard rows.count >= 2, rows[0].contains("|"), match(indentedCode, in: String(rows[1])) == nil else { return nil }
        let alignment = tableCells(rows[1])
        guard !alignment.isEmpty, alignment.allSatisfy({ match(tableAlignment, in: $0) != nil }) else { return nil }
        let header = tableCells(rows[0])
        guard header.count == alignment.count else { return nil }
        let title = header.filter { !$0.isEmpty }.joined(separator: " · ")
        return title.isEmpty ? "表格" : title
    }

    private static let previewPrefix = try! NSRegularExpression(
        pattern: #"^(?:(?:#{1,6}|>|[-+*]|\d+[.)])\s+)?(?:\[[ xX]\]\s+)?"#)

    // List rows need one readable line, never a whole Markdown document.
    // Keep the source intact for the editor, export, search and sync.
    static func listPreview(in source: String, excluding title: String, link: URL? = nil,
                            attachmentName: String? = nil) -> String? {
        let truncated = title.hasSuffix("…") ? String(title.dropLast()) : nil
        let url = link?.absoluteString
        let host = link?.host
        func distinct(_ text: String) -> String? {
            guard !text.isEmpty, text != title else { return nil }
            var plain = text
            if text.contains(where: { "[*_`~\\".contains($0) }),
               let rendered = try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) {
                plain = String(rendered.characters)
            }
            if let truncated, !truncated.isEmpty, plain.hasPrefix(truncated) { return nil }
            guard !plain.isEmpty, plain != title, plain != url, plain != host, plain != attachmentName else { return nil }
            return plain
        }

        var firstHeading: String?
        var rest = source.prefix(512)
        while !rest.isEmpty {
            let end = rest.firstIndex(where: \.isNewline) ?? rest.endIndex
            let line = rest[..<end].trimmingCharacters(in: .whitespaces)
            if line == "### 滴答清单迁移" { break }
            if line.contains("|"), let header = tableTitle(in: String(rest)) {
                let rows = rest.split(maxSplits: 3, omittingEmptySubsequences: false, whereSeparator: \.isNewline)
                if rows.count >= 3, rows[2].contains("|") {
                    let sample = tableCells(rows[2]).filter { !$0.isEmpty }.joined(separator: " · ")
                    if let text = distinct(sample) { return text }
                }
                return distinct(header)
            }
            rest = rest[end...].dropFirst()
            guard !line.isEmpty, line != title else { continue }
            let text = previewPrefix.stringByReplacingMatches(in: line, range: NSRange(line.startIndex..., in: line), withTemplate: "")
            if let preview = distinct(text) {
                if line.first == "#", match(heading, in: line) != nil {
                    if firstHeading == nil { firstHeading = preview }
                    continue
                }
                return preview
            }
        }
        return firstHeading
    }

    static func titleAndBody(_ text: String) -> (title: String, markdown: String)? {
        let source = text.trimmingCharacters(in: .newlines)
        let parts = source.split(maxSplits: 1, omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        guard let first = parts.first, !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let line = String(first)
        let rawTitle: String
        let keepFirstLine: Bool
        let secondLine = parts.dropFirst().first.map { String($0.prefix(while: { !$0.isNewline })) } ?? ""
        if match(indentedCode, in: line) != nil || match(fencedLine, in: line) != nil {
            rawTitle = "代码片段"
            keepFirstLine = true
        } else if let header = tableTitle(in: source) {
            rawTitle = header
            keepFirstLine = true
        } else if match(thematicBreak, in: line) != nil {
            rawTitle = "分隔线"
            keepFirstLine = true
        } else if let item = match(list, in: line) {
            rawTitle = (line as NSString).substring(from: NSMaxRange(item.range))
            keepFirstLine = true
        } else if let match = match(heading, in: line) {
            rawTitle = (line as NSString).substring(with: match.range(at: 1))
                .replacingOccurrences(of: #"[ \t]+#+[ \t]*$"#, with: "", options: .regularExpression)
            // A plain title cannot carry link destinations. Keep a linked
            // heading intact, including a second URL that the link field cannot store.
            keepFirstLine = rawTitle.contains("](")
        } else {
            rawTitle = line.replacingOccurrences(of: #"^ {0,3}>[ \t]?"#, with: "", options: .regularExpression)
            keepFirstLine = rawTitle != line || match(setext, in: secondLine) != nil
        }

        let title = ((try? AttributedString(markdown: rawTitle, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            .map { String($0.characters) } ?? rawTitle).trimmingCharacters(in: .whitespaces)
        let alsoKeepFirstLine = title != rawTitle.trimmingCharacters(in: .whitespaces) && rawTitle == line
        guard keepFirstLine || alsoKeepFirstLine || title != line.trimmingCharacters(in: .whitespaces) || parts.count > 1 else {
            return nil
        }
        let resultTitle = title.isEmpty ? "未命名记录" : title
        if resultTitle.count > 80 { return (String(resultTitle.prefix(60)) + "…", source) }
        return (resultTitle, keepFirstLine || alsoKeepFirstLine ? source : parts.dropFirst().first.map(String.init) ?? "")
    }

    static func nextListItem(in text: String, selection: NSRange) -> Edit? {
        guard selection.length == 0 else { return nil }
        let source = text as NSString
        let row = source.lineRange(for: selection)
        let line = source.substring(with: row).trimmingCharacters(in: .newlines)
        guard !isInsideFence(source.substring(to: row.location)),
              let item = match(list, in: line), selection.location >= row.location + NSMaxRange(item.range) else { return nil }
        let value = line as NSString
        let prefix = NSRange(location: row.location, length: item.range.length)
        if value.substring(from: item.range.length).trimmingCharacters(in: .whitespaces).isEmpty {
            return .init(range: prefix, replacement: "", selection: .init(location: row.location, length: 0))
        }
        let indent = value.substring(with: item.range(at: 1))
        let marker = value.substring(with: item.range(at: 2))
        let gap = value.substring(with: item.range(at: 3))
        let next = Int(marker.dropLast()).map { String($0 + 1) + marker.suffix(1) } ?? marker
        let checkbox = item.range(at: 4).location != NSNotFound ? "[ ] " : ""
        let replacement = "\n" + indent + next + gap + checkbox
        return .init(range: selection, replacement: replacement,
                     selection: .init(location: selection.location + replacement.utf16.count, length: 0))
    }

    static func indent(in text: String, selection: NSRange, outdent: Bool) -> Edit? {
        let source = text as NSString
        let rows = source.lineRange(for: NSRange(location: selection.location, length: max(0, selection.length - 1)))
        let lines = source.substring(with: rows).components(separatedBy: "\n")
        guard isInsideFence(source.substring(to: rows.location)) || lines.contains(where: { match(list, in: $0) != nil }) else {
            return nil
        }
        let adjusted = lines.map { line in
            guard !line.isEmpty else { return line }
            if !outdent { return "  " + line }
            if line.hasPrefix("\t") { return String(line.dropFirst()) }
            return String(line.dropFirst(line.prefix(2).prefix(while: { $0 == " " }).count))
        }
        let replacement = adjusted.joined(separator: "\n")
        let length = replacement.utf16.count
        let startDelta = (adjusted.first?.utf16.count ?? 0) - (lines.first?.utf16.count ?? 0)
        let cursor = max(rows.location, selection.location + startDelta)
        let nextSelection = selection.length == 0 ? NSRange(location: cursor, length: 0)
            : NSRange(location: rows.location, length: length)
        return .init(range: rows, replacement: replacement, selection: nextSelection)
    }

    private static func isInsideFence(_ source: String) -> Bool {
        var open: String?
        for line in source.split(whereSeparator: \.isNewline) {
            let value = String(line)
            guard let found = match(fencedLine, in: value) else { continue }
            let marker = (value as NSString).substring(with: found.range(at: 1))
            if let current = open {
                let rest = (value as NSString).substring(with: found.range(at: 2))
                if marker.first == current.first, marker.count >= current.count, rest.trimmingCharacters(in: .whitespaces).isEmpty {
                    open = nil
                }
            } else {
                open = marker
            }
        }
        return open != nil
    }
}
