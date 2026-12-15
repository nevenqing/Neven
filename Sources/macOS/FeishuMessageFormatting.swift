import Foundation

/// Feishu can return rich paragraphs in the text field of a plain-text message.
struct FeishuMessageFormatting {
    let original: String
    let plainText: String
    let markdown: String

    var title: String { Self.title(for: plainText) }

    static func title(for text: String) -> String {
        let firstLine = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
        return firstLine.count > 80 ? String(firstLine.prefix(60)) + "…" : firstLine
    }

    static func parse(_ source: String) -> Self? {
        let fragment = source.trimmingCharacters(in: .whitespacesAndNewlines)
        let envelope = #"(?is)^<(?:p|div|ul|ol|blockquote|pre|h[1-6])\b.*</(?:p|div|ul|ol|blockquote|pre|h[1-6])\s*>$"#
        guard fragment.range(of: envelope, options: .regularExpression) != nil,
              !fragment.contains("<!") && !fragment.contains("<?") else { return nil }

        let xml = fragment
            .replacingOccurrences(of: #"(?i)<(br|hr)\s*/?>"#, with: "<$1/>", options: .regularExpression)
            .replacingOccurrences(of: "&nbsp;", with: "&#160;")
            .replacingOccurrences(of: #"&(?!(?:amp|lt|gt|apos|quot|#\d+|#x[0-9a-fA-F]+);)"#,
                                  with: "&amp;", options: .regularExpression)
        let tree = Fragment()
        let parser = XMLParser(data: Data(("<fragment>" + xml + "</fragment>").utf8))
        parser.shouldResolveExternalEntities = false
        parser.delegate = tree
        guard parser.parse(), let root = tree.root else { return nil }
        let plain = root.render(markdown: false).trimmingCharacters(in: .whitespacesAndNewlines)
        let markdown = root.render(markdown: true).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !plain.isEmpty, !markdown.isEmpty else { return nil }
        return .init(original: source, plainText: plain, markdown: markdown)
    }

    private final class Fragment: NSObject, XMLParserDelegate {
        var root: Node?
        private var elements: [Node] = []

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                    qualifiedName: String?, attributes: [String: String]) {
            guard elements.count < 64 else { parser.abortParsing(); return }
            let node = Node(tag: name.lowercased(), attributes: attributes)
            if let parent = elements.last { parent.children.append(node) }
            else { root = node }
            elements.append(node)
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            elements.last?.children.append(Node(text: string))
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            elements.removeLast()
        }
    }

    private final class Node {
        let tag: String
        let text: String
        let attributes: [String: String]
        var children: [Node] = []

        init(tag: String = "", attributes: [String: String] = [:], text: String = "") {
            self.tag = tag
            self.attributes = attributes
            self.text = text
        }

        func render(markdown: Bool) -> String {
            switch tag {
            case "": return text.replacingOccurrences(of: "\u{00a0}", with: " ")
            case "script", "style": return ""
            case "br": return "\n"
            case "hr": return markdown ? "\n\n---\n\n" : "\n\n"
            default: break
            }
            if tag == "ul" || tag == "ol" {
                return renderList(markdown: markdown)
            }
            if tag == "code" || tag == "pre" {
                let code = children.map { $0.render(markdown: false) }.joined()
                guard markdown, !code.isEmpty else { return code }
                let longestRun = code.split(whereSeparator: { $0 != "`" }).map(\.count).max() ?? 0
                if tag == "pre" {
                    let fence = String(repeating: "`", count: max(3, longestRun + 1))
                    return "\n\n" + fence + "\n" + code + "\n" + fence + "\n\n"
                }
                let ticks = String(repeating: "`", count: longestRun + 1)
                return ticks + code + ticks
            }

            var inner = ""
            for child in children {
                let value = child.render(markdown: markdown)
                if inner.hasSuffix("\n\n"), value.hasPrefix("\n\n") {
                    inner += value.dropFirst(2)
                } else {
                    inner += value
                }
            }
            let trimmed = inner.trimmingCharacters(in: .whitespacesAndNewlines)
            switch tag {
            case "fragment", "p", "div", "li":
                return trimmed.isEmpty ? "" : "\n\n" + trimmed + "\n\n"
            case "blockquote":
                let lines = markdown ? trimmed.components(separatedBy: "\n").map { "> " + $0 }.joined(separator: "\n") : trimmed
                return "\n\n" + lines + "\n\n"
            case "h1", "h2", "h3", "h4", "h5", "h6":
                let prefix = markdown ? String(repeating: "#", count: Int(tag.suffix(1)) ?? 1) + " " : ""
                return "\n\n" + prefix + trimmed + "\n\n"
            case "a":
                guard let href = attributes["href"], let url = URL(string: href),
                      ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
                      let host = url.host, !host.isEmpty, url.user == nil, url.password == nil else { return inner }
                let label = trimmed.isEmpty ? href : trimmed
                guard markdown else { return label }
                let safeLabel = label.replacingOccurrences(of: "[", with: "［").replacingOccurrences(of: "]", with: "］")
                let destination = url.absoluteString.replacingOccurrences(of: ")", with: "%29")
                return "[\(safeLabel)](\(destination))"
            default:
                let markers = ["b": "**", "strong": "**", "i": "*", "em": "*", "s": "~~", "del": "~~", "strike": "~~"]
                guard markdown, !trimmed.isEmpty, let marker = markers[tag], let range = inner.range(of: trimmed) else { return inner }
                return inner.replacingCharacters(in: range, with: marker + trimmed + marker)
            }
        }

        private func renderList(markdown: Bool) -> String {
            let start = attributes["start"].flatMap(Int.init).map { min(max(1, $0), 999_000_000) } ?? 1
            let items = children.filter { $0.tag == "li" }.enumerated().map { offset, item in
                let prefix = tag == "ol" ? "\(start + offset). " : "- "
                let contents = item.render(markdown: markdown).trimmingCharacters(in: .whitespacesAndNewlines)
                let lines = contents.components(separatedBy: "\n")
                let continuation = String(repeating: " ", count: prefix.count)
                return prefix + lines[0] + lines.dropFirst().map { $0.isEmpty ? "\n" : "\n" + continuation + $0 }.joined()
            }
            return "\n\n" + items.joined(separator: "\n") + "\n\n"
        }
    }
}
