import CryptoKit
import Foundation

/// A small, language-independent index saved with each source excerpt. No
/// account names, original messages or model-generated keywords are stored here.
struct JournalSignal: Codable, Equatable, Sendable {
    enum Importance: Int, Codable, Sendable { case aside, main, outcome }
    enum Subject: String, Codable, Sendable {
        case general, business, review, reviewReply, deadline, schedule, appointment, directions
        case payment, filing, access, personal
    }
    let conversation: String?
    let thread: String?
    let anchors: [String]
    let kind: Subject
    let importance: Importance
    let category: JournalSection

    static func fingerprint(_ parts: [String]) -> String {
        SHA256.hash(data: Data(parts.joined(separator: "\n").utf8))
            .map { String(format: "%02x", $0) }.joined()
    }
}

extension JournalItem {
    static func digestAnchor(_ evidence: [JournalEvidence]) -> JournalEvidence? {
        func score(_ e: JournalEvidence) -> (Int, Int, String) {
            (e.signal?.importance.rawValue ?? 0, e.eventMinute ?? -1, e.key)
        }
        return evidence.filter { ($0.signal?.importance.rawValue ?? 0) > 0 }.max { score($0) < score($1) }
    }

    // A manual edit, including editing the final sentence of a group, locks it.
    var automaticDigest: Bool {
        guard keepInTimeline != true, title.isEmpty, let first = evidence.first, first.signal != nil else { return false }
        return text == (digestText ?? first.text)
    }
    var needsDigestSentence: Bool {
        automaticDigest && evidence.count > 1 && digestText == nil
    }
    var components: [JournalItem] {
        guard evidence.first?.signal != nil else { return [self] }
        return evidence.compactMap { $0.component }
    }
}

private extension JournalEvidence {
    var component: JournalItem? {
        guard let eventID, let signal else { return nil }
        return JournalItem(id: JournalItem.plannedID(eventID), section: signal.category, text: text,
                           evidence: [self], minuteOfDay: eventMinute)
    }
}

private enum JournalGrouping {
    struct Part {
        let evidence: JournalEvidence
        let signal: JournalSignal
        var minute: Int { evidence.eventMinute ?? 1440 }
        var key: String { evidence.key }
        var rank: Int { signal.importance.rawValue }
    }

    // A thread or explicit document/order ID is a strong association. Even
    // identical display names, people, amounts and dates are weak associations.
    static func groups(_ members: [JournalEvidence]) -> [[Part]] {
        let parts = members.compactMap { e in e.signal.map { Part(evidence: e, signal: $0) } }
            .sorted { ($0.minute, $0.key) < ($1.minute, $1.key) }
        var labels = parts.map(\.key)
        var references = [String: Set<String>]()
        for part in parts {
            if let thread = part.signal.thread {
                for anchor in part.signal.anchors { references[anchor, default: []].insert(thread) }
            }
        }
        for (i, part) in parts.enumerated() where part.signal.kind != .schedule {
            let signal = part.signal
            if let thread = signal.thread { labels[i] = "thread/" + thread }
            else if signal.anchors.count == 1, let anchor = signal.anchors.first {
                let threads = references[anchor] ?? []
                if threads.count == 1, let thread = threads.first { labels[i] = "thread/" + thread }
                if threads.isEmpty { labels[i] = "reference/" + anchor }
            }
        }

        let conversations = Dictionary(grouping: parts.indices.compactMap { i in
            parts[i].signal.conversation.map { (scope: $0, index: i) }
        }, by: \.scope)
        for indices in conversations.values {
            let rows = indices.map(\.index)
            let grouped = Dictionary(grouping: rows.filter { parts[$0].signal.thread != nil }, by: { labels[$0] })
            // A Feishu thread can link out to replies appearing in the parent
            // chat. Only bridge a bounded review with a unique owning thread.
            let reviews = grouped.filter { _, members in
                members.count > 1 && members.contains { parts[$0].signal.kind == .review }
            }
            let bookings = rows.filter { parts[$0].signal.kind == .appointment }
            for i in rows where labels[i] == parts[i].key && parts[i].minute < 1440 {
                let kind = parts[i].signal.kind
                if kind == .directions, bookings.count == 1, let first = bookings.first, first < i {
                    labels[i] = labels[first]
                } else if kind == .reviewReply {
                    let owners = reviews.filter { _, members in
                        guard let start = members.first, let end = members.last else { return false }
                        return start < i && i < end && parts[end].minute < 1440
                    }
                    if owners.count == 1, let owner = owners.keys.first { labels[i] = owner }
                }
            }
            // Only known multi-step workflows, and only with an unambiguous
            // start and follow-up. Do not combine all work in a project chat.
            for kind in [JournalSignal.Subject.filing, .access] {
                let matches = rows.filter { parts[$0].signal.kind == kind && parts[$0].minute < 1440 }
                guard matches.count == 2, let first = matches.first, let last = matches.last,
                      parts[first].signal.thread == nil, parts[last].signal.thread == nil,
                      parts[first].rank < parts[last].rank,
                      Set(matches.flatMap { parts[$0].signal.anchors }).count <= 1 else { continue }
                let owner = labels[first] == parts[first].key ? labels[last] : labels[first]
                labels[first] = owner
                labels[last] = owner
            }
        }
        var sets = [String: [Part]]()
        for (i, part) in parts.enumerated() { sets[labels[i], default: []].append(part) }
        return sets.values.sorted { $0[0].key < $1[0].key }
    }
}

