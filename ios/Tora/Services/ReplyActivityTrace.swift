import Foundation

struct ReplyActivity: Identifiable, Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable { case reasoning, search, browse }
    var id = UUID()
    var kind: Kind
    var text = ""
    var operationID: String?
    var count: Int?
    var citations: [ChatCitation] = []
    var active = false
    var failed = false
}

/// Chronology comes from received provider events; older messages need no migration.
struct ReplyActivityTrace: Codable, Equatable, Sendable {
    var startedAt = Date()
    var finishedAt: Date?
    var items: [ReplyActivity] = []
    var hasReasoning: Bool { items.contains { $0.kind == .reasoning } }
    func elapsed(at date: Date = Date()) -> Int { max(1, Int(ceil((finishedAt ?? date).timeIntervalSince(startedAt)))) }

    mutating func appendReasoning(_ text: String) {
        guard !text.isEmpty else { return }
        if let last = items.indices.last, items[last].kind == .reasoning, items[last].active {
            items[last].text += text
        } else { items.append(ReplyActivity(kind: .reasoning, text: text, active: true)) }
    }
    mutating func closeReasoning() {
        for index in items.indices where items[index].kind == .reasoning { items[index].active = false }
    }
    mutating func record(_ progress: SearchProgress) {
        closeReasoning()
        let kind: ReplyActivity.Kind = progress.operation == "browse" || progress.phase == .reading ? .browse :
            progress.operation == "search" || progress.phase == .searching ? .search : items.last(where: { $0.kind != .reasoning })?.kind ?? .search
        let index: Int?
        if let id = progress.operationID { index = items.firstIndex { $0.operationID == id } }
        else if let active = items.lastIndex(where: { $0.kind == kind && $0.operationID == nil && $0.active }) { index = active }
        else if progress.completed == true || !progress.isActive { index = items.lastIndex { $0.kind == kind && $0.operationID == nil } }
        else { index = nil }
        let target: Int
        if let index { target = index }
        else { items.append(ReplyActivity(kind: kind, operationID: progress.operationID)); target = items.count - 1 }
        items[target].text = progress.query ?? items[target].text
        if progress.operationID == nil {
            for index in items.indices where items[index].operationID == nil && items[index].kind != .reasoning && items[index].kind != kind {
                items[index].active = false
            }
            if kind == .browse, let count = progress.sourceCount,
               let index = items.lastIndex(where: { $0.kind == .search && $0.operationID == nil }) { items[index].count = count }
        }
        items[target].count = progress.resultCount ?? (progress.operationID == nil && kind == .search ? progress.sourceCount : items[target].count)
        if let citations = progress.citations, !citations.isEmpty { items[target].citations = Self.unique(citations) }
        items[target].active = finishedAt == nil && !(progress.completed ?? !progress.isActive)
        items[target].failed = progress.phase == .failed
    }
    mutating func addSources(_ sources: [ChatCitation]) {
        let sources = Self.unique(sources)
        for index in items.indices {
            items[index].citations = items[index].citations.map { existing in sources.first { $0.url == existing.url } ?? existing }
        }
        // Without per-call IDs, only a single aggregate search can be associated
        // with the final aggregate references. Never invent per-round sources.
        let aggregate = items.indices.filter { items[$0].kind == .search && items[$0].operationID == nil }
        if aggregate.count == 1, let index = aggregate.first {
            items[index].citations = Self.unique(items[index].citations + sources)
            items[index].count = max(items[index].count ?? 0, items[index].citations.count)
        }
    }
    mutating func finish(at date: Date = Date()) {
        if finishedAt == nil { finishedAt = date }
        for index in items.indices { items[index].active = false }
    }
    private static func unique(_ sources: [ChatCitation]) -> [ChatCitation] {
        var seen = Set<String>()
        return sources.filter { $0.safeURL != nil && seen.insert($0.url).inserted }
    }
}

extension ChatMessage {
    mutating func recordSearch(_ progress: SearchProgress) {
        searchProgress = progress
        if activityTrace == nil { activityTrace = ReplyActivityTrace() }
        activityTrace?.record(progress)
    }
    mutating func recordSources(_ sources: [ChatCitation]) {
        citations = sources
        activityTrace?.addSources(sources)
    }
}
