import Foundation
import NaturalLanguage

/// Offline category suggestions. Entry IDs refer to the original selection.
enum LocalInsights {
    static func analyze(_ input: InsightInput, classifyingTasks: Bool = false) -> InsightOutput {
        guard !input.entries.isEmpty else { return .init(choices: []) }
        let tokenizer = NLTokenizer(unit: .word)
        let docs = input.entries.map { Document($0, tokenizer) }
        return .init(choices: organize(docs, input.topics, tokenizer, classifyingTasks: classifyingTasks))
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

    }

    static func isUrgent(_ title: String) -> Bool {
        title.range(of: #"紧急|务必|马上|立即|必须|加急|截止|最晚|\b(urgent|asap)\b"#,
            options: [.regularExpression, .caseInsensitive]) != nil &&
            title.range(of: #"不紧急|不加急|不必|不用|无需|非紧急|not urgent"#,
            options: [.regularExpression, .caseInsensitive]) == nil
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
            let ranked = profiles.compactMap { profile -> (id: Int, score: Int)? in
                let labels = doc.terms.intersection(profile.labels)
                let shared = doc.terms.intersection(profile.examples).subtracting(labels)
                    .filter { frequency[$0] == 1 }
                guard !labels.isEmpty || shared.count >= 2 else { return nil }
                var score = 0
                for word in labels { score += doc.title.contains(word) ? 5 : 3 }
                for word in shared { score += doc.title.contains(word) ? 3 : 1 }
                return (profile.topic.id, score)
            }.sorted { $0.score > $1.score }
            let margin = (ranked.first?.score ?? 0) - (ranked.dropFirst().first?.score ?? 0)
            let winner = margin >= 2 ? ranked.first : nil
            let suggestion = index < 100 && duplicate == -1 ? semantic?.suggestion(doc) : nil
            let semanticOnly = ranked.isEmpty ? suggestion : nil
            let supported = winner.map { match in
                if let suggestion { return match.id == suggestion && match.score >= 5 }
                return match.score >= 7
            } ?? false
            let confident = supported && margin >= 3 && duplicate == -1 && !action
            return InsightChoice(entry: doc.entry.id, topic: winner?.id ?? semanticOnly ?? -1, confident: confident,
                                 duplicate: duplicate, actionable: action)
        }
    }
}
