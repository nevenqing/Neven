import Foundation
import NaturalLanguage

/// Offline, extractive fallback. References always use the input ID, not the sorted position.
enum LocalInsights {
    static func analyze(_ input: InsightInput, classifyingTasks: Bool = false) -> InsightOutput {
        guard !input.entries.isEmpty else { return .init(sections: [], choices: []) }
        if input.mode == .priority { return .init(sections: priorities(input.entries), choices: []) }
        let tokenizer = NLTokenizer(unit: .word)
        let docs = input.entries.map { Document($0, tokenizer) }
        if input.mode == .organize {
            return .init(sections: [], choices: organize(docs, input.topics, tokenizer, classifyingTasks: classifyingTasks))
        }
        let sections = input.mode == .knowledge ? connections(docs) : recap(docs)
        return .init(sections: sections, choices: [])
    }

    private static let ignored = Set("""
    今天 昨天 明天 上午 下午 晚上 时间 记录 笔记 任务 收藏 图片 文件 视频 网页 需要 可以 一下 一个 这个 那个 这些 那些
    之前 之后 然后 怎么 为什么 什么 现在 已经 还有 自己 觉得 认为 真的 问题 进行 通过 关于 有个 可能 这样 里面 没有
    方式 方法 地方 时候 下面 上面 相关 需要 默认 当前 用户 操作 以及 一个 事情 进行 可能 主要 比较 建议 如何
    一些 我们 你们 他们 想要 希望 时候 看看 比较 目前 其他 更多 以及 包括 未命名 修改 更新 内容 事情 一起 继续
    https http www com net html the and for are from with that this how what has you your not into was to of in on is an it
    """.split(whereSeparator: \.isWhitespace).map(String.init))

    private static func words(_ text: String, _ tokenizer: NLTokenizer) -> Set<String> {
        let source = text.lowercased().replacingOccurrences(of: #"https?://\S+"#, with: " ", options: .regularExpression)
        tokenizer.string = source
        var result = Set<String>()
        tokenizer.enumerateTokens(in: source.startIndex..<source.endIndex) { range, _ in
            let word = String(source[range])
            if (2...28).contains(word.count), !ignored.contains(word), word.contains(where: \.isLetter) {
                result.insert(word)
            }
            return true
        }
        return result
    }

    private struct Document {
        let entry: InsightEntry
        let title: Set<String>
        let terms: Set<String>
        let fingerprint: String
        init(_ entry: InsightEntry, _ tokenizer: NLTokenizer) {
            self.entry = entry
            title = words(entry.title, tokenizer)
            terms = title.union(words(entry.body, tokenizer))
            let joined = entry.title + "\n" + entry.body
            fingerprint = joined.replacingOccurrences(of: #"[\s，。！？、]+"#, with: "", options: .regularExpression)
        }

        func excerpt(matching term: String? = nil) -> String {
            let trim = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "#*>- "))
            let title = entry.title.trimmingCharacters(in: trim)
            let lines = entry.body.split(whereSeparator: { $0.isNewline || "。！？；".contains($0) })
                .map { String($0).trimmingCharacters(in: trim) }.filter { $0.count >= 4 && $0 != title }
            let relevant = lines.first { line in term.map { line.lowercased().contains($0) } ?? true }
            let titleIsEvidence = term.map { title.lowercased().contains($0) } ?? true
            let detail: String
            if let relevant, !relevant.hasPrefix(title), title.count < 24, !title.hasPrefix("http") {
                detail = title.isEmpty ? relevant : title + " · " + relevant
            } else {
                detail = titleIsEvidence && !title.isEmpty ? title : relevant ?? lines.first ?? title
            }
            // For a long sentence, make sure the cited word remains visible.
            if let term, let match = detail.range(of: term, options: .caseInsensitive),
               detail.distance(from: detail.startIndex, to: match.lowerBound) > 60 {
                let start = detail.index(match.lowerBound, offsetBy: -32)
                return "…" + clip(String(detail[start...]), 86)
            }
            return clip(detail, 88)
        }
    }

    private static func clip(_ text: String, _ length: Int) -> String {
        text.count > length ? String(text.prefix(length)) + "…" : text
    }