extension JournalDay {
    var sourceComponents: [JournalItem] {
        (items + pending + (otherRecords ?? [])).flatMap(\.components)
    }

    mutating func promoteOther(_ id: UUID) {
        guard let i = otherRecords?.firstIndex(where: { $0.id == id }),
              var item = otherRecords?.remove(at: i) else { return }
        item.keepInTimeline = true
        items.append(item)
        items = JournalItem.chronological(items)
    }

    mutating func incorporateSignals(_ incoming: [JournalItem], verifiedFeishu: Bool) {
        guard !incoming.isEmpty else { return }
        let managed = items.filter(\.automaticDigest) + (otherRecords ?? []).filter(\.automaticDigest)
        var indexed = [String: JournalEvidence]()
        for item in managed {
            for e in item.evidence { indexed[e.key] = e }
        }
        var changed = false
        for item in incoming {
            for e in item.evidence where e.signal != nil {
                if let prior = indexed[e.key] {
                    guard let old = prior.eventKeys, let new = e.eventKeys,
                          Set(new).isStrictSuperset(of: old) else { continue }
                } else if !seenEvidence.insert(e.key).inserted {
                    // Deleted, promoted and manually edited entries do not
                    // re-enter the automatic grouping pool on the next import.
                    if let i = pending.firstIndex(where: { $0.evidence.first?.key == e.key }),
                       let old = pending[i].evidence.first?.eventKeys, let new = e.eventKeys,
                       Set(new).isStrictSuperset(of: old), let revision = e.component {
                        pending[i] = revision
                    }
                    continue
                } else if removedIDs?.contains(item.id) == true {
                    // A phone deletion may have arrived before this source did.
                    continue
                } else if manuallyEdited && !e.joinsTimeline && !(verifiedFeishu && e.eventMinute != nil), let addition = e.component {
                    pending.append(addition)
                    continue
                }
                changed = true
                indexed[e.key] = e
            }
        }
        guard changed else { return }
        let previous = Dictionary(managed.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var main = items.filter { !$0.automaticDigest }
        var other = (otherRecords ?? []).filter { !$0.automaticDigest }
        for group in JournalGrouping.groups(Array(indexed.values)) {
            guard let first = group.first, var combined = first.evidence.component else { continue }
            // The last meaningful result anchors the clock. Unconfirmed and
            // administrative follow-ups must not move it later in the day.
            guard let anchor = JournalItem.digestAnchor(group.map(\.evidence)), let signal = anchor.signal else {
                other += group.compactMap { $0.evidence.component }
                continue
            }
            if group.count > 1 {
                let ids = group.flatMap { $0.evidence.eventKeys ?? [$0.key] }.sorted()
                combined.id = JournalItem.plannedID("digest-v1/" + JournalSignal.fingerprint(ids))
                combined.evidence = group.map(\.evidence)
                combined.minuteOfDay = anchor.eventMinute
                combined.section = signal.category
                if let cached = previous[combined.id], cached.evidence == combined.evidence {
                    combined = cached
                }
            }
            main.append(combined)
        }
        items = JournalItem.chronological(main)
        otherRecords = other.isEmpty ? nil : JournalItem.chronological(other)
    }
}

extension JournalDay {
    mutating func applyDigestSentences(_ replies: [UUID: String], originals: [JournalItem]) {
        let snapshots = Dictionary(uniqueKeysWithValues: originals.map { ($0.id, $0) })
        for i in items.indices {
            let id = items[i].id
            guard let text = replies[id], items[i].needsDigestSentence, snapshots[id] == items[i] else { continue }
            items[i].text = text
            items[i].digestText = text
        }
    }
}