    static func isUrgent(_ title: String) -> Bool {
        title.range(of: #"紧急|务必|马上|立即|必须|加急|截止|最晚|\b(urgent|asap)\b"#,
            options: [.regularExpression, .caseInsensitive]) != nil &&
            title.range(of: #"不紧急|不加急|不必|不用|无需|非紧急|not urgent"#,
            options: [.regularExpression, .caseInsensitive]) == nil
    }

    private static func priorities(_ entries: [InsightEntry]) -> [InsightSection] {
        let scored = entries.map { entry -> (entry: InsightEntry, score: Int, reason: String) in
            let urgent = isUrgent(entry.title)
            let overdue = entry.due.contains("逾期")
            let today = entry.due.contains("今天") || entry.due.contains("今日")
            let clock = entry.due.range(of: #"\d{1,2}:\d{2}"#, options: .regularExpression)
            var score = urgent ? 10_000 : 0
            var reasons: [String] = urgent ? ["标题标明时限或紧急要求"] : []
            if today, let clock {
                let parts = entry.due[clock].split(separator: ":").compactMap { Int($0) }
                score += 4_000 - (parts.first ?? 0) * 60 - (parts.last ?? 0)
                reasons.append(entry.due + "，有明确时间")
            } else if overdue {
                let days = Int(entry.due.prefix(while: { $0 != "天" }).filter(\.isNumber)) ?? 0
                score += 2_000 + min(365, days)
                reasons.append(entry.due)
            } else if !entry.due.isEmpty {
                score += today ? 1_000 : 50
                reasons.append(entry.due)
            }
            if !entry.topic.isEmpty { reasons.append(entry.topic) }
            if reasons.isEmpty { reasons.append("未设置日期") }
            let note = entry.body.split(whereSeparator: \.isNewline).first.map { String($0).trimmingCharacters(in: .whitespaces) }
            var detail = reasons.joined(separator: " · ")
            if let note, !note.isEmpty, note != entry.title { detail += "\n" + clip(note, 72) }
            return (entry, score, detail)
        }
        return scored.sorted { $0.score > $1.score }.prefix(3).map {
            InsightSection(heading: clip($0.entry.title, 56), detail: $0.reason, references: [$0.entry.id])
        }
    }

    private struct Profile {
        let topic: InsightTopic
        let labels: Set<String>
        let examples: Set<String>
    }

    /// Optional Apple model already installed on this device. Never request asset downloads.
    private struct SemanticIndex {
        let model: NLEmbedding
        let folders: [(id: Int, center: [Double], examples: [[Double]])]

        private static func unit(_ vector: [Double]) -> [Double]? {
            let length = sqrt(vector.reduce(0) { $0 + $1 * $1 })
            guard length.isFinite && length > 0 else { return nil }
            return vector.map { $0 / length }
        }

        private static func embedding(_ text: String, _ model: NLEmbedding) -> [Double]? {
            let sample = String(text.prefix(96))
            guard sample.range(of: #"\p{Han}"#, options: .regularExpression) != nil,
                  let raw = model.vector(for: sample), raw.count == model.dimension else { return nil }
            return unit(raw)
        }

        init?(_ topics: [InsightTopic]) {
            // Don't silently omit folders from a large workspace or compare against a single candidate.
            guard (2...24).contains(topics.count),
                  let model = NLEmbedding.sentenceEmbedding(for: .simplifiedChinese) else { return nil }
            self.model = model
            folders = topics.compactMap { topic in
                let samples = [topic.name] + topic.examples.prefix(5)
                let vectors = samples.compactMap { Self.embedding($0, model) }
                guard !vectors.isEmpty else { return nil }
                var sum = Array(repeating: 0.0, count: model.dimension)
                for vector in vectors {
                    for i in vector.indices { sum[i] += vector[i] }
                }
                guard let center = Self.unit(sum) else { return nil }
                return (topic.id, center, vectors)
            }
            guard folders.count > 1 else { return nil }
        }

        func suggestion(_ doc: Document) -> Int? {
            let sample = doc.entry.title.count >= 6 || doc.entry.body.isEmpty
                ? doc.entry.title : doc.entry.title + " " + doc.entry.body
            guard let vector = Self.embedding(sample, model) else { return nil }
            func cosine(_ other: [Double]) -> Double {
                var total = 0.0
                for i in vector.indices { total += other[i] * vector[i] }
                return total
            }
            let matches = folders.map { folder -> (id: Int, score: Double, nearest: Double) in
                let nearest = folder.examples.map(cosine).max() ?? 0
                return (folder.id, (cosine(folder.center) + nearest) * 0.5, nearest)
            }.sorted { $0.score > $1.score }
            let top = matches[0]
            // Short unrelated Chinese sentences can have very high cosine similarity.
            let margin = top.score - matches[1].score
            let closeMatch = top.nearest > 0.967 && top.score > 0.964 && margin > 0.009
            let separated = top.nearest > 0.94 && top.score > 0.93 && margin > 0.06
            guard closeMatch || separated else { return nil }
            return top.id
        }
    }

    private static func organize(_ docs: [Document], _ topics: [InsightTopic], _ tokenizer: NLTokenizer,
                                 classifyingTasks: Bool) -> [InsightChoice] {
        let profiles = topics.map { topic in
            Profile(topic: topic, labels: words(topic.name, tokenizer),
                    examples: words(topic.examples.prefix(20).joined(separator: "\n"), tokenizer))
        }
        // Common words across folders are weak evidence. Never preselect ambiguous matches.
        var frequency: [String: Int] = [:]
        for profile in profiles {
            for term in profile.labels.union(profile.examples) { frequency[term, default: 0] += 1 }
        }
        let semantic = docs.isEmpty ? nil : SemanticIndex(topics)
        var prior: [String: Int] = [:]
        return docs.enumerated().map { index, doc in
            let duplicate = classifyingTasks ? -1 : prior[doc.fingerprint] ?? -1
            if doc.fingerprint.count >= 4, duplicate == -1 { prior[doc.fingerprint] = doc.entry.id }
            let action = !classifyingTasks && doc.entry.title.range(of: #"^(?:[-*]?\s*\[ \]|待办|提醒我|记得|别忘|请|TODO\b)|(?:今天|明天|明早|下周|周[一二三四五六日]|之前|需要|务必).{0,16}(?:联系|提交|回复|发送|确认|买|去|约|开会|沟通|安排|跟进|交付|完成|检查|处理)"#, options: [.regularExpression, .caseInsensitive]) != nil
            let ranked = profiles.compactMap { profile -> (id: Int, score: Int, evidence: [String])? in
                let labels = doc.terms.intersection(profile.labels)
                let shared = doc.terms.intersection(profile.examples).subtracting(labels)
                    .filter { frequency[$0] == 1 }
                guard !labels.isEmpty || shared.count >= 2 else { return nil }
                var score = 0
                for word in labels { score += doc.title.contains(word) ? 5 : 3 }
                for word in shared { score += doc.title.contains(word) ? 3 : 1 }
                let evidence = labels.sorted() + shared.sorted()
                return (profile.topic.id, score, evidence)
            }.sorted { $0.score > $1.score }
            let margin = (ranked.first?.score ?? 0) - (ranked.dropFirst().first?.score ?? 0)
            let winner = margin >= 2 ? ranked.first : nil
            let suggestion = index < 100 && duplicate == -1 ? semantic?.suggestion(doc) : nil
            let semanticOnly = ranked.isEmpty ? suggestion : nil
            let reason: String
            if let winner {
                let terms = winner.evidence.prefix(3).joined(separator: "、")
                reason = "「\(terms)」与「\(topics[winner.id].name)」的名称或已有内容吻合。"
            } else if let semanticOnly {
                reason = "与「\(topics[semanticOnly].name)」的已有内容语义相近，缺少明确关键词。"
            } else if ranked.count > 1 {
                reason = "「\(topics[ranked[0].id].name)」和「\(topics[ranked[1].id].name)」都匹配，暂不预选。"
            } else {
                reason = "原文与已有分类没有明确的共同关键词。"
            }
            let supported = winner.map { match in
                if let suggestion { return match.id == suggestion && match.score >= 5 }
                return match.score >= 7
            } ?? false
            let confident = supported && margin >= 3 && duplicate == -1 && !action
            return InsightChoice(entry: doc.entry.id, topic: winner?.id ?? semanticOnly ?? -1, confident: confident,
                                 reason: reason, duplicate: duplicate, actionable: action)
        }
    }

    private static func connections(_ docs: [Document]) -> [InsightSection] {
        var postings: [String: [Int]] = [:]
        var seen = Set<String>()
        for i in docs.indices where seen.insert(docs[i].fingerprint).inserted {
            for term in docs[i].terms { postings[term, default: []].append(i) }
        }
        let ranked = postings.compactMap { term, indices -> (String, Int)? in
            guard indices.count >= 2 else { return nil }
            let headings = indices.filter { docs[$0].title.contains(term) }.count
            let score = 4 * headings + min(indices.count, 12) + min(term.count, 6)
            return (term, score)
        }.sorted { $0.1 == $1.1 ? $0.0 < $1.0 : $0.1 > $1.1 }
        var result: [InsightSection] = []
        var shown = Set<Int>()
        for (term, _) in ranked {
            let matches = (postings[term] ?? []).filter { !shown.contains($0) }
            guard matches.count >= 2 else { continue }
            let indices = matches.sorted { docs[$0].title.contains(term) && !docs[$1].title.contains(term) }.prefix(4)
            let refs = indices.map { docs[$0].entry.id }
            let snippets = indices.map { docs[$0].excerpt(matching: term) }
            let sample = snippets.first ?? ""
            let label = sample.range(of: term, options: .caseInsensitive).map { String(sample[$0]) } ?? term
            result.append(.init(heading: label + " · " + String(matches.count) + " 条相关记录",
                                detail: snippets.joined(separator: "\n"), references: refs))
            shown.formUnion(indices)
            if result.count == 8 { break }
        }
        if result.isEmpty {
            var fallback = recap(docs)
            if let first = fallback.first {
                fallback[0] = .init(heading: "暂未发现明确关联", detail: "按时间回看原文要点。\n" + first.detail, references: first.references)
            }
            return fallback
        }
        return result
    }

    private static func recap(_ docs: [Document]) -> [InsightSection] {
        let days = Dictionary(grouping: docs, by: { $0.entry.day })
        let keys = days.keys.sorted()
        let span = max(1, (keys.count + 7) / 8)
        var result: [InsightSection] = []
        if keys.count > 1 {
            var topics: [String: [Int]] = [:]
            for i in docs.indices {
                for term in docs[i].terms { topics[term, default: []].append(i) }
            }
            let shared = topics.compactMap { term, indexes -> (term: String, days: [String], refs: [Int], weight: Int)? in
                guard indexes.count > 1 else { return nil }
                let dates = Set(indexes.map { docs[$0].entry.day }).sorted()
                guard dates.count > 1 else { return nil }
                let weight = dates.count * 4 + indexes.filter { docs[$0].title.contains(term) }.count
                return (term, dates, indexes, weight)
            }.sorted { $0.weight == $1.weight ? $0.term < $1.term : $0.weight > $1.weight }
            if let trend = shared.first, let first = trend.days.first, let last = trend.days.last,
               let start = trend.refs.first(where: { docs[$0].entry.day == first }),
               let end = trend.refs.first(where: { docs[$0].entry.day == last }) {
                let text = [start, end].map { docs[$0].entry.day + " · " + docs[$0].excerpt(matching: trend.term) }.joined(separator: "\n")
                result.append(.init(heading: "「" + trend.term + "」在 " + String(trend.days.count) + " 天里出现",
                                    detail: text, references: [docs[start].entry.id, docs[end].entry.id]))
            }
        }
        for start in stride(from: 0, to: keys.count, by: span) {
            let slice = keys[start..<min(start + span, keys.count)]
            let events = slice.flatMap { days[$0] ?? [] }
            let heading = slice.count == 1 ? keys[start] : keys[start] + " 至 " + (slice.last ?? "")
            // Keep a representative excerpt from each part of a long interval.
            var seen = Set<String>()
            let distinct = events.filter { seen.insert($0.fingerprint).inserted }
            let step = max(1, (distinct.count + 4) / 5)
            var covered = Set<String>()
            var selected: [Document] = []
            for i in stride(from: 0, to: distinct.count, by: step) {
                let bucket = distinct[i..<min(i + step, distinct.count)]
                guard let event = bucket.max(by: { left, right in
                    left.terms.subtracting(covered).count < right.terms.subtracting(covered).count
                }) else { continue }
                selected.append(event)
                covered.formUnion(event.terms)
            }
            let detail = selected.map { event in
                let prefix = slice.count > 1 ? event.entry.day + " · " : ""
                return prefix + event.excerpt()
            }.joined(separator: "\n")
            result.append(.init(heading: heading + " · " + String(events.count) + " 条", detail: detail,
                                references: selected.map { $0.entry.id }))
        }
        return result
    }
}
